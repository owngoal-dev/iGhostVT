import Darwin
import Dispatch
import Foundation
import Network

// How a `RelaySplice` ends, between two plain sockets: the relay's end of a
// leg, and the host's end of the hop into it. The relay closes a leg as soon
// as its device is gone. Output on its way to that device then finds the leg
// closed, while the last the device sent, its detach or close, may not have
// reached the host yet.

// A 1.6 host (`main.swift`) ends one at once.
#if !LEGACY_HOST

/// A splice, and the two sockets it runs between.
private struct SplicedSockets {
    let relay: Int32
    let host: Int32
    private(set) weak var splice: RelaySplice?

    init() {
        let queue = DispatchQueue(label: "relay-harness.splice")
        let (leg, acceptRelay) = Self.dial()
        let (hop, acceptHost) = Self.dial()
        let isUp = DispatchSemaphore(value: 0)
        let splice = RelaySplice(leg, hop, queue: queue)
        splice.onSettled = { _ in isUp.signal() }
        leg.start(queue: queue)
        relay = acceptRelay()
        queue.async { splice.start() }
        host = acceptHost()
        _ = isUp.wait(timeout: .now() + 5)
        self.splice = splice
    }

    /// A connection, not started, and what waits for the socket at its other
    /// end: one that takes in little without a read, so that what is sent
    /// to it soon stays in the splice.
    private static func dial() -> (NWConnection, accept: () -> Int32) {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var receiveByteCount: Int32 = 8 * 1024
        setsockopt(listener, SOL_SOCKET, SO_RCVBUF, &receiveByteCount, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(listener, $0, length)
                _ = getsockname(listener, $0, &length)
            }
        }
        listen(listener, 1)
        let port = NWEndpoint.Port(rawValue: UInt16(bigEndian: address.sin_port))!
        let connection = NWConnection(host: "127.0.0.1", port: port, using: RelaySplice.loopbackParameters())
        return (connection, {
            defer { close(listener) }
            return accept(listener, nil, nil)
        })
    }
}

/// Sends `byteCount` bytes and closes the socket once they have all left it.
private func sendLast(_ byteCount: Int, on socket: Int32) {
    var left = byteCount
    let bytes = [UInt8](repeating: 1, count: byteCount)
    while left > 0 {
        let sent = write(socket, bytes, left)
        guard sent > 0 else { break }
        left -= sent
    }
    _ = waitUntil {
        var unsent: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(socket, SOL_SOCKET, SO_NWRITE, &unsent, &length)
        return unsent == 0
    }
    close(socket)
}

/// Writes a little at a time until the splice finds the other side closed.
private func writeOutput(on socket: Int32) {
    for _ in 0 ..< 10 {
        _ = write(socket, "output", 6)
        usleep(5000)
    }
}

/// What can still be read, and whether the socket then ended, not just went quiet.
private func readToEnd(_ socket: Int32) -> (byteCount: Int, isEnded: Bool) {
    var patience = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    var total = 0
    while true {
        let count = read(socket, &buffer, buffer.count)
        guard count > 0 else { return (total, count == 0 || errno != EAGAIN) }
        total += count
    }
}

func checkSpliceEnds() {
    print("the end of a splice")
    // More than the splice gets rid of while the other side reads nothing.
    let lastBytes = 256 * 1024

    let late = SplicedSockets()
    sendLast(lastBytes, on: late.relay)
    writeOutput(on: late.host)
    let heard = readToEnd(late.host)
    check(
        heard.byteCount == lastBytes,
        "a host that was printing, and reads late, gets all a device sent before it left"
    )
    check(heard.isEnded && waitUntil { late.splice == nil }, "and the splice ends with it")
    close(late.host)

    let refused = SplicedSockets()
    sendLast(lastBytes, on: refused.host)
    writeOutput(on: refused.relay)
    check(readToEnd(refused.relay).byteCount == lastBytes, "as a device gets all a host sent before it hung up")
    close(refused.relay)

    let stuck = SplicedSockets()
    let left = Date()
    sendLast(lastBytes, on: stuck.relay)
    writeOutput(on: stuck.host)
    check(
        waitUntil(RelaySplice.lastBytesLimit + 3) { stuck.splice == nil },
        "a host that reads nothing does not keep the splice of a device that has left"
    )
    let held = Date().timeIntervalSince(left)
    print("    \(String(format: "%.1f", held)) s")
    check(held >= RelaySplice.lastBytesLimit, "but gets its time to take the last bytes")
    check(readToEnd(stuck.host).isEnded, "and its connection to the host is closed")
    close(stuck.host)
}

#endif
