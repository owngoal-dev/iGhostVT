import Foundation

// What TerminalSessionStore uses of libghostty-spm, with no surface behind it.

public struct InMemoryTerminalViewport: Sendable {
    public var columns: UInt16
    public var rows: UInt16
}

public final class InMemoryTerminalSession: @unchecked Sendable {
    private let resize: @Sendable (InMemoryTerminalViewport) -> Void

    public init(
        write _: @escaping @Sendable (Data) -> Void,
        resize: @escaping @Sendable (InMemoryTerminalViewport) -> Void,
        suppressesPixelOnlyResizes _: Bool,
    ) {
        self.resize = resize
    }

    public func setOutputBacklogHandler(highWater _: Int, lowWater _: Int, _: (@Sendable (Bool) -> Void)?) {}

    public func readViewportText() -> String? {
        nil
    }

    public func receive(_: Data) {}

    public func receive(_: String) {}

    /// The surface's first size, which the store waits for to connect.
    public func reportViewport() {
        resize(InMemoryTerminalViewport(columns: 80, rows: 24))
    }
}
