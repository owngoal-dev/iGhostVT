//
//  TerminalDropDelegate.swift
//  iGhostVT
//

import GhosttyTerminal
#if !targetEnvironment(macCatalyst)
    import ImageIO
#endif
import UIKit
import UniformTypeIdentifiers

/// Resolves dropped items (and remote file pastes) into shell-escaped paths or raw text,
/// using in-place paths on Catalyst and staged copies (converting non-PNG/JPEG images to PNG) on iOS.
@MainActor
final class TerminalDropDelegate: NSObject, UIDropInteractionDelegate {
    private weak var terminal: LockableTerminalView?

    init(terminal: LockableTerminalView) {
        self.terminal = terminal
    }

    func dropInteraction(_: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.items.contains { Payload(provider: $0.itemProvider) != nil }
    }

    func dropInteraction(_: UIDropInteraction, sessionDidUpdate _: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_: UIDropInteraction, performDrop session: UIDropSession) {
        guard let terminal else { return }
        Self.deliver(session.items.map(\.itemProvider), to: terminal)
    }

    static func deliver(_ providers: [NSItemProvider], to terminal: LockableTerminalView) {
        let payloads = providers.compactMap(Payload.init(provider:))
        guard !payloads.isEmpty else { return }
        let directory = TerminalFileStaging.directory
        TerminalFileStaging.removeStaleFiles()
        Task { [weak terminal] in
            var resolved = await withTaskGroup(of: (Int, Resolved?).self) { group in
                for (index, payload) in payloads.enumerated() {
                    group.addTask {
                        let resolved = await payload.resolve(stagingIn: directory)
                        return (index, resolved)
                    }
                }
                var results = [Resolved?](repeating: nil, count: payloads.count)
                for await pair in group {
                    let (index, result) = pair
                    results[index] = result
                }
                return results.compactMap(\.self)
            }
            guard let terminal, !resolved.isEmpty else {
                AppLog.info(.drop, "drop skipped: nothing resolved from \(payloads.count) item(s)")
                return
            }
            if let upload = terminal.uploadDroppedFiles {
                resolved = await Self.uploaded(resolved, with: upload)
                guard !resolved.isEmpty else { return }
            }
            if let awaitConnection = terminal.awaitConnection, !(await awaitConnection()) {
                AppLog.warning(.drop, "drop not pasted: the tab never connected")
                return
            }
            let text = resolved.map(\.pasted).joined(separator: " ")
            let trailer = resolved.last?.isPath == true ? " " : ""
            AppLog.info(.drop, "drop pasting \(resolved.count) of \(payloads.count) item(s)")
            terminal.pasteWithProtection(text: text + trailer)
            terminal.onDroppedPaths?(resolved.compactMap(\.path))
        }
    }

