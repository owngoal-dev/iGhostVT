//
//  TerminalDrop.swift
//  iGhostVT
//

import AppKit
import GhosttyTerminal
import UniformTypeIdentifiers

/// Reads what is dropped or pasted on a terminal into the item providers `TerminalDropDelegate` resolves on every
/// platform. A file on this Mac goes by its own path, never as a copy.
@MainActor
enum TerminalDrop {
    private typealias PasteboardType = NSPasteboard.PasteboardType

    static let types: [NSPasteboard.PasteboardType] = [
        .fileURL, .URL, .string, .png, .tiff,
        PasteboardType(UTType.image.identifier),
        PasteboardType(UTType.data.identifier),
    ] + promiseTypes

    private static let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { PasteboardType($0) }
    private static let promisedType = PasteboardType("com.apple.pasteboard.promised-file-content-type")
    private static let promisedName = PasteboardType("com.apple.pasteboard.promised-suggested-file-name")

    static func canTake(_ pasteboard: NSPasteboard) -> Bool {
        let items = pasteboard.pasteboardItems ?? []
        return !items.contains { $0.types.contains(PasteboardType(TabItemType.type.identifier)) }
            && items.contains { content(of: $0) != nil }
    }

    static func canPaste(_ pasteboard: NSPasteboard) -> Bool {
        hasText(pasteboard) || canTake(pasteboard)
    }

    /// Text, a link, or files by their paths: what Ghostty pastes itself.
    static func hasText(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: [.string, .URL, .fileURL]) != nil
    }

    /// Files and pictures another device cannot reach by a path on this Mac.
    static func needsUpload(_ pasteboard: NSPasteboard) -> Bool {
        let types = (pasteboard.types ?? []).compactMap { UTType($0.rawValue) }.filter { !$0.isDynamic }
        if types.contains(where: { $0.conforms(to: .fileURL) || $0.conforms(to: .image) }) {
            return true
        }
        return !hasText(pasteboard)
            && types.contains { $0.conforms(to: .data) && !$0.conforms(to: .text) && !$0.conforms(to: .url) }
    }

    /// Reads everything before returning: the pasteboard of a drag holds the next one as soon as that begins.
    @discardableResult
    static func deliver(_ pasteboard: NSPasteboard, to terminal: LockableTerminalView) -> Bool {
        var receivers = (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver])
            ?? []
        var providers: [NSItemProvider] = []
        for item in pasteboard.pasteboardItems ?? [] {
            let receiver = isPromise(item) && !receivers.isEmpty ? receivers.removeFirst() : nil
            guard let content = content(of: item) else { continue }
            if content.hasFileURL, let file = fileURL(of: item) {
                providers.append(provider(for: file))
            } else if content.fileType != nil, let receiver {
                providers += promisedFiles(from: receiver)
            } else if let provider = provider(for: item, content) {
                providers.append(provider)
            }
        }
        guard !providers.isEmpty else { return false }
        TerminalDropDelegate.deliver(providers, to: terminal)
        return true
    }

    // MARK: - One item

    private static func isPromise(_ item: NSPasteboardItem) -> Bool {
        item.availableType(from: promiseTypes) != nil
    }

    private static func content(of item: NSPasteboardItem) -> DropContent? {
        var identifiers = item.types.filter { !promiseTypes.contains($0) }.map(\.rawValue)
        var name: String?
        if isPromise(item) {
            identifiers.append(item.string(forType: promisedType) ?? UTType.data.identifier)
            name = item.string(forType: promisedName)
        }
        return DropContent(typeIdentifiers: identifiers, suggestedName: name)
    }

    private static func fileURL(of item: NSPasteboardItem) -> URL? {
        // The path itself, not the file reference (`/.file/id=…`) Finder may hand over.
        item.string(forType: .fileURL).flatMap(URL.init(string:)).map { ($0 as NSURL).filePathURL ?? $0 }
    }

    private static func provider(for file: URL) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = file.lastPathComponent
        let address = file.dataRepresentation
        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(address, nil)
            return nil
        }
        // For a name a shell cannot be handed: the resolver takes a copy under a clean one.
        if let type = try? file.resourceValues(forKeys: [.contentTypeKey]).contentType,
           TerminalDropDelegate.containsControlCharacter(file.path)
        {
            provider.registerFileRepresentation(
                forTypeIdentifier: type.identifier,
                fileOptions: .openInPlace,
                visibility: .all,
            ) { completion in
                completion(file, true, nil)
                return nil
            }
        }
        return provider
    }

    private static func provider(for item: NSPasteboardItem, _ content: DropContent) -> NSItemProvider? {
        let provider = NSItemProvider()
        if let type = content.fileType, let data = item.data(forType: PasteboardType(type.identifier)) {
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
                completion(data, nil)
                return nil
            }
        }
        if content.isLink, let url = item.string(forType: .URL).flatMap(URL.init(string:)) {
            provider.registerObject(url as NSURL, visibility: .all)
        }
        if content.isText, let text = item.string(forType: .string) {
            provider.registerObject(text as NSString, visibility: .all)
        }
        return provider.registeredTypeIdentifiers.isEmpty ? nil : provider
    }

    // MARK: - Promised files

    /// Photos and Mail write theirs only once dropped, into a folder of this drop's own: the names are theirs.
    private static func promisedFiles(from receiver: NSFilePromiseReceiver) -> [NSItemProvider] {
        let folder = TerminalFileStaging.directory.appendingPathComponent("drop-\(UUID().uuidString.prefix(8))")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            AppLog.error(.drop, "no folder for the dropped files: \(error)")
            return []
        }
        let files = ArrivingFiles()
        receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: OperationQueue()) { url, error in
            if let error {
                AppLog.warning(.drop, "a promised file never came: \(error)")
            }
            files.add(error == nil ? url : nil)
        }
        return (0 ..< max(1, receiver.fileNames.count)).map { _ in
            let provider = NSItemProvider()
            provider.registerDataRepresentation(
                forTypeIdentifier: UTType.fileURL.identifier,
                visibility: .all,
            ) { completion in
                files.next { completion($0?.dataRepresentation, nil) }
                return nil
            }
            return provider
        }
    }

    private final class ArrivingFiles: @unchecked Sendable {
        private let lock = NSLock()
        private var arrived: [URL?] = []
        private var waiting: [@Sendable (URL?) -> Void] = []

        func add(_ url: URL?) {
            lock.lock()
            guard !waiting.isEmpty else {
                arrived.append(url)
                lock.unlock()
                return
            }
            let take = waiting.removeFirst()
            lock.unlock()
            take(url)
        }

        func next(_ take: @escaping @Sendable (URL?) -> Void) {
            lock.lock()
            guard !arrived.isEmpty else {
                waiting.append(take)
                lock.unlock()
                return
            }
            let url = arrived.removeFirst()
            lock.unlock()
            take(url)
        }
    }
}
