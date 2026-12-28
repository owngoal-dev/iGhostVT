//
//  MessageComposer.swift
//  iGhostVT
//

#if os(iOS) && !targetEnvironment(macCatalyst)
    import Combine
    import Foundation
    import GhosttyTerminal

    /// A tab's message field: a draft with attachments, pasted into the terminal in one piece and entered.
    /// The draft stays with its tab while the field is closed or another tab is in front.
    @MainActor
    final class MessageComposer {
        struct Attachment: Identifiable, Equatable {
            let id = UUID()
            /// Of the staged copy on this device.
            let path: String

            var name: String {
                (path as NSString).lastPathComponent
            }
        }

        @Published private(set) var isPresented = false
        @Published private(set) var attachments: [Attachment] = []
        /// Items picked that are still being read, which can mean a download from iCloud.
        @Published private(set) var loadingCount = 0
        @Published private(set) var isSending = false
        @Published private(set) var focusRequest = 0
        /// Sent as the field has to show another text than it does: after a message went.
        let textDidReset = PassthroughSubject<Void, Never>()
        /// The field closed; whether the terminal takes the keyboard it had.
        let dismissals = PassthroughSubject<Bool, Never>()

        @Published var text = ""
        /// The field has the keyboard.
        var isEditing = false

        var isAvailable: (() -> Bool)?
        /// Whether the user is being asked about a paste into this tab, and what they said to the last one.
        var asksAboutPaste: (() -> Bool)?
        var pasteWasAllowed = false
        var terminalView: (() -> LockableTerminalView?)?

        private var wantsFieldFocus = false

        /// How long a program gets to take in one paste before the next, or before the Return, which it would otherwise
        /// take for a part of it. One that makes an attachment of an image's path reads the file meanwhile.
        private static let pasteInterval: UInt64 = 120_000_000
        private static let fileInterval: UInt64 = 500_000_000
        private static let answerInterval: UInt64 = 100_000_000

        var canSend: Bool {
            !isSending && loadingCount == 0
                && (!attachments.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        // MARK: - Presentation

        func toggle() {
            isPresented ? dismiss() : present()
        }

        func present() {
            guard isAvailable?() ?? true else { return }
            isPresented = true
            requestFocus()
        }

        func requestFocus() {
            wantsFieldFocus = true
            focusRequest += 1
        }

        func takeFocusRequest() -> Bool {
            defer { wantsFieldFocus = false }
            return wantsFieldFocus
        }

        func dismiss() {
            guard isPresented else { return }
            let returnsFocus = isEditing
            wantsFieldFocus = false
            isEditing = false
            isPresented = false
            dismissals.send(returnsFocus)
        }

        // MARK: - Attachments

        func attach(_ providers: [NSItemProvider]) async {
            // Sending empties the draft, along with anything added to it meanwhile.
            guard !isSending else { return }
            loadingCount += providers.count
            let paths = await TerminalDropDelegate.stage(providers)
            loadingCount -= providers.count
            attachments += paths.map(Attachment.init(path:))
        }

        func remove(_ attachment: Attachment) {
            guard !isSending else { return }
            attachments.removeAll { $0.id == attachment.id }
            try? FileManager.default.removeItem(atPath: attachment.path)
        }

        // MARK: - Sending

        /// What was typed goes only once it is in the terminal: a failed upload, or a paste the user was asked about and
        /// refused, leaves the draft as it was.
        func send() async {
            guard canSend, isAvailable?() ?? true, let terminal = terminalView?() else { return }
            isSending = true
            defer { isSending = false }
            var paths = attachments.map(\.path)
            if !paths.isEmpty, let upload = terminal.uploadDroppedFiles {
                let uploaded = await upload(paths.map { URL(fileURLWithPath: $0) })
                paths = uploaded.compactMap(\.self)
                guard paths.count == attachments.count else {
                    AppLog.warning(.drop, "message not sent: \(attachments.count - paths.count) file(s) did not go over")
                    return
                }
            }
            if let awaitConnection = terminal.awaitConnection, !(await awaitConnection()) {
                AppLog.warning(.drop, "message not sent: the tab never connected")
                return
            }
            // The tab may have been locked during the upload.
            guard isAvailable?() ?? true else { return }
            let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard await paste(paths: paths, message: message, into: terminal) else {
                AppLog.warning(.drop, "message not sent: the terminal did not take it")
                return
            }
            if !paths.isEmpty {
                terminal.onDroppedPaths?(paths)
            }
            // On a remote tab nothing needs the copies here any more. Here, the program is about to read them.
            if terminal.uploadDroppedFiles != nil {
                attachments.forEach { try? FileManager.default.removeItem(atPath: $0.path) }
            }
            attachments = []
            text = ""
            textDidReset.send()
            terminal.sendKey(TerminalKeyPress(.enter))
        }

        /// Each file in a paste of its own, and the text after them in another: Claude Code and others like it make an
        /// attachment of an image's path only where that is all there is in a paste.
        private func paste(paths: [String], message: String, into terminal: LockableTerminalView) async -> Bool {
            var pieces: [String] = []
            for path in paths {
                pieces += [DropContent.shellEscaped(path), " "]
            }
            if message.isEmpty {
                _ = pieces.popLast()
            } else {
                pieces.append(message)
            }
            for (index, piece) in pieces.enumerated() {
                let isPath = index.isMultiple(of: 2) && index < 2 * paths.count
                pasteWasAllowed = false
                guard terminal.pasteWithProtection(text: piece) else { return false }
                try? await Task.sleep(nanoseconds: isPath ? Self.fileInterval : Self.pasteInterval)
                guard await isAllowed() else { return false }
            }
            return true
        }

        /// Several lines for a program without bracketed paste are asked about first: the paste lands, or not, with the
        /// answer. A question that goes away with its tab counts as refused.
        private func isAllowed() async -> Bool {
            guard asksAboutPaste?() == true else { return true }
            while asksAboutPaste?() == true {
                try? await Task.sleep(nanoseconds: Self.answerInterval)
            }
            guard pasteWasAllowed else { return false }
            try? await Task.sleep(nanoseconds: Self.pasteInterval)
            return true
        }
    }
#endif
