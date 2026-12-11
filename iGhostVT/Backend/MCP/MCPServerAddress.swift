import Darwin
import Foundation

/// MCP server endpoint URLs (loopback plus `.local` hostname or LAN IPv4).
enum MCPServerAddress {
    static var all: [String] {
        [url(host: "127.0.0.1")] + (networkHost().map { [url(host: $0)] } ?? [])
    }

    private static func url(host: String) -> String {
        "http://\(host):\(MCPConsent.port)/mcp"
    }

    private static func networkHost() -> String? {
        if let name = localHostName() {
            return name.lowercased() + ".local"
        }
        return RemoteNetwork.localIPv4()
    }

    /// Looked up via dlopen: SystemConfiguration hides `SCDynamicStoreCopyLocalHostName` from iOS/Catalyst headers.
    private static func localHostName() -> String? {
        typealias CopyLocalHostName = @convention(c) (UnsafeRawPointer?) -> Unmanaged<CFString>?
        guard let library = dlopen(
            "/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration",
            RTLD_LAZY,
        ),
            let symbol = dlsym(library, "SCDynamicStoreCopyLocalHostName")
        else { return nil }
        let copy = unsafeBitCast(symbol, to: CopyLocalHostName.self)
        guard let name = copy(nil)?.takeRetainedValue() as String?, !name.isEmpty else {
            return nil
        }
        return name
    }
}
