import Darwin
import Dispatch

signal(SIGPIPE, SIG_IGN)
// Keep SIGCHLD default: SIG_IGN auto-reaps children and can deadlock waitpid.
signal(SIGCHLD, SIG_DFL)

var socketDescriptor = IOWire.socketDescriptor
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    if argument == IOWire.socketArgument, let value = arguments.popFirst(), let parsed = Int32(value) {
        socketDescriptor = parsed
    } else {
        fputs("usage: \(IOWire.executableName) \(IOWire.socketArgument) <fd>\n", stderr)
        exit(64)
    }
}

guard fcntl(socketDescriptor, F_GETFD) >= 0 else {
    fputs(
        "\(IOWire.executableName): descriptor \(socketDescriptor) is not open; ighostvtd starts this program\n",
        stderr,
    )
    exit(64)
}

autoreleasepool {
    let host = IOHost(descriptor: socketDescriptor)
    host.start()
    withExtendedLifetime(host) {
        dispatchMain()
    }
}
