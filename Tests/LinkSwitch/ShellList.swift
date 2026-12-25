import Foundation
import XPC

/// What the app reads from the answer to `listShells`, from helpers that say which one Automatic starts and from older ones.
func runShellListCases() {
    func read(_ automatic: String?) -> XPCDaemonTransport.ShellList? {
        let reply = XPCWire.message(.listShells)
        xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, iGhostVTReplyCode.success.rawValue)
        let shells = xpc_array_create(nil, 0)
        for path in ["/bin/zsh", "/bin/sh"] {
            xpc_array_append_value(shells, xpc_string_create(path))
        }
        xpc_dictionary_set_value(reply, iGhostVTWireKey.shells, shells)
        if let automatic {
            xpc_dictionary_set_string(reply, iGhostVTWireKey.automaticShell, automatic)
        }
        return XPCDaemonTransport.shells(in: reply)
    }

    print("link-switch: the shells of a device")
    check(read("/bin/zsh") == .init(paths: ["/bin/zsh", "/bin/sh"], automatic: "/bin/zsh"), "with the one that Automatic starts")
    check(read(nil) == .init(paths: ["/bin/zsh", "/bin/sh"], automatic: nil), "the same list from a helper that has no word of it")
    check(read("zsh") == .init(paths: ["/bin/zsh", "/bin/sh"], automatic: nil), "and one that is no path is passed over")
}
