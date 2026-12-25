import CP256
import CryptoKit
import Foundation
import Security

/// SPAKE2+ on P-256 with SHA-256, HKDF and HMAC-SHA256: byte for byte the
/// exchange iGhostVT runs with the system's corecrypto (`ccspake_cp_256()`,
/// `ccspake_mac_hkdf_hmac_sha256()`). The curve arithmetic is p256-m
/// (`CP256`, Shared/P256), the hashing CryptoKit.
///
/// That corecrypto variant predates RFC 9383 and differs from it:
///
/// - w0 and w1 arrive as `scalarInputByteCount` (40) big-endian bytes and
///   are used as (w mod (n − 1)) + 1; the verifier holds w0 and L = w1·G.
/// - Shares: X = x·G + w0·M (prover), Y = y·G + w0·N (verifier), with M and
///   N from RFC 9383 §4, sent uncompressed (65 bytes).
/// - Z = x·(Y − w0·N) = y·(X − w0·M), V = w1·(Y − w0·N) = y·L.
/// - TT = len(X) X len(Y) Y len(Z) Z len(V) V len(w0) w0, lengths 8-byte
///   little-endian, points uncompressed, w0 32 bytes. No context,
///   identities, M or N in TT.
/// - SHA-256(TT) = CK ‖ SK, 16 bytes each; SK is the session key.
/// - K1 ‖ K2 = HKDF-SHA256(salt: none, IKM: CK, info: "ConfirmationKeys"
///   ‖ context), 16 bytes each; the context (≤ 20 bytes) is bound here only.
/// - The prover confirms with HMAC-SHA256(K2, Y), the verifier with
///   HMAC-SHA256(K1, X): each MACs the share it received.
///
/// The call order follows corecrypto's: each step once, both shares before
/// either confirmation.
final class PairingSPAKE2Plus {
    enum Failure: Error {
        case invalidInput
        case callSequence
        case invalidShare
        case mismatch
        case random
        /// An earlier call failed; the exchange is over.
        case aborted
    }

    static let scalarInputByteCount = 40
    static let shareByteCount = 65
    static let confirmationByteCount = 32
    static let sessionKeyByteCount = 16
    static let maxContextByteCount = 20

    /// RFC 9383 §4, P-256 (x ‖ y).
    private static let pointM = hex(
        "886e2f97ace46e55ba9dd7242579f2993b64e16ef3dcab95afd497333d8fa12f"
            + "5ff355163e43ce224e0b0e65ff02ac8e5c7be09419c785e0ca547d55a12e2d20",
    )
    private static let pointN = hex(
        "d8bbd6c639c62937b04d997f38c3770719c629d7014d49a24b4f98baa1292b49"
            + "07d60aa6bfade45008a636337f5168c64d9bd36034808cd564490b1e656edbe7",
    )
    private static let confirmationLabel = Array("ConfirmationKeys".utf8)

    private let isProver: Bool
    private let context: [UInt8]
    private var w0: [UInt8]
    /// w1 for the prover, L for the verifier.
    private var w1: [UInt8]
    private var verifierL: [UInt8]
    private var scalar: [UInt8] = []
    private var share: [UInt8] = []
    private var peerShare: [UInt8] = []
    private var digest: [UInt8] = []
    private var processed = false
    private var generated = false
    private var computedConfirmation = false
    private var verifiedConfirmation = false
    private var aborted = false

    /// - Parameter ephemeralScalar: x, for known-answer tests only; nil
    ///   draws it at random.
    init(proverW0 w0: [UInt8], w1: [UInt8], context: [UInt8], ephemeralScalar: [UInt8]? = nil) throws {
        isProver = true
        self.context = context
        self.w0 = try Self.reduce(w0)
        self.w1 = try Self.reduce(w1)
        verifierL = []
        try Self.check(context: context)
        if let ephemeralScalar { try setScalar(ephemeralScalar) }
    }

