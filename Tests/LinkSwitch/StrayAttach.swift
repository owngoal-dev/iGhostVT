import Dispatch
import Foundation
import Network
import XPC

// An attach that reaches the host once the tab has given up on it, and has the
// session over another connection: a reconnect replaced the transport that
// sent it, or a move went back. The host gives a device what another connection
// of its own holds, so the late attach takes the session. Here the host holds
// what comes direct (`.holdsAttach`), and the tab is on the relay by then. Also
// a session closed with no connection to it, over a slow relay.

private func reachDirect(_ host: SessionHost) {
    LoopbackHost.endpoint = host.directEndpoint
    RelayConfigurationStore.current = nil
}

private func reachRelayed(_ host: SessionHost) {
    LoopbackHost.endpoint = nil
    RelayConfigurationStore.current = relayConfiguration(to: host.relayEndpoint)
}

/// A tab whose transport goes with its attach held by the host, as
/// `TerminalSessionStore.reconnectNow` lets one go: what its next transport
/// takes over from it.
private func leaveAttachBehind(_ host: SessionHost) -> SessionOutputPosition {
    reachDirect(host)
    let tab = Tab(sessionID: host.sessionID)
    tab.transport.connect(takingOver: false)
    check(waitUntil(moveLimit) { host.read { $0.isHoldingAttach } }, "a tab's attach is at the host, unanswered")
    return tab.outputPosition
}

private func attachCount(_ client: SessionHost.Client?) -> Int {
    client?.operations.count { $0 == iGhostVTOperation.attachSession.rawValue } ?? 0
}

func runStrayAttachCases() {
    print("stray-attach: a replaced transport's attach lands once the next has the session")
    do {
        let host = SessionHost(relayDelay: 0.03, directFailure: .holdsAttach)
        let position = leaveAttachBehind(host)
        reachRelayed(host)
        let tab = Tab(sessionID: host.sessionID, outputPosition: position)
        tab.transport.connect(takingOver: false)
        check(waitUntil(moveLimit) { tab.isConnected }, "the tab reconnects")
        let current = host.read { $0.holder }
        check(host.read { _ in attachCount(current) == 1 && current?.isRelayed == true }, "through the relay")
        host.answerAttach()
        check(
            waitUntil(promptly) { host.read { $0.holder === current && attachCount(current) == 2 } },
            "the late attach takes the session, and the tab takes it back",
        )
        Thread.sleep(forTimeInterval: 0.3)
        check(tab.isConnected && !tab.wasHeldElsewhere, "and never shows it as held elsewhere")
        tab.transport.disconnect()
        host.stop()
    }

    print("stray-attach: a move's attach lands once the session is back on the relay")
    do {
        let host = SessionHost(relayDelay: 0.03, directFailure: .holdsAttach)
        let (tab, isPrinting) = relayedTab(host)
        LoopbackHost.endpoint = host.directEndpoint
        NotificationCenter.default.post(
            name: RemoteHostDirectory.hostsResolved,
            object: nil,
            userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
        )
        check(waitUntil(moveLimit) { host.read { $0.isHoldingAttach } }, "the session starts moving")
        tab.stopTyping()
        isPrinting.value = false
        // Once the attach's 5 s are over.
        check(waitUntil(5 + promptly) { host.read { $0.relayedAttachCount == 2 } }, "the session goes back to the relay")
        // Its answer read, so that the late attach follows a move that is over.
        Thread.sleep(forTimeInterval: 0.3)
        host.answerAttach()
        check(
            waitUntil(promptly) { host.read { $0.holder?.isRelayed == true && $0.relayedAttachCount == 3 } },
            "the late attach takes the session, and the tab takes it back",
        )
        Thread.sleep(forTimeInterval: 0.3)
        check(tab.isConnected && !tab.wasHeldElsewhere, "and never shows it as held elsewhere")
        tab.transport.disconnect()
        host.stop()
    }

    print("stray-attach: another window opens the session while a late attach may still land")
    do {
        let host = SessionHost(relayDelay: 0.03, directFailure: .holdsAttach)
        let position = leaveAttachBehind(host)
        reachRelayed(host)
        let tab = Tab(sessionID: host.sessionID, outputPosition: position)
        tab.transport.connect(takingOver: false)
        check(waitUntil(moveLimit) { tab.isConnected }, "the tab reconnects")
        let other = Tab(sessionID: host.sessionID)
        other.transport.connect(takingOver: true)
        check(waitUntil(moveLimit) { other.isConnected }, "the other window has the session")
        check(waitUntil(promptly) { tab.wasHeldElsewhere }, "the tab shows it as held elsewhere")
        Thread.sleep(forTimeInterval: 0.3)
        check(other.states.value == [.connecting, .connected], "and takes nothing back")
        other.transport.disconnect()
        tab.transport.disconnect()
        host.stop()
    }

    print("stray-attach: a session closed over a relay slower to its hello than a request's 6 s")
    do {
        let host = SessionHost(relayDelay: 3.2)
        reachRelayed(host)
        XPCDaemonTransport.killSession(host.sessionID, at: .remote(hostID: hostID))
        let closeSession = iGhostVTOperation.closeSession.rawValue
        check(
            waitUntil(15) { host.read { $0.clients.contains { $0.operations.contains(closeSession) } } },
            "the close reaches the host all the same",
        )
        host.stop()
    }
}