    /// Checks pasteboard metadata only (no content read, so no paste prompt) for files/images needing remote upload.
    static func pasteNeedsUpload(_ pasteboard: UIPasteboard = .general) -> Bool {
        if pasteboard.contains(pasteboardTypes: [UTType.fileURL.identifier]) || pasteboard.hasImages {
            return true
        }
        guard !pasteboard.hasStrings, !pasteboard.hasURLs else { return false }
        return pasteboard.types.contains { identifier in
            guard let type = UTType(identifier), !type.isDynamic else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .text) && !type.conforms(to: .url)
        }
    }

    private static func uploaded(
        _ resolved: [Resolved],
        with upload: @MainActor ([URL]) async -> [String?],
    ) async -> [Resolved] {
        var files: [URL] = []
        for case let .path(path) in resolved {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue {
                files.append(URL(fileURLWithPath: path))
            } else {
                AppLog.info(
                    .drop,
                    "drop on a remote tab: \((path as NSString).lastPathComponent) is a folder, left out"
                )
            }
        }
        let remote = files.isEmpty ? [] : await upload(files)
        var byLocal: [String: String] = [:]
        for (file, path) in zip(files, remote) {
            if let path {
                byLocal[file.path] = path
            }
        }
        return resolved.compactMap { item in
            switch item {
            case let .path(path): byLocal[path].map(Resolved.path)
            case .text: item
            }
        }
    }

    private enum Resolved {
        case path(String)
        case text(String)

        var pasted: String {
            switch self {
            case let .path(path): TerminalDropDelegate.shellEscaped(path)
            case let .text(text): text
            }
        }

        var isPath: Bool {
            path != nil
        }

        var path: String? {
            if case let .path(path) = self {
                return path
            }
            return nil
        }
    }

    private struct Payload: @unchecked Sendable {
        let provider: NSItemProvider
        let fileType: UTType?
        let hasFileURL: Bool
        let isText: Bool
        let isLink: Bool

        init?(provider: NSItemProvider) {
            // Never accept our own tab-reorder drags.
            guard !provider.hasItemConformingToTypeIdentifier(TabReorder.itemType.identifier) else { return nil }
            let types = provider.registeredTypeIdentifiers.compactMap(UTType.init).filter { !$0.isDynamic }
            guard !types.isEmpty else { return nil }
            self.provider = provider
            hasFileURL = types.contains { $0.conforms(to: .fileURL) }
            let named = !(provider.suggestedName ?? "").isEmpty
            isText = types.contains { $0.conforms(to: .text) } && !named
            isLink = types.contains { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) }
            fileType = types.first { $0.conforms(to: .image) }
                ?? types.first { type in
                    type.conforms(to: .item)
                        && !type.conforms(to: .url)
                        && (named || !type.conforms(to: .text))
                }
            guard hasFileURL || isText || isLink || fileType != nil else { return nil }
        }

        func resolve(stagingIn directory: URL) async -> Resolved? {
            #if targetEnvironment(macCatalyst)
                if hasFileURL || fileType != nil, let path = await inPlacePath() {
                    guard TerminalDropDelegate.containsControlCharacter(path) else {
                        return .path(path)
                    }
                    // Backslash escaping cannot neutralize control chars; stage a sanitized copy instead.
                    AppLog.warning(.drop, "drop: a control character in the item's path, staging a copy")
                    guard let fileType else { return nil }
                    return await stagedCopy(of: fileType, in: directory).map(Resolved.path)
                }
            #endif
            if let fileType {
                #if !targetEnvironment(macCatalyst)
                    if fileType.conforms(to: .image), let path = await stagedImage(of: fileType, in: directory) {
                        return .path(path)
                    }
                #endif
                if let path = await stagedCopy(of: fileType, in: directory) {
                    return .path(path)
                }
                if let path = await stagedData(of: fileType, in: directory) {
                    return .path(path)
                }
            }
            if isLink, let url = await loadURL() {
                // Drop synthetic percent-encoded URLs UIKit registers alongside dragged `word: ...` text.
                if isText, let text = await loadText(), TerminalDropDelegate.isReading(of: text, url) {
                    return .text(text)
                }
                return .text(url.absoluteString)
            }
            if isText || fileType == nil, let text = await loadText() {
                return .text(text)
            }
            return nil
        }

        // MARK: In place

        private func inPlacePath() async -> String? {
            if let fileType, provider.hasItemConformingToTypeIdentifier(fileType.identifier) {
                let inPlace: URL? = await withCheckedContinuation { continuation in
                    _ = provider.loadInPlaceFileRepresentation(
                        forTypeIdentifier: fileType.identifier,
                    ) { url, isInPlace, error in
                        if let error {
                            AppLog.warning(.drop, "in-place load failed for \(fileType.identifier): \(error)")
                        }
                        continuation.resume(returning: isInPlace ? url : nil)
                    }
                }
                if let inPlace, FileManager.default.fileExists(atPath: inPlace.path) {
                    return inPlace.path
                }
            }
            guard hasFileURL else { return nil }
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, error in
                    if let error {
                        AppLog.warning(.drop, "file-url load failed: \(error)")
                    }
                    continuation.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                }
            }
            guard let url, url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url.path
        }

        // MARK: Staging

        /// Must copy inside the completion handler before UIKit deletes the temporary representation.
        private func stagedCopy(of type: UTType, in directory: URL) async -> String? {
            let suggested = provider.suggestedName
            return await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    guard let url else {
                        AppLog.warning(.drop, "file load failed for \(type.identifier): \(String(describing: error))")
                        continuation.resume(returning: nil)
                        return
                    }
                    let actual = type.preferredFilenameExtension == nil
                        ? (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
                            .flatMap { $0.conforms(to: type) ? $0 : nil }
                        : nil
                    let name = Self.fileName(suggested: suggested ?? url.lastPathComponent, type: actual ?? type)
                    continuation.resume(returning: Self.store(name: name, in: directory) {
                        try FileManager.default.copyItem(at: url, to: $0)
                    })
                }
            }
        }

        private func stagedData(of type: UTType, in directory: URL) async -> String? {
            let suggested = provider.suggestedName
            return await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                    guard let data else {
                        AppLog.warning(.drop, "data load failed for \(type.identifier): \(String(describing: error))")
                        continuation.resume(returning: nil)
                        return
                    }
                    let name = Self.fileName(suggested: suggested, type: type)
                    continuation.resume(returning: Self.store(name: name, in: directory) {
                        try data.write(to: $0, options: .atomic)
                    })
                }
            }
        }

        #if !targetEnvironment(macCatalyst)
            private func stagedImage(of type: UTType, in directory: URL) async -> String? {
                let suggested = provider.suggestedName
                return await withCheckedContinuation { continuation in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                        guard let data, !data.isEmpty else {
                            AppLog.warning(
                                .drop,
                                "image load failed for \(type.identifier): \(String(describing: error))",
                            )
                            continuation.resume(returning: nil)
                            return
                        }
                        let actual = Self.imageType(of: data) ?? type
                        if actual.conforms(to: .png) || actual.conforms(to: .jpeg) {
                            let name = Self.fileName(suggested: suggested, type: actual)
                            continuation.resume(returning: Self.store(name: name, in: directory) {
                                try data.write(to: $0, options: .atomic)
                            })
                            return
                        }
                        guard let image = UIImage(data: data), let png = Self.upright(image).pngData() else {
                            AppLog.warning(
                                .drop,
                                "image decode failed for \(actual.identifier); storing the bytes as they are",
                            )
                            continuation.resume(returning: nil)
                            return
                        }
                        AppLog.info(.drop, "re-encoding \(actual.identifier) as PNG")
                        let name = Self.fileName(suggested: Self.strippingImageExtension(suggested), type: .png)
                        continuation.resume(returning: Self.store(name: name, in: directory) {
                            try png.write(to: $0, options: .atomic)
                        })
                    }
                }
            }

            private static func imageType(of data: Data) -> UTType? {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let identifier = CGImageSourceGetType(source) as String?,
                      let type = UTType(identifier), !type.isDynamic
                else { return nil }
                return type
            }

            /// Bake EXIF orientation into pixels because PNG carries no orientation metadata.
            private static func upright(_ image: UIImage) -> UIImage {
                guard image.imageOrientation != .up else { return image }
                let format = UIGraphicsImageRendererFormat.default()
                format.scale = image.scale
                return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
                    image.draw(in: CGRect(origin: .zero, size: image.size))
                }
            }

            private static func strippingImageExtension(_ name: String?) -> String? {
                guard let name, extensionMatches((name as NSString).pathExtension, .image) else { return name }
                return (name as NSString).deletingPathExtension
            }
        #endif

        private func loadURL() async -> URL? {
            guard provider.canLoadObject(ofClass: NSURL.self) else { return nil }
            return await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    continuation.resume(returning: (object as? NSURL) as URL?)
                }
            }
        }

        private func loadText() async -> String? {
            guard provider.canLoadObject(ofClass: NSString.self) else { return nil }
            return await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    let text = (object as? NSString) as String?
                    continuation.resume(returning: text?.isEmpty == false ? text : nil)
                }
            }
        }

        static func fileName(suggested: String?, type: UTType) -> String {
            let fallback = type.conforms(to: .image) ? "image" : type.conforms(to: .directory) ? "folder" : "file"
            let raw = (suggested?.isEmpty == false ? suggested : nil) ?? fallback
            let safe = String(
                raw.map {
                    $0 == "/" || $0.isNewline || TerminalDropDelegate.containsControlCharacter(String($0)) ? "_" : $0
                },
            )
            guard !type.conforms(to: .directory),
                  !extensionMatches((safe as NSString).pathExtension, type),
                  let ext = type.preferredFilenameExtension
            else {
                return safe
            }
            return "\(safe).\(ext)"
        }

        static func extensionMatches(_ ext: String, _ type: UTType) -> Bool {
            guard !ext.isEmpty, let known = UTType(filenameExtension: ext), !known.isDynamic else { return false }
            return known.conforms(to: type)
        }

        /// Serializes unique name selection and file creation across concurrent provider completions.
        private static let storeLock = NSLock()

        static func store(name: String, in directory: URL, write: (URL) throws -> Void) -> String? {
            storeLock.lock()
            defer { storeLock.unlock() }
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o755],
                )
                let destination = uniqueURL(name: name, in: directory)
                try write(destination)
                var isDirectory: ObjCBool = false
                _ = FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory)
                try FileManager.default.setAttributes(
                    [.posixPermissions: isDirectory.boolValue ? 0o755 : 0o644],
                    ofItemAtPath: destination.path,
                )
                return destination.path
            } catch {
                AppLog.error(.drop, "staged write failed for \(name): \(error)")
                return nil
            }
        }

        static func uniqueURL(name: String, in directory: URL) -> URL {
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            var candidate = directory.appendingPathComponent(name)
            var counter = 2
            while FileManager.default.fileExists(atPath: candidate.path) {
                let numbered = ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)"
                candidate = directory.appendingPathComponent(numbered)
                counter += 1
            }
            return candidate
        }
    }

    nonisolated static func isReading(of text: String, _ url: URL) -> Bool {
        func decoded(_ string: String) -> String {
            (string.removingPercentEncoding ?? string).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return decoded(url.absoluteString) == decoded(text)
    }

    nonisolated static func containsControlCharacter(_ path: String) -> Bool {
        path.unicodeScalars.contains { $0.value < 0x20 || (0x7F ... 0x9F).contains($0.value) }
    }

    /// Mirrors Ghostty's `Shell.escape` (internal in the library).
    nonisolated static func shellEscaped(_ path: String) -> String {
        let sensitive: Set<Character> = [
            "\\", " ", "(", ")", "[", "]", "{", "}", "<", ">", "\"", "'", "`",
            "!", "#", "$", "&", ";", "|", "*", "?", "\t",
        ]
        var result = ""
        result.reserveCapacity(path.utf8.count)
        for character in path {
            if sensitive.contains(character) {
                result.append("\\")
            }
            result.append(character)
        }
        return result
    }
}
