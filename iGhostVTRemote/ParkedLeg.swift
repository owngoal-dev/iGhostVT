import CryptoKit
import Dispatch
import Foundation
import Network

/// One leg parked at the relay: dialled, signed against this connection's
/// challenge, then waiting for the `incoming` that joins an app's
/// connection to it. Everything runs on `queue`; `onEnd` is called once,
/// there.
final class ParkedLeg: @unchecked Sendable {
    enum End {
        /// An app's connection, and where it came from.
        case joined(NWConnection, from: String?)
        /// Closed, by either end, after this long parked; nil when it never
        /// was.
        case closed(parkedFor: TimeInterval?)
        /// The relay said no.
        case refused(String)
    }

    private let control: RelayControlConnection
    private let queue: DispatchQueue
    private let relayID: String
    private var parkedAt: Date?
    private var onEnd: ((End) -> Void)?

    /// Until the relay's answer, as a call back has.
    private static let answerLimit: TimeInterval = 15

    init(configuration: RelayConfiguration, queue: DispatchQueue) {
        control = RelayControlConnection(configuration: configuration, queue: queue)
        self.queue = queue
        relayID = configuration.relayID
    }

    func start(hostID: String, hostKey: P256.Signing.PrivateKey, onEnd: @escaping (End) -> Void) {
        queue.async { [self] in
            self.onEnd = onEnd
            queue.asyncAfter(deadline: .now() + Self.answerLimit) { [self] in
                if parkedAt == nil {
                    end(.closed(parkedFor: nil))
                }
            }
            control.start { [self] ready in
                guard case .success = ready else { return end(.closed(parkedFor: nil)) }
                control.receiveHello(expecting: relayID) { [self] hello in
                    guard case let .success(nonce) = hello else { return end(.closed(parkedFor: nil)) }
                    let message = RelayControl.signedMessage(
                        role: .park,
                        relayID: relayID,
                        nonce: nonce,
                        parameter: hostID
                    )
                    guard let signature = RelayControl.sign(message, with: hostKey) else {
                        return end(.refused("could not sign"))
                    }
                    control.send(["role": RelayControl.Role.park.rawValue, "hostID": hostID, "hostSig": signature])
                    control.receiveAnswer { [self] answer in
                        switch answer {
                        case .success:
                            parked()
                        case let .failure(.refused(reason)):
                            end(.refused(reason))
                        case .failure:
                            end(.closed(parkedFor: nil))
                        }
                    }
                }
            }
        }
    }

    private func parked() {
        let parkedAt = Date()
        self.parkedAt = parkedAt
        control.receiveFrame { [self] frame in
            guard case let .success(frame) = frame, frame["type"] as? String == "incoming" else {
                return end(.closed(parkedFor: Date().timeIntervalSince(parkedAt)))
            }
            end(.joined(control.detach(), from: frame["from"] as? String))
        }
    }

    /// Closes it, unless it is joined already; from any queue.
    func close() {
        queue.async { [self] in
            end(.closed(parkedFor: nil))
        }
    }

    private func end(_ outcome: End) {
        guard let onEnd else { return }
        self.onEnd = nil
        if case .joined = outcome {} else {
            control.close()
        }
        onEnd(outcome)
    }
}
