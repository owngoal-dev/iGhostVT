import CryptoKit
import Foundation

/// iGhostVT's `PairingExchange` on `PairingSPAKE2Plus` in place of the system's corecrypto: the same messages, byte
/// for byte, so either side pairs with the other.
final class PairingExchange {
    enum Role {
        case prover
        case verifier
    }

    enum Failure: Error {
        case setup(Int32)
        case badShare
        /// The other side's confirmation did not verify: a different code,
        /// or someone else's exchange.
        case mismatch
    }

    private let exchange: PairingSPAKE2Plus

    init(role: Role, code: String) throws {
        var (w0, w1, w1Point) = Self.scalars(code: code, wordByteCount: PairingSPAKE2Plus.scalarInputByteCount)
        var w0Scalar = [UInt8](w0), w1Scalar = [UInt8](w1)
        defer {
            PairingSPAKE2Plus.wipe(&w0Scalar)
            PairingSPAKE2Plus.wipe(&w1Scalar)
            w0.resetBytes(in: 0 ..< w0.count)
            w1.resetBytes(in: 0 ..< w1.count)
        }
        do {
            switch role {
            case .prover:
                exchange = try PairingSPAKE2Plus(proverW0: w0Scalar, w1: w1Scalar, context: Self.context)
            case .verifier:
                exchange = try PairingSPAKE2Plus(verifierW0: w0Scalar, L: [UInt8](w1Point), context: Self.context)
            }
        } catch {
            throw Failure.setup(-1)
        }
    }

    /// This side's public share.
    func makeShare() throws -> Data {
        do { return try exchange.makeShare() } catch { throw Failure.setup(-1) }
    }

    /// Any failure here or below ends the exchange (`PairingSPAKE2Plus`).
    func receiveShare(_ share: Data) throws {
        do { try exchange.receiveShare(share) } catch { throw Failure.badShare }
    }

    func makeConfirmation() throws -> Data {
        do { return try exchange.makeConfirmation() } catch { throw Failure.setup(-1) }
    }

    /// The session key, once the other side's confirmation verifies.
    func verifyConfirmation(_ confirmation: Data) throws -> SymmetricKey {
        do {
            return try SymmetricKey(data: exchange.verifyConfirmation(confirmation))
        } catch {
            throw Failure.mismatch
        }
    }
}
