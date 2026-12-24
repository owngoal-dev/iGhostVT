import Dispatch
import Foundation
import Network
import XPC

// A host's spare connection (RemoteSpareLinks): dialled once a tab uses a
// host that says it takes spares, through TLS and a hello marked `spare`,
// then taken by the next tab — its reattach goes out at once, with no
// TLS and no hello of its own — or borrowed by the session list. Kept only
// while the app is active, outside Low Power Mode, on a cheap network.

/// Clients the host has seen, and how many of them still stand.
private func connections(_ host: SessionHost) -> (all: Int, open: Int, spares: Int) {
    host.read { host in
        let open = host.clients.filter { !$0.isClosed }
        return (host.clients.count, open.count, open.filter(\.isSpare).count)
    }
}

private func cheapNetwork() {
    RemoteSpareLinks.setActive(true)
    RemoteSpareLinks.setLowPowerMode(false)
    RemoteSpareLinks.setPath(isSatisfied: true, isFrugal: false, signature: "en0")
}

private func connectedTab(_ host: SessionHost) -> Tab {
    let tab = Tab(sessionID: host.sessionID)
    tab.transport.connect(takingOver: false)
    precondition(waitUntil(moveLimit) { tab.isConnected }, "the tab connects")
    return tab
}

func runSpareCases() {
    let attach = iGhostVTOperation.attachSession.rawValue
    let hello = iGhostVTOperation.hello.rawValue

    print("spares: a host after 1.7.0 (462), on a cheap network")
    do {
        let host = SessionHost(relayDelay: 0)
        host.queue.sync { host.takesSpares = true }
        LoopbackHost.endpoint = host.directEndpoint
        RelayConfigurationStore.current = nil
        cheapNetwork()
        let first = connectedTab(host)
        check(
            waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) },
            "a spare is through the hello once a tab uses the host"
        )
        check(connections(host).spares == 1, "its hello marked spare")
        check(host.read { $0.clients.first { $0.isSpare }?.operations } == [hello], "and nothing else sent on it")

        let before = connections(host)
        let spare = host.read { $0.clients.first { $0.isSpare } }
        let start = Date()
        let second = connectedTab(host)
        print("        the next tab connected in \(milliseconds(Date().timeIntervalSince(start)))")
        check(
            host.read { _ in spare?.operations.prefix(3) == [hello, iGhostVTOperation.ping.rawValue, attach] },
            "the next tab's reattach went over the spare, behind a ping for a sign of life",
        )
        check(
            host.read { _ in spare?.operations.filter { $0 == hello }.count == 1 },
            "with no second hello: the spare's answered it"
        )
        check(host.read { $0.holder === spare }, "and the session is there now")
        check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "another spare is dialled")
        check(connections(host).all == before.all + 1, "and that is the only connection the tab cost")

        print("spares: the session list borrows the spare")
        let listed = Locked<Bool?>(nil)
        let beforeList = connections(host)
        let reached = PairedRemoteHostStore.reached.value
        DaemonEndpoint.remote(hostID: hostID).request(.listSessions, decode: { _ in true }) { listed.value = $0 }
        check(waitUntil(promptly) { listed.value != nil } && listed.value == true, "the list is answered")
        check(connections(host).all == beforeList.all, "over no new connection")
        check(
            host.read { $0.clients.last { $0.isSpare && !$0.isClosed }?.operations.last }
                == iGhostVTOperation.listSessions.rawValue,
            "but the spare",
        )
        check(RemoteSpareLinks.isAnswered(hostID: hostID), "which stays a spare")
        check(
            PairedRemoteHostStore.reached.value == reached + 1,
            "and the host is noted as reached, as over a connection of its own"
        )

        print("spares: the session list when the spare died unnoticed")
        host.queue.sync { host.ignoresSpares = true }
        let unnoticed = host.read { $0.clients.last { $0.isSpare && !$0.isClosed } }
        listed.value = nil
        DaemonEndpoint.remote(hostID: hostID).request(.listSessions, decode: { _ in true }) { listed.value = $0 }
        check(
            waitUntil(RemoteSpareLinks.borrowLimit + promptly) { listed.value != nil } && listed.value == true,
            "once the spare has had its time, the list is answered over a link of its own",
        )
        host.queue.sync { host.ignoresSpares = false }
        check(
            waitUntil(moveLimit) {
                RemoteSpareLinks.isAnswered(hostID: hostID)
                    && host.read { $0.clients.filter { $0.isSpare && !$0.isClosed }.allSatisfy { $0 !== unnoticed } }
            },
            "and another spare takes the dead one's place",
        )

        // Heard from a moment ago and dead since: nothing says so but
        // silence.
        print("spares: a tab takes a spare that died unnoticed")
        for (name, sessionID) in [("a reattach", host.sessionID), ("a new session", nil)] as [(String, UInt64?)] {
            check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "a spare is there")
            host.queue.sync { host.ignoresSpares = true }
            let dead = host.read { $0.clients.last { $0.isSpare && !$0.isClosed } }
            let tab = Tab(sessionID: sessionID)
            let start = Date()
            tab.transport.connect(takingOver: true)
            let isConnected = waitUntil(2 + moveLimit) { tab.isConnected }
            print("        after \(milliseconds(Date().timeIntervalSince(start)))")
            check(isConnected, "\(name) connects all the same")
            check(
                !tab.states.value.contains { if case .disconnected = $0 { true } else { false } },
                "and the tab never showed a loss"
            )
            check(waitUntil(promptly) { host.read { _ in dead?.isClosed == true } }, "the dead spare is closed")
            check(
                !host.read { $0.ignoredOperations.contains(iGhostVTOperation.openSession.rawValue) },
                "and was never asked to open a session"
            )
            host.queue.sync { host.ignoresSpares = false }
            tab.transport.disconnect()
        }

        print("spares: a direct spare that died unnoticed, and only the relay reaches the host now")
        do {
            check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "a spare is there")
            host.queue.sync { host.ignoresSpares = true }
            let nowhere = SilentListener()
            race(direct: nowhere.endpoint, relay: host.relayEndpoint)
            let tab = Tab(sessionID: host.sessionID)
            tab.transport.connect(takingOver: true)
            check(waitUntil(2 + moveLimit) { tab.isConnected }, "a tab that takes it connects")
            check(host.read { $0.holder?.isRelayed == true }, "through the relay")
            tab.transport.disconnect()
            host.queue.sync { host.ignoresSpares = false }
            LoopbackHost.endpoint = host.directEndpoint
            RelayConfigurationStore.current = nil
            NotificationCenter.default.post(name: RelayConfigurationStore.didChange, object: nil)
            nowhere.stop()
        }

        print("spares: dropped while the network is expensive or constrained, in Low Power Mode, or the app inactive")
        for (name, set, unset) in [
            (
                "an expensive network",
                { RemoteSpareLinks.setPath(isSatisfied: true, isFrugal: true, signature: "en0") },
                cheapNetwork
            ),
            ("Low Power Mode", { RemoteSpareLinks.setLowPowerMode(true) }, { RemoteSpareLinks.setLowPowerMode(false) }),
            ("an inactive app", { RemoteSpareLinks.setActive(false) }, { RemoteSpareLinks.setActive(true) }),
        ] as [(String, () -> Void, () -> Void)] {
            set()
            check(
                waitUntil(promptly) { RemoteSpareLinks.spareCount == 0 && connections(host).spares == 0 },
                "\(name): none is kept"
            )
            Thread.sleep(forTimeInterval: 0.5)
            check(RemoteSpareLinks.spareCount == 0, "\(name): none is dialled")
            unset()
            check(
                waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) },
                "and one is dialled once that ends"
            )
        }

        print("spares: dropped when the network changes, and dialled again on the new one")
        let spareBefore = host.read { $0.clients.last { $0.isSpare && !$0.isClosed } }
        RemoteSpareLinks.setPath(isSatisfied: true, isFrugal: false, signature: "en1")
        check(waitUntil(promptly) { host.read { _ in spareBefore?.isClosed == true } }, "the old one is closed")
        check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "and a new one is through")

        print("spares: a spare not heard from lately")
        RemoteDaemonLink.spareQuietLimit = 0
        let quiet = host.read { $0.clients.last { $0.isSpare && !$0.isClosed } }
        let fourth = connectedTab(host)
        check(
            host.read { $0.holder !== quiet && $0.holder?.isSpare == false },
            "is not the next tab's, which dials its own"
        )
        check(waitUntil(promptly) { host.read { _ in quiet?.isClosed == true } }, "and is closed")
        RemoteDaemonLink.spareQuietLimit = RemoteAccess.linkPingInterval * 2
        check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "another is dialled")

        print("spares: the relay changes")
        let old = host.read { $0.clients.last { $0.isSpare && !$0.isClosed } }
        NotificationCenter.default.post(name: RelayConfigurationStore.didChange, object: nil)
        check(waitUntil(promptly) { host.read { _ in old?.isClosed == true } }, "the spare dialled before is closed")
        check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "and another dialled")

        print("spares: a host no longer paired")
        let paired = LoopbackHost.paired
        LoopbackHost.paired = nil
        let unpaired = Tab(sessionID: host.sessionID)
        let holder = host.read { $0.holder }
        unpaired.transport.connect(takingOver: true)
        Thread.sleep(forTimeInterval: 0.5)
        check(!unpaired.isConnected && host.read { $0.holder } === holder, "its spare opens nothing for a tab")
        NotificationCenter.default.post(name: PairedRemoteHostStore.didChange, object: nil)
        check(
            waitUntil(promptly) { RemoteSpareLinks.spareCount == 0 && connections(host).spares == 0 },
            "and none is kept to it"
        )
        LoopbackHost.paired = paired
        NotificationCenter.default.post(name: PairedRemoteHostStore.didChange, object: nil)
        check(
            waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) },
            "one is dialled once it is paired again"
        )

        print("spares: a spare the host closes")
        let lost = host.read { $0.clients.last { $0.isSpare && !$0.isClosed } }
        host.queue.sync { lost?.frames.close(reason: "dropped") }
        check(waitUntil(promptly) { !RemoteSpareLinks.isAnswered(hostID: hostID) }, "is let go")
        let third = connectedTab(host)
        check(third.isConnected, "a tab meanwhile connects as without one")
        check(
            waitUntil(RemoteSpareLinks.retryDelay + moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) },
            "and another spare follows, after a pause"
        )

        for tab in [first, second, third, fourth] {
            tab.transport.disconnect()
        }
        RemoteSpareLinks.setActive(false)
        _ = waitUntil(promptly) { RemoteSpareLinks.spareCount == 0 }
        host.stop()
    }
    // Every tab of the case above is gone: past the grace, the host is not
    // in use.
    Thread.sleep(forTimeInterval: RemoteSpareLinks.useGrace + 0.3)

    // A spare dialled when only the relay reached the host; Bonjour found
    // it since, while no link was there to hear of it.
    print("spares: a relayed spare, and the host on this network by the time a tab takes it")
    do {
        let host = SessionHost(relayDelay: 0)
        host.queue.sync { host.takesSpares = true }
        LoopbackHost.endpoint = nil
        RelayConfigurationStore.current = relayConfiguration(to: host.relayEndpoint)
        cheapNetwork()
        let first = connectedTab(host)
        check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "a spare is through the relay")
        LoopbackHost.endpoint = host.directEndpoint
        let second = connectedTab(host)
        check(
            waitUntil(moveLimit) { host.read { $0.holder?.isRelayed == false } },
            "the tab that takes it moves direct"
        )
        check(second.isConnected, "and stays connected")
        first.transport.disconnect()
        second.transport.disconnect()
        RemoteSpareLinks.setActive(false)
        _ = waitUntil(promptly) { RemoteSpareLinks.spareCount == 0 }
        RelayConfigurationStore.current = nil
        host.stop()
    }
    Thread.sleep(forTimeInterval: RemoteSpareLinks.useGrace + 0.3)

    print("spares: a relayed spare, and direct fails the tab it moves")
    do {
        let interval = RemoteDaemonLink.upgradeInterval
        RemoteDaemonLink.upgradeInterval = 1
        let host = SessionHost(relayDelay: 0, directFailure: .closesOnAttach)
        host.queue.sync { host.takesSpares = true }
        LoopbackHost.endpoint = nil
        RelayConfigurationStore.current = relayConfiguration(to: host.relayEndpoint)
        cheapNetwork()
        let first = connectedTab(host)
        check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "a spare is through the relay")
        LoopbackHost.endpoint = host.directEndpoint
        let second = connectedTab(host)
        let tries = { host.read { $0.clients.count { !$0.isRelayed && !$0.isSpare && $0.operations.contains(hello) } } }
        _ = waitUntil(moveLimit) { tries() > 0 }
        Thread.sleep(forTimeInterval: 4)
        check(tries() == 1, "it is tried once, not again every time the tab is back on the relay (\(tries()))")
        check(second.isConnected, "where the tab stays")
        first.transport.disconnect()
        second.transport.disconnect()
        RemoteSpareLinks.setActive(false)
        _ = waitUntil(promptly) { RemoteSpareLinks.spareCount == 0 }
        RemoteDaemonLink.upgradeInterval = interval
        RelayConfigurationStore.current = nil
        host.stop()
    }
    Thread.sleep(forTimeInterval: RemoteSpareLinks.useGrace + 0.3)

    print("spares: kept for a while after the last tab of a host goes")
    do {
        let host = SessionHost(relayDelay: 0)
        host.queue.sync { host.takesSpares = true }
        let hop = DelayHop(to: host.directEndpoint, oneWay: 0)
        LoopbackHost.endpoint = hop.endpoint
        RelayConfigurationStore.current = nil
        cheapNetwork()
        var left = Date()
        do {
            let tab = connectedTab(host)
            check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "a spare is through")
            check(hop.offeredProtocol == [true, false], "having offered no False Start, which the tab's own link did")
            tab.transport.disconnect()
            left = Date()
        }
        check(
            waitUntil(RemoteSpareLinks.useGrace + promptly) {
                RemoteSpareLinks.spareCount == 0 && connections(host).spares == 0
            },
            "it is closed",
        )
        check(Date().timeIntervalSince(left) >= RemoteSpareLinks.useGrace, "once the grace is over")
        host.stop()
    }

    print("spares: a host as 1.7.0 (462), which takes none")
    do {
        let host = SessionHost(relayDelay: 0)
        LoopbackHost.endpoint = host.directEndpoint
        RelayConfigurationStore.current = nil
        cheapNetwork()
        let tab = connectedTab(host)
        Thread.sleep(forTimeInterval: 1)
        check(RemoteSpareLinks.spareCount == 0, "is sent none")
        check(connections(host).all == 1, "and sees only the tab's connection")
        tab.transport.disconnect()
        host.stop()
    }

    Thread.sleep(forTimeInterval: RemoteSpareLinks.useGrace + 0.3)

    print("spares: a spare that died unnoticed, its host now one that takes none")
    do {
        let host = SessionHost(relayDelay: 0)
        host.queue.sync { host.takesSpares = true }
        LoopbackHost.endpoint = host.directEndpoint
        RelayConfigurationStore.current = nil
        cheapNetwork()
        let first = connectedTab(host)
        check(waitUntil(moveLimit) { RemoteSpareLinks.isAnswered(hostID: hostID) }, "a spare is there")
        let dialled = { host.read { $0.clients.count { $0.isSpare } } }
        let before = dialled()
        host.queue.sync {
            host.ignoresSpares = true
            host.takesSpares = false
        }
        let second = Tab(sessionID: host.sessionID)
        second.transport.connect(takingOver: true)
        check(waitUntil(2 + moveLimit) { second.isConnected }, "a tab that takes it connects")
        Thread.sleep(forTimeInterval: 1)
        check(
            dialled() == before + 1,
            "the host is sent no spare but the one dialled as the tab took the dead one (\(dialled() - before))"
        )
        // The spare's heartbeat goes on, over the connection that answered.
        check(
            waitUntil(RemoteAccess.linkPingInterval * 2 + promptly) {
                host.read { $0.holder?.operations.contains(iGhostVTOperation.ping.rawValue) == true }
            },
            "and is asked for a sign of life once the tab is quiet",
        )
        first.transport.disconnect()
        second.transport.disconnect()
        host.stop()
    }
    Thread.sleep(forTimeInterval: RemoteSpareLinks.useGrace + 0.3)

    print("spares: a host that takes them, but no tab uses")
    do {
        let host = SessionHost(relayDelay: 0)
        host.queue.sync { host.takesSpares = true }
        LoopbackHost.endpoint = host.directEndpoint
        RelayConfigurationStore.current = nil
        cheapNetwork()
        let listed = Locked<Bool?>(nil)
        DaemonEndpoint.remote(hostID: hostID).request(.listSessions, decode: { _ in true }) { listed.value = $0 }
        check(waitUntil(promptly) { listed.value == true }, "the session list is answered")
        Thread.sleep(forTimeInterval: 1)
        check(RemoteSpareLinks.spareCount == 0, "and no spare is dialled for it")
        host.stop()
    }

    RemoteSpareLinks.setActive(false)
    LoopbackHost.endpoint = nil
}
