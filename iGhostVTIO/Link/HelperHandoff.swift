import CommonCrypto
import Darwin
import Foundation

/// Later builds may add only optional fields: `Tests/PTYHarness/HandoffFixture.swift` must still decode.
struct HelperHandoff: Codable {
    var replyTag: UInt64
    var sessions: [PTYSession.Handoff]

    struct File {
        var descriptor: Int32
        var digest: String

        var argument: String {
            "\(descriptor):\(digest)"
        }

        init(descriptor: Int32, digest: String) {
            self.descriptor = descriptor
            self.digest = digest
        }

        init?(argument: String) {
            let parts = argument.split(separator: ":")
            guard parts.count == 2, let descriptor = Int32(parts[0]), descriptor > STDERR_FILENO else { return nil }
            self.init(descriptor: descriptor, digest: String(parts[1]))
        }
    }

    init(replyTag: UInt64, sessions: [PTYSession.Handoff]) {
        self.replyTag = replyTag
        self.sessions = sessions
    }

    func write() -> File? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(self) else { return nil }
        var template = Array((NSTemporaryDirectory() + "ighostvtd-io.handoff.XXXXXX").utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { return nil }
        unlink(template)
        guard data.withUnsafeBytes({ writeFully(descriptor, $0) }), lseek(descriptor, 0, SEEK_SET) == 0 else {
            close(descriptor)
            return nil
        }
        return File(descriptor: descriptor, digest: Self.digest(of: data))
    }

    static func digest(of data: Data) -> String {
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG($0.count), &hash) }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    init?(reading file: File) {
        let contents = FileHandle(fileDescriptor: file.descriptor, closeOnDealloc: true)
        guard lseek(file.descriptor, 0, SEEK_SET) == 0,
              let data = try? contents.readToEnd(), Self.digest(of: data) == file.digest,
              let handoff = try? PropertyListDecoder().decode(HelperHandoff.self, from: data)
        else {
            return nil
        }
        self = handoff
    }
}
