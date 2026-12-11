import Darwin
import Dispatch
import Foundation

// Remote-access helper supervised by `ighostvtd` (`RemoteSupervisor`) over management fd 3.
// Drops from root to `mobile` on iOS before opening any network sockets.

private func dropToSessionUser() -> Bool {
    guard getuid() == 0 || geteuid() == 0 else { return true }
    guard let entry = getpwnam("mobile") else { return false }
    let uid = entry.pointee.pw_uid
    let gid = entry.pointee.pw_gid
    var groups = [gid_t(gid)]
    // Confirm drop succeeded by verifying re-escalation to uid 0 fails.
    guard setgroups(1, &groups) == 0,
          setgid(gid) == 0,
          setuid(uid) == 0,
          setuid(0) != 0
    else { return false }
    if let home = entry.pointee.pw_dir {
        setenv("HOME", home, 1)
    }
    setenv("USER", "mobile", 1)
    return true
}

signal(SIGPIPE, SIG_IGN)
// `dispatchMain()` terminates the main thread and dispatch workers block async signals,
// so SIGTERM must be delivered via a dispatch signal source.
signal(SIGTERM, SIG_IGN)
let terminationSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminationSource.setEventHandler { exit(EXIT_SUCCESS) }
terminationSource.activate()

guard dropToSessionUser() else {
    FileHandle.standardError.write(Data("ighostvtd-remote: could not drop privileges\n".utf8))
    exit(EXIT_FAILURE)
}

var descriptor = IOWire.socketDescriptor
var isDormant = false
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    if argument == IOWire.socketArgument, let value = arguments.popFirst().flatMap(Int32.init) {
        descriptor = value
    } else if argument == IOWire.dormantArgument {
        isDormant = true
    }
}

let service = RemoteService(managementDescriptor: descriptor, isDormant: isDormant)
service.start()
withExtendedLifetime(service) {
    dispatchMain()
}
