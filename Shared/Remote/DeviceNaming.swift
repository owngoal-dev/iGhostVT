import Darwin
import Foundation

/// Resolves a distinctive device name: user-assigned name (when non-generic),
/// Mac Sharing computer name (Catalyst), MobileGestalt marketing name, or hardware model id.
enum DeviceNaming {
    static func meaningful(_ assigned: String?) -> String {
        if let assigned = assigned?.trimmingCharacters(in: .whitespacesAndNewlines),
           !assigned.isEmpty, !isGeneric(assigned)
        {
            return assigned
        }
        #if os(macOS) || targetEnvironment(macCatalyst)
            if let name = computerName() {
                return name
            }
        #endif
        return marketingName() ?? modelIdentifier() ?? assigned ?? AppEdition.displayName
    }

    /// What the system says in place of a name it will not give.
    static func isGeneric(_ name: String) -> Bool {
        ["iPad", "iPhone", "iPod touch", "iPod", "Mac", "Apple TV", "Apple Vision Pro"].contains(name)
    }

    /// Reads a string key via `libMobileGestalt` `MGCopyAnswer`; nil on macOS or when unavailable.
    static func mobileGestaltString(_ key: String) -> String? {
        guard let handle = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY),
              let symbol = dlsym(handle, "MGCopyAnswer")
        else { return nil }
        typealias CopyAnswer = @convention(c) (CFString) -> Unmanaged<CFTypeRef>?
        let copyAnswer = unsafeBitCast(symbol, to: CopyAnswer.self)
        return copyAnswer(key as CFString)?.takeRetainedValue() as? String
    }

    static func marketingName() -> String? {
        guard let name = mobileGestaltString("marketing-name"), !name.isEmpty, !isGeneric(name) else {
            return nil
        }
        return name
    }

    #if os(macOS) || targetEnvironment(macCatalyst)
        /// Mac Sharing computer name via `SystemConfiguration` (undeclared in the Catalyst SDK).
        static func computerName() -> String? {
            guard let handle = dlopen("/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration", RTLD_LAZY),
                  let symbol = dlsym(handle, "SCDynamicStoreCopyComputerName")
            else { return nil }
            typealias CopyComputerName =
                @convention(c) (CFTypeRef?, UnsafeMutablePointer<UInt32>?) -> Unmanaged<CFString>?
            let copy = unsafeBitCast(symbol, to: CopyComputerName.self)
            guard let name = copy(nil, nil)?.takeRetainedValue() as String?,
                  !name.isEmpty
            else { return nil }
            return name
        }
    #endif

    /// "iPad8,9" — "Mac14,2" on the Mac, where `hw.machine` says only
    /// "arm64": the hardware model, always there.
    static func modelIdentifier() -> String? {
        #if os(macOS) || targetEnvironment(macCatalyst)
            let key = "hw.model"
        #else
            let key = "hw.machine"
        #endif
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &buffer, &size, nil, 0) == 0 else { return nil }
        let identifier = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return identifier.isEmpty ? nil : identifier
    }
}
