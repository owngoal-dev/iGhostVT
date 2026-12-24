//
//  NetworkAccess.swift
//  iGhostVT
//

import Foundation

/// Ensures CoreTelephony allows Wi-Fi and cellular data for package-installed builds
/// (China-region devices can hold both denied without ever prompting). Requires
/// `com.apple.CommCenter.fine-grained` (`spi`, `data-allowed-write`).
enum NetworkAccess {
    private static let cellular = "kCTCellularDataUsagePolicy"
    private static let wifi = "kCTWiFiDataUsagePolicy"
    private static let alwaysAllow = "kCTCellularDataUsagePolicyAlwaysAllow"

    private typealias Create = @convention(c) (
        CFAllocator?,
        UnsafeRawPointer?,
        UnsafeRawPointer?
    ) -> Unmanaged<CFTypeRef>?
    private typealias CopyPolicy = @convention(c) (
        CFTypeRef,
        CFString,
        UnsafeMutablePointer<Unmanaged<CFDictionary>?>
    ) -> Int64
    private typealias SetPolicy = @convention(c) (CFTypeRef, CFString, CFDictionary) -> Int64

    static func start() {
        #if os(iOS) && !targetEnvironment(macCatalyst) && !targetEnvironment(simulator)
            guard !AppEdition.isRemoteOnly, let bundleID = Bundle.main.bundleIdentifier else { return }
            DispatchQueue.global(qos: .utility).async {
                guard let outcome = allow(bundleID) else { return }
                if outcome.failed {
                    AppLog.warning(.app, outcome.note)
                } else {
                    AppLog.info(.app, outcome.note)
                }
            }
        #endif
    }

    private static func allow(_ bundleID: String) -> (failed: Bool, note: String)? {
        guard let handle = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_NOW),
              let create = dlsym(handle, "_CTServerConnectionCreate"),
              let copy = dlsym(handle, "_CTServerConnectionCopyCellularUsagePolicy"),
              let set = dlsym(handle, "_CTServerConnectionSetCellularUsagePolicy")
        else { return (true, "data policy: CoreTelephony's calls are unavailable") }
        guard let connection = unsafeBitCast(create, to: Create.self)(kCFAllocatorDefault, nil, nil)?
            .takeRetainedValue()
        else { return (true, "data policy: CoreTelephony did not answer") }

        var copied: Unmanaged<CFDictionary>?
        let read = unsafeBitCast(copy, to: CopyPolicy.self)(connection, bundleID as CFString, &copied)
        let policy = read == 0 ? (copied?.takeRetainedValue() as? [String: Any]) ?? [:] : nil
        if let policy, policy[cellular] as? String == alwaysAllow, policy[wifi] as? String == alwaysAllow {
            return nil
        }
        let before = policy.map { "\($0)" } ?? "unreadable (\(read))"
        let wanted = [cellular: alwaysAllow, wifi: alwaysAllow] as CFDictionary
        let written = unsafeBitCast(set, to: SetPolicy.self)(connection, bundleID as CFString, wanted)
        guard written == 0 else {
            return (true, "data policy: \(before) could not be changed (\(written))")
        }
        return (false, "data policy: Wi-Fi and cellular data allowed; it was \(before)")
    }
}
