import CryptoKit
import Foundation
@testable import GhostPairing
@testable import SystemPairing

// Ghost Remote's pairing (`GhostRemote/PairingExchange.swift`, on p256-m) against the one iGhostVT runs on the system's
// corecrypto (`Shared/Remote/PairingExchange.swift`), in both roles.

private typealias Ghost = GhostPairing.PairingExchange
private typealias Host = SystemPairing.PairingExchange

private var counts: [String: Int] = [:]
private var failures = 0

private func check(_ name: String, _ ok: Bool) {
    counts[name, default: 0] += 1
    if !ok {
        failures += 1
        print("FAIL \(name)")
    }
}

private func fails(_ body: () throws -> Void) -> Bool {
    do { try body() } catch { return true }
    return false
}

private func isMismatch(_ body: () throws -> Void) -> Bool {
    do { try body() } catch Ghost.Failure.mismatch { return true } catch Host.Failure.mismatch { return true } catch {}
    return false
}

private func isBadShare(_ body: () throws -> Void) -> Bool {
    do { try body() } catch Ghost.Failure.badShare { return true } catch {}
    return false
}

private func randomCode(notLike other: String? = nil) -> String {
    let code = String(format: "%06d", Int.random(in: 0 ..< 1_000_000))
    return code == other ? randomCode(notLike: other) : code
}

private func bytes(_ key: SymmetricKey) -> Data {
    key.withUnsafeBytes { Data($0) }
}

/// Both sides with each other's share.
private func exchanged(app: Ghost, host: Host) throws {
    let appShare = try app.makeShare(), hostShare = try host.makeShare()
    check("a share is 65 bytes", appShare.count == 65 && hostShare.count == 65)
    try host.receiveShare(appShare)
    try app.receiveShare(hostShare)
}

do {
    // Leading zeros and the ends of the range, then random codes.
    for code in ["000000", "000001", "012345", "999999"] + (0 ..< 200).map({ _ in randomCode() }) {
        for (role, hostRole) in [(Ghost.Role.prover, Host.Role.verifier), (.verifier, .prover)] {
            let app = try Ghost(role: role, code: code), host = try Host(role: hostRole, code: code)
            try exchanged(app: app, host: host)
            let appTag = try app.makeConfirmation(), hostTag = try host.makeConfirmation()
            let appKey = try app.verifyConfirmation(hostTag), hostKey = try host.verifyConfirmation(appTag)
            check("Ghost Remote as \(role): same session key", bytes(appKey) == bytes(hostKey))
            check(
                "Ghost Remote as \(role): same device key",
                Ghost.deviceKey(sessionKey: appKey, hostID: "host", deviceID: "device")
                    == Host.deviceKey(sessionKey: hostKey, hostID: "host", deviceID: "device"),
            )
        }
    }

    for _ in 0 ..< 100 {
        let code = randomCode()
        var app = try Ghost(role: .prover, code: randomCode(notLike: code)), host = try Host(role: .verifier, code: code)
        try exchanged(app: app, host: host)
        let appTag = try app.makeConfirmation()
        var hostTag = try host.makeConfirmation()
        check("a wrong code is rejected by the host", isMismatch { _ = try host.verifyConfirmation(appTag) })
        check("a wrong code is rejected by Ghost Remote", isMismatch { _ = try app.verifyConfirmation(hostTag) })
        check("a rejected exchange stays closed", fails { _ = try app.verifyConfirmation(hostTag) })

        app = try Ghost(role: .prover, code: code)
        host = try Host(role: .verifier, code: code)
        try exchanged(app: app, host: host)
        hostTag = try host.makeConfirmation()
        hostTag[Int.random(in: 0 ..< 32)] ^= UInt8(1 << Int.random(in: 0 ..< 8))
        check("a changed confirmation is rejected", isMismatch { _ = try app.verifyConfirmation(hostTag) })

        app = try Ghost(role: .prover, code: code)
        var share = try Host(role: .verifier, code: code).makeShare()
        share[Int.random(in: 1 ..< 65)] ^= UInt8(1 << Int.random(in: 0 ..< 8))
        check("a changed share is rejected", isBadShare { try app.receiveShare(share) })
        check("no confirmation after a bad share", fails { _ = try app.makeConfirmation() })
    }

    let code = randomCode()
    let share = try Host(role: .verifier, code: code).makeShare()
    for (name, bad) in [
        ("short", share.dropLast()), ("long", share + Data([0])), ("empty", Data()),
        ("compressed", Data([0x02]) + share[1 ..< 33]), ("zero", Data(count: 65)),
        ("infinity", Data([0x04]) + Data(count: 64)),
    ] {
        let app = try Ghost(role: .prover, code: code)
        _ = try app.makeShare()
        check("a malformed share is rejected (\(name))", isBadShare { try app.receiveShare(Data(bad)) })
    }
    let mirror = try Ghost(role: .prover, code: code)
    let own = try mirror.makeShare()
    check("its own share is rejected", isBadShare { try mirror.receiveShare(own) })
    let early = try Ghost(role: .prover, code: code)
    check("no confirmation before the shares", fails { _ = try early.makeConfirmation() })
    for length in [0, 16, 31, 33] {
        let app = try Ghost(role: .prover, code: code), host = try Host(role: .verifier, code: code)
        try exchanged(app: app, host: host)
        let tag = try host.makeConfirmation() + Data([0])
        check("a confirmation of another length is rejected", isMismatch { _ = try app.verifyConfirmation(tag.prefix(length)) })
    }
} catch {
    check("an exchange threw \(error)", false)
}

for (name, count) in counts.sorted(by: { $0.key < $1.key }) {
    print("  ok   \(name) (\(count))")
}
print(failures == 0 ? "pairing-interop: all checks passed" : "pairing-interop: \(failures) failed")
exit(failures == 0 ? 0 : 1)
