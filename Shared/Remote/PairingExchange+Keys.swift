import CryptoKit
import Foundation

/// What both sides derive around the exchange, in iGhostVT and in Ghost Remote.
extension PairingExchange {
    /// The additional data both sides bind into the transcript (≤ 20 bytes).
    static let context = Array("ighostvt-pair-v1".utf8)

    /// The device key a pairing leaves behind: 32 bytes, bound to both ids.
    static func deviceKey(sessionKey: SymmetricKey, hostID: String, deviceID: String) -> Data {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: sessionKey,
            salt: Data("ighostvt-device-key-v1".utf8),
            info: Data((hostID + "\n" + deviceID).utf8),
            outputByteCount: 32,
        )
        return key.withUnsafeBytes { Data($0) }
    }

    // MARK: - Scalars

    /// Derives corecrypto w0/w1: corecrypto computes `(w mod (n - 1)) + 1`, so pass zero-padded `t - 1`
    /// and let CryptoKit compute `L = t1 * G` to match corecrypto's point derivation.
    static func scalars(code: String, wordByteCount: Int) -> (w0: Data, w1: Data, w1Point: Data) {
        func derive(_ label: String) -> (scalar: Data, key: P256.KeyAgreement.PrivateKey) {
            for counter in 0 ..< 256 {
                let candidate = HKDF<SHA256>.deriveKey(
                    inputKeyMaterial: SymmetricKey(data: Data(code.utf8)),
                    salt: Data("ighostvt-pairing-v1".utf8),
                    info: Data("\(label)-\(counter)".utf8),
                    outputByteCount: 32,
                )
                let raw = candidate.withUnsafeBytes { Data($0) }
                guard let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw) else { continue }
                let padding = Data(count: max(0, wordByteCount - 32))
                return (padding + minusOne(raw), key)
            }
            // 256 rejections in a row is a 2^-8000 event.
            fatalError("no P-256 scalar for the pairing code")
        }
        let w1 = derive("w1")
        return (derive("w0").scalar, w1.scalar, w1.key.publicKey.x963Representation)
    }

    /// Big-endian t − 1 for t ≥ 1.
    private static func minusOne(_ value: Data) -> Data {
        var bytes = [UInt8](value)
        var index = bytes.count - 1
        while index > 0, bytes[index] == 0 {
            bytes[index] = 0xFF
            index -= 1
        }
        bytes[index] &-= 1
        return Data(bytes)
    }
}