    /// - Parameter L: w1·G, uncompressed (65 bytes).
    init(verifierW0 w0: [UInt8], L: [UInt8], context: [UInt8], ephemeralScalar: [UInt8]? = nil) throws {
        isProver = false
        self.context = context
        self.w0 = try Self.reduce(w0)
        w1 = []
        verifierL = try Self.decode(L)
        try Self.check(context: context)
        if let ephemeralScalar { try setScalar(ephemeralScalar) }
    }

    deinit {
        wipeSecrets()
    }

    /// This side's share, uncompressed (65 bytes).
    func makeShare() throws -> Data {
        try step {
            guard !generated else { throw Failure.callSequence }
            try generateShare()
            generated = true
            return Data([0x04] + share)
        }
    }

    /// The other side's share: Z, V and the transcript hash.
    func receiveShare(_ data: Data) throws {
        try step {
            guard !processed else { throw Failure.callSequence }
            let received = try Self.decode([UInt8](data))
            try generateShare()
            guard received != share else { throw Failure.invalidShare }

            var blind = [UInt8](), unblinded = [UInt8](), z = [UInt8](), v = [UInt8](), transcript = [UInt8]()
            defer {
                Self.wipe(&blind)
                Self.wipe(&unblinded)
                Self.wipe(&z)
                Self.wipe(&v)
                Self.wipe(&transcript)
            }
            // T = Q − w0·N (prover) or Q − w0·M (verifier)
            blind = try Self.mul(w0, isProver ? Self.pointN : Self.pointM)
            unblinded = try Self.sub(received, blind)
            z = try Self.mul(scalar, unblinded)
            v = try isProver ? Self.mul(w1, unblinded) : Self.mul(scalar, verifierL)

            let (shareX, shareY) = isProver ? (share, received) : (received, share)
            // Exactly the bytes appended below, so the buffer never moves.
            transcript.reserveCapacity(5 * 8 + 4 * Self.shareByteCount + 32)
            for point in [shareX, shareY] {
                Self.appendPoint(point, to: &transcript)
            }
            Self.appendPoint(z, to: &transcript)
            Self.appendPoint(v, to: &transcript)
            Self.append(w0, to: &transcript)
            digest = Array(SHA256.hash(data: transcript))

            peerShare = received
            processed = true
        }
    }

    /// This side's key confirmation (32 bytes), a MAC over the share received.
    func makeConfirmation() throws -> Data {
        try step {
            guard generated, processed, !computedConfirmation else { throw Failure.callSequence }
            let tag = try confirmation(useFirstKey: !isProver, over: peerShare)
            computedConfirmation = true
            return Data(tag)
        }
    }

    /// The session key (16 bytes), once the other side's confirmation
    /// verifies.
    func verifyConfirmation(_ data: Data) throws -> Data {
        try step {
            guard generated, processed, !verifiedConfirmation else { throw Failure.callSequence }
            var expected = try confirmation(useFirstKey: isProver, over: share)
            defer { Self.wipe(&expected) }
            let received = [UInt8](data)
            guard received.count == expected.count else { throw Failure.mismatch }
            var difference: UInt8 = 0
            for index in expected.indices { difference |= expected[index] ^ received[index] }
            guard difference == 0 else { throw Failure.mismatch }
            verifiedConfirmation = true
            return Data(digest[16 ..< 32])
        }
    }

