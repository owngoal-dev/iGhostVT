import Darwin
import Network

/// Where a harness listens: a free port below the range dials leave from
/// (`net.inet.ip.portrange.first`, 49152), never one the system picks.
///
/// The system picks from that range, so a listener can get a port D that a
/// connection this process accepted on a port X came from. Network.framework
/// then makes a dial to D leave from X, and the kernel refuses it ("Address
/// already in use") while that old pair is in TIME_WAIT.
enum ListenerPort {
    /// Short of `RemoteAccess.port`, which this Mac's own daemon may hold.
    private static let range: ClosedRange<UInt16> = 30000 ... 44999

    static func free() -> NWEndpoint.Port {
        for _ in 0 ..< 100 {
            let port = UInt16.random(in: range)
            if isFree(port) {
                return NWEndpoint.Port(rawValue: port)!
            }
        }
        fatalError("no free port to listen on in \(range)")
    }

    /// On IPv4 and on IPv6: a listener takes both.
    private static func isFree(_ port: UInt16) -> Bool {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        var address6 = sockaddr_in6()
        address6.sin6_family = sa_family_t(AF_INET6)
        address6.sin6_port = port.bigEndian
        return canBind(AF_INET, &address) && canBind(AF_INET6, &address6)
    }

    private static func canBind<Address>(_ family: Int32, _ address: inout Address) -> Bool {
        let socket = Darwin.socket(family, SOCK_STREAM, 0)
        defer { close(socket) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, socklen_t(MemoryLayout<Address>.size)) == 0
            }
        }
    }
}
