import Foundation
@preconcurrency import XPC

struct XPCBox: @unchecked Sendable {
    let object: xpc_object_t
    init(_ object: xpc_object_t) {
        self.object = object
    }
}

enum XPCWire {
    static func message(_ operation: iGhostVTOperation, sessionID: UInt64? = nil) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.operation, operation.rawValue)
        if let sessionID {
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
        }
        return message
    }

    static func validReplyCode(of reply: xpc_object_t) -> iGhostVTReplyCode? {
        guard xpc_get_type(reply) == iGhostVTXPC.typeDictionary,
              xpc_dictionary_get_uint64(reply, iGhostVTWireKey.version) == iGhostVTProtocol.version
        else { return nil }
        return iGhostVTReplyCode(rawValue: xpc_dictionary_get_int64(reply, iGhostVTWireKey.code))
    }

    static func replyCode(of reply: xpc_object_t) -> iGhostVTReplyCode {
        validReplyCode(of: reply) ?? .operationFailed
    }

    static func string(_ key: String, in dictionary: xpc_object_t) -> String? {
        withExtendedLifetime(dictionary) {
            guard xpc_get_type(dictionary) == iGhostVTXPC.typeDictionary,
                  let value = xpc_dictionary_get_string(dictionary, key)
            else { return nil }
            return String(cString: value)
        }
    }

    static func data(_ key: String, in dictionary: xpc_object_t) -> Data? {
        withExtendedLifetime(dictionary) {
            guard xpc_get_type(dictionary) == iGhostVTXPC.typeDictionary else { return nil }
            var count = 0
            guard let bytes = xpc_dictionary_get_data(dictionary, key, &count),
                  count <= iGhostVTProtocol.maximumMessageDataByteCount
            else { return nil }
            return Data(bytes: bytes, count: count)
        }
    }

    static func setData<B: ContiguousBytes>(_ value: B, _ key: String, in dictionary: xpc_object_t) {
        value.withUnsafeBytes { buffer in
            // Non-null sentinel required by XPC when storing a 0-byte value.
            xpc_dictionary_set_data(
                dictionary,
                key,
                buffer.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!,
                buffer.count,
            )
        }
    }
}
