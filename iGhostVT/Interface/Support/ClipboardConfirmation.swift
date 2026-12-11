import GhosttyTerminal
import SwiftUI

/// Confirmation alerts for libghostty's OSC 52 clipboard and unsafe-paste requests
/// (unanswered requests are denied silently by libghostty).
@MainActor
enum ClipboardConfirmation {
    static func alert(
        for request: TerminalClipboardConfirmationRequest,
        finish: @escaping () -> Void,
    ) -> AlertViewController {
        AlertViewController(
            title: title(for: request.kind),
            message: message(for: request),
            actions: [
                AlertAction("Deny") {
                    request.respond(allow: false)
                    finish()
                },
                AlertAction("Allow", kind: .highlighted) {
                    request.respond(allow: true)
                    finish()
                },
            ],
        )
    }

    private static func title(for kind: TerminalClipboardRequestKind) -> String.LocalizationValue {
        switch kind {
        case .osc52Read: "Allow Clipboard Access?"
        case .osc52Write: "Allow Clipboard Change?"
        case .paste: "Paste Unsafe Text?"
        }
    }

    private static func message(for request: TerminalClipboardConfirmationRequest) -> String.LocalizationValue {
        let preview = preview(of: request.contents)
        switch request.kind {
        case .osc52Read:
            return "A program in this terminal wants to read the clipboard: \(preview)"
        case .osc52Write:
            return "A program in this terminal wants to replace the clipboard with: \(preview)"
        case .paste:
            return "This text contains line breaks or hidden characters that the program may run as commands: \(preview)"
        }
    }

    // Slice before flattening because pasted text can be large on the main thread.
    private static func preview(of contents: String) -> String {
        let limit = 120
        let head = contents.prefix(limit + 1)
        let flattened = head.prefix(limit)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .joined(separator: " ⏎ ")
        return head.count > limit ? "“\(flattened)…”" : "“\(flattened)”"
    }
}

extension View {
    func clipboardConfirmation(_ tabManager: TabManager) -> some View {
        modifier(WindowAlertPresenter(
            requests: tabManager.$clipboardRequests.map(\.first),
            onFinish: { tabManager.finishClipboardRequest() },
            makeAlert: ClipboardConfirmation.alert,
        ))
    }
}
