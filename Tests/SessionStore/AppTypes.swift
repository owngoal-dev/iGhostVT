import Foundation

// What TerminalSessionStore reads from the rest of the app, reduced to what
// compiles: no transfer, title or drop happens in this harness.

enum AppLog {
    enum Category {
        case session
        case zmodem
        case drop
        case transport
    }

    static func verbose(_: Category, _: String) {}
    static func info(_: Category, _: String) {}
    static func warning(_: Category, _: String) {}
    static func error(_: Category, _: String) {}
}

enum AppearancePreference {
    @MainActor static let isDark = true
}

final class NetworkPathWatcher: Sendable {
    static let shared = NetworkPathWatcher()
    let isSatisfied = true
}

final class RecentDirectoryStore: Sendable {
    static let shared = RecentDirectoryStore()
    func record(_: TerminalDirectory, onHost _: String?) {}
}

enum DaemonEndpoint {
    case local
}

final class DaemonFileUpload: Sendable {
    init(endpoint _: DaemonEndpoint, file _: URL, name _: String, size _: UInt64, progress _: @escaping @Sendable (UInt64) -> Void) {}

    func run() async throws -> String {
        ""
    }
}

enum ZmodemSetting {
    static let isEnabled = false
}

enum ZmodemDirection {
    case upload
    case download
}

enum ZmodemTransferPhase: Equatable {
    case active
    case done
    case cancelled
    case failed(String)
}

struct ZmodemTransferInfo: Equatable {
    var direction: ZmodemDirection
    var name: String
    var transferred: UInt64
    var total: UInt64?
    var phase: ZmodemTransferPhase = .active
    var isWaitingForConnection = false
}

protocol ZmodemFileWriter {}

protocol ZmodemFileSource {}

final class ZmodemEngine: Sendable {
    enum LinkLoss {
        case idle
        case suspended
        case abandoned
    }

    init(
        sink _: @escaping @Sendable ([UInt8]) -> Void,
        passthrough _: @escaping @Sendable ([UInt8]) -> Void,
        makeWriter _: @escaping @Sendable () -> ZmodemFileWriter,
        requestSource _: @escaping @Sendable (@escaping @Sendable (ZmodemFileSource?) -> Void) -> Void,
        onState _: @escaping @Sendable (ZmodemTransferInfo?) -> Void,
    ) {}

    func ingest(_: Data) {}
    func reset() {}
    func cancel() {}
    func resume() {}
    func abandonSuspended() {}
    func discardForeignTransfer() {}
    func discardInterruptedTransfer() {}

    func suspendForLostLink() -> LinkLoss {
        .idle
    }
}

enum ZmodemFileBridge {
    static func makeReceiveWriter(onSaved _: @escaping @Sendable (String, Int) -> Void) -> ZmodemFileWriter {
        fatalError("ZMODEM is off")
    }

    @MainActor
    static func requestUploadSource(_: @escaping @Sendable (ZmodemFileSource?) -> Void) {}
}

enum ZmodemStreamScanner {
    static func strip(_ bytes: [UInt8]) -> (bytes: [UInt8], removed: Bool) {
        (bytes, false)
    }
}
