public enum TerminalClipboardRequestKind: Sendable {
    case paste, osc52Read, osc52Write
}

/// Stands in for libghostty-spm's: one let go of without an answer is denied.
@MainActor
public final class TerminalClipboardConfirmationRequest {
    public let name: String
    public let kind = TerminalClipboardRequestKind.osc52Read
    private var completion: ((Bool) -> Void)?

    public init(_ name: String, completion: @escaping (Bool) -> Void) {
        self.name = name
        self.completion = completion
    }

    public func respond(allow: Bool) {
        completion?(allow)
        completion = nil
    }

    deinit {
        MainActor.assumeIsolated { completion?(false) }
    }
}
