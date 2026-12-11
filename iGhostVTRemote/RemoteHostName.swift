#if os(macOS)
    import Darwin
    import Foundation
#endif

/// Host name advertised over Bonjour and shown on remote clients.
enum RemoteHostName {
    static func current() -> String {
        #if os(macOS)
            if let name = Host.current().localizedName, !name.isEmpty {
                return RemoteAccess.sanitizedName(name)
            }
            var buffer = [CChar](repeating: 0, count: 256)
            if gethostname(&buffer, buffer.count) == 0 {
                var name = String(cString: buffer)
                if name.hasSuffix(".local") {
                    name.removeLast(6)
                }
                return RemoteAccess.sanitizedName(name)
            }
            return "iGhostVT"
        #else
            return RemoteAccess.sanitizedName(
                DeviceNaming.meaningful(DeviceNaming.mobileGestaltString("UserAssignedDeviceName")),
            )
        #endif
    }
}
