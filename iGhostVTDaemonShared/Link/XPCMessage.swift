import XPC

enum XPCMessage {
    static func request(_ operation: iGhostVTOperation) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.operation, operation.rawValue)
        return message
    }

    static func reply(_ code: iGhostVTReplyCode, message: String? = nil) -> xpc_object_t {
        stampReply(xpc_dictionary_create(nil, nil, 0), code: code, message: message)
    }

    @discardableResult
    static func stampReply(_ reply: xpc_object_t, code: iGhostVTReplyCode, message: String? = nil) -> xpc_object_t {
        xpc_dictionary_set_uint64(reply, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, code.rawValue)
        if let message {
            xpc_dictionary_set_string(reply, iGhostVTWireKey.errorMessage, message)
        }
        return reply
    }

    static func sessionEvent(_ kind: iGhostVTEvent, sessionID: UInt64) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.event, kind.rawValue)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
        return message
    }
}
