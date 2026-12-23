//
//  HostUpdateStatus.swift
//  iGhostVT
//

/// Status of a Mac's self-update (`iGhostVTOperation.hostUpdate`).
struct HostUpdateStatus: Sendable {
    var state: HostUpdateState
    var installedVersion: String
    var latestVersion: String?
    var progress: Double?
    var message: String?
    /// Hello was refused due to a release-line mismatch; `installedVersion` holds that line.
    var isOtherLine = false
    var keepsSessions = false

    /// Whether the host's answer says it runs `version`. A copy on a new
    /// release line refuses this one's hello and says only its line.
    func isRunning(_ version: String) -> Bool {
        isOtherLine
            ? installedVersion == RemoteAccess.wireSpelling(of: version)
            : installedVersion == version
    }
}