    /// Zeroes bytes in place (memset_s, which the compiler may not drop).
    static func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            _ = memset_s(base, buffer.count, 0, buffer.count)
        }
    }

    // MARK: - Steps

    /// One public call. The first error ends the exchange: the secrets are
    /// wiped and every later call throws `aborted`, so nothing is retried on
    /// the same object.
    private func step<Result>(_ body: () throws -> Result) throws -> Result {
        guard !aborted else { throw Failure.aborted }
        do {
            return try body()
        } catch {
            aborted = true
            wipeSecrets()
            throw error
        }
    }

    private func wipeSecrets() {
        Self.wipe(&w0)
        Self.wipe(&w1)
        Self.wipe(&scalar)
        Self.wipe(&digest)
    }

    private func setScalar(_ value: [UInt8]) throws {
        guard value.count == 32, p256_group_scalar_check(value) == 0 else { throw Failure.invalidInput }
        scalar = value
    }

    /// x (or y) and X = x·G + w0·M (or Y = y·G + w0·N), once.
    private func generateShare() throws {
        guard share.isEmpty else { return }
        if scalar.isEmpty { scalar = try Self.randomScalar() }
        let base = try Self.mulBase(scalar)
        let blind = try Self.mul(w0, isProver ? Self.pointM : Self.pointN)
        share = try Self.add(base, blind)
    }

    private func confirmation(useFirstKey: Bool, over point: [UInt8]) throws -> [UInt8] {
        let keys = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: digest[0 ..< 16]),
            salt: [UInt8](),
            info: Self.confirmationLabel + context,
            outputByteCount: 32,
        )
        let key = keys.withUnsafeBytes { bytes in
            SymmetricKey(data: useFirstKey ? bytes[0 ..< 16] : bytes[16 ..< 32])
        }
        return Array(HMAC<SHA256>.authenticationCode(for: [0x04] + point, using: key))
    }

    // MARK: - Encoding and group operations

    private static func check(context: [UInt8]) throws {
        guard context.count <= maxContextByteCount else { throw Failure.invalidInput }
    }

    private static func reduce(_ input: [UInt8]) throws -> [UInt8] {
        guard input.count == scalarInputByteCount else { throw Failure.invalidInput }
        var output = [UInt8](repeating: 0, count: 32)
        guard p256_group_scalar_reduce(&output, input, input.count) == 0 else { throw Failure.invalidInput }
        return output
    }

    /// An uncompressed point on the curve, without its 0x04.
    private static func decode(_ encoded: [UInt8]) throws -> [UInt8] {
        guard encoded.count == shareByteCount, encoded[0] == 0x04 else { throw Failure.invalidShare }
        let point = Array(encoded[1...])
        guard p256_group_point_check(point) == 0 else { throw Failure.invalidShare }
        return point
    }

    /// Uniform in [1, n − 1].
    private static func randomScalar() throws -> [UInt8] {
        var candidate = [UInt8](repeating: 0, count: 32)
        for _ in 0 ..< 64 {
            guard SecRandomCopyBytes(kSecRandomDefault, candidate.count, &candidate) == errSecSuccess else {
                throw Failure.random
            }
            if p256_group_scalar_check(candidate) == 0 { return candidate }
        }
        throw Failure.random
    }

    private static func append(_ bytes: [UInt8], to transcript: inout [UInt8]) {
        withUnsafeBytes(of: UInt64(bytes.count).littleEndian) { transcript.append(contentsOf: $0) }
        transcript.append(contentsOf: bytes)
    }

    /// A point as len ‖ 0x04 ‖ x ‖ y, without an encoded copy to wipe.
    private static func appendPoint(_ point: [UInt8], to transcript: inout [UInt8]) {
        withUnsafeBytes(of: UInt64(1 + point.count).littleEndian) { transcript.append(contentsOf: $0) }
        transcript.append(0x04)
        transcript.append(contentsOf: point)
    }

    private static func mulBase(_ scalar: [UInt8]) throws -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 64)
        guard p256_group_mul_base(&result, scalar) == 0 else { throw Failure.invalidInput }
        return result
    }

    private static func mul(_ scalar: [UInt8], _ point: [UInt8]) throws -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 64)
        guard p256_group_mul(&result, scalar, point) == 0 else { throw Failure.invalidShare }
        return result
    }

    private static func add(_ a: [UInt8], _ b: [UInt8]) throws -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 64)
        guard p256_group_add(&result, a, b) == 0 else { throw Failure.invalidShare }
        return result
    }

    private static func sub(_ a: [UInt8], _ b: [UInt8]) throws -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 64)
        guard p256_group_sub(&result, a, b) == 0 else { throw Failure.invalidShare }
        return result
    }

    private static func hex(_ string: String) -> [UInt8] {
        var bytes = [UInt8]()
        var index = string.startIndex
        while index < string.endIndex {
            let next = string.index(index, offsetBy: 2)
            bytes.append(UInt8(string[index ..< next], radix: 16)!)
            index = next
        }
        return bytes
    }
}
