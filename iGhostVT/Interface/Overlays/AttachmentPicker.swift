//
//  AttachmentPicker.swift
//  iGhostVT
//

#if os(iOS) && !targetEnvironment(macCatalyst)
    import PhotosUI
    import UIKit
    import UniformTypeIdentifiers

    /// Picks photos or files, for a terminal the way a drop does or for a message still being written.
    @MainActor
    enum AttachmentPicker {
        enum Source: CaseIterable {
            case photos
            case files

            var title: String {
                switch self {
                case .photos: String(localized: "Photos…")
                case .files: String(localized: "Files…")
                }
            }

            var symbol: String {
                switch self {
                case .photos: "photo.on.rectangle"
                case .files: "folder"
                }
            }
        }

        static let menuTitle = String(localized: "Attach")
        static let menuSymbol = "paperclip"

        /// The pickers hold their delegate weakly.
        private static var coordinator: Coordinator?

        /// Ends once the items are no longer read from.
        typealias Handler = @MainActor ([NSItemProvider]) async -> Void

        /// As paths in the terminal, copied over first on a remote tab.
        static func present(_ source: Source, for terminal: LockableTerminalView) {
            present(source, over: terminal) { [weak terminal] providers in
                guard let terminal else { return }
                await TerminalDropDelegate.deliver(providers, to: terminal)?.value
            }
        }

        /// Waits out the menu it was picked from: UIKit does not present into one that is closing.
        static func present(_ source: Source, over view: UIView, onPick: @escaping Handler) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak view] in
                guard let view else { return }
                presentNow(source, over: view, onPick: onPick)
            }
        }

        private static func presentNow(_ source: Source, over view: UIView, onPick: @escaping Handler) {
            guard var top = view.window?.rootViewController else { return }
            while let presented = top.presentedViewController, !presented.isBeingDismissed {
                top = presented
            }
            let coordinator = Coordinator(onPick: onPick)
            self.coordinator = coordinator
            top.present(picker(for: source, delegate: coordinator), animated: true)
        }

        private static func picker(for source: Source, delegate: Coordinator) -> UIViewController {
            switch source {
            case .photos:
                // Out of process, so it needs no access to the photo library.
                var configuration = PHPickerConfiguration()
                configuration.filter = .images
                configuration.selectionLimit = 0
                configuration.selection = .ordered
                // A HEIC photo as it is would become a PNG many times its size.
                configuration.preferredAssetRepresentationMode = .compatible
                let picker = PHPickerViewController(configuration: configuration)
                picker.delegate = delegate
                return picker
            case .files:
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
                picker.allowsMultipleSelection = true
                picker.delegate = delegate
                return picker
            }
        }

        private final class Coordinator: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
            private let onPick: Handler

            init(onPick: @escaping Handler) {
                self.onPick = onPick
            }

            func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
                picker.dismiss(animated: true)
                guard !results.isEmpty else { return }
                AppLog.info(.drop, "attaching \(results.count) photo(s)")
                Task { await onPick(results.map(\.itemProvider)) }
            }

            func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
                guard !urls.isEmpty else { return }
                AppLog.info(.drop, "attaching \(urls.count) file(s)")
                Task {
                    await onPick(urls.map(Self.provider(for:)))
                    // The picker's own copies.
                    for url in urls {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
            }

            /// Named after the file, so that a text file is taken for a file and not for its text.
            private static func provider(for url: URL) -> NSItemProvider {
                let provider = NSItemProvider()
                provider.suggestedName = url.lastPathComponent
                let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
                // A type the system does not know, or a link's, would not go as a file, and a Makefile would get an extension.
                let isPlain = type.map { $0.isDynamic || $0.conforms(to: .url) } ?? true || url.pathExtension.isEmpty
                let known = isPlain ? .data : type ?? .data
                provider.registerFileRepresentation(
                    forTypeIdentifier: known.identifier,
                    fileOptions: [],
                    visibility: .ownProcess,
                ) { completion in
                    completion(url, false, nil)
                    return nil
                }
                return provider
            }
        }
    }
#endif
