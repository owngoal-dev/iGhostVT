import Darwin
import Foundation

extension DeviceNaming {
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
}
