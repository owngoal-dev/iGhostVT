/// Stands in for libghostty-spm's: one let go of without an answer is denied.
@MainActor
public final class TerminalClipboardConfirmationRequest {
    public let name: String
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
