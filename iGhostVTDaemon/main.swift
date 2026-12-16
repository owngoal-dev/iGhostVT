import Darwin
import Dispatch

signal(SIGPIPE, SIG_IGN)
// Keep SIGCHLD default: SIG_IGN auto-reaps children and can deadlock waitpid.
signal(SIGCHLD, SIG_DFL)

var adopted: IOSupervisor.Kept?
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    if argument == IOWire.adoptArgument, let value = arguments.popFirst() {
        adopted = IOSupervisor.Kept(argument: value)
        // A device's launchd-started image ignores SIGTERM and has libxpc act on it; this one inherits only the ignoring.
        signal(SIGTERM, SIG_DFL)
    }
}

autoreleasepool {
    let server = DaemonServer(adopting: adopted)
    // Paced retries ride out brief mach-service handover during upgrades instead of triggering launchd throttling.
    var started = false
    for attempt in 1 ... 10 {
        do {
            try server.start()
            started = true
            break
        } catch {
            DaemonFileLog.log("listener bootstrap attempt \(attempt) failed, retrying")
            sleep(1)
        }
    }
    guard started else {
        DaemonFileLog.log("listener bootstrap failed for good, exiting")
        DaemonFileLog.flush()
        exit(EXIT_FAILURE)
    }
    withExtendedLifetime(server) {
        dispatchMain()
    }
}
