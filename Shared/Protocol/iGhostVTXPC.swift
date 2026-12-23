import CiGhostVTXPC
import XPC

/// XPC type constants read through C (`CiGhostVTXPC`) instead of Swift's XPC overlay.
/// Naming the SDK's uppercase XPC type macros directly links `/usr/lib/swift/libswiftXPC.dylib`
/// as required, crashing on iOS 15 before `main`; `make check` rejects direct macro references.
enum iGhostVTXPC {
    static var typeArray: xpc_type_t {
        ighostvt_xpc_type_array()
    }

    static var typeBool: xpc_type_t {
        ighostvt_xpc_type_bool()
    }

    static var typeConnection: xpc_type_t {
        ighostvt_xpc_type_connection()
    }

    static var typeData: xpc_type_t {
        ighostvt_xpc_type_data()
    }

    static var typeDictionary: xpc_type_t {
        ighostvt_xpc_type_dictionary()
    }

    static var typeError: xpc_type_t {
        ighostvt_xpc_type_error()
    }

    static var typeInt64: xpc_type_t {
        ighostvt_xpc_type_int64()
    }

    static var typeString: xpc_type_t {
        ighostvt_xpc_type_string()
    }

    static var typeUInt64: xpc_type_t {
        ighostvt_xpc_type_uint64()
    }

    static var errorConnectionInvalid: xpc_object_t {
        ighostvt_xpc_error_connection_invalid()
    }

    static func description(ofError error: xpc_object_t) -> String {
        xpc_dictionary_get_string(error, ighostvt_xpc_error_key_description())
            .map { String(cString: $0) } ?? "unknown error"
    }
}
