import XPC

/// Which iGhostVT releases connect for remote access.
///
/// A device runs one release line, 1.7 of 1.7.2 (a patch adds no remote
/// operation), and connects to devices back to its floor: the oldest line
/// whose operations it still speaks. Two devices connect when each one's
/// line has reached the other's floor. The newer one so decides how far back
/// it reaches, and no device has to know a line newer than its own.
///
/// Devices up to 1.7.0-462 state only `appVersion` (Bonjour's
/// `RemoteAccess.TXTKey.appVersion`, the relay's `appVersion`): their line,
/// `x.y.0`. They accept a device that states the same line or
/// `RemoteAccess.unknownVersion`, and refuse every other. Read here, each is
/// a span of one line. Later devices state their line and floor apart, under
/// keys those ignore, and put in `appVersion` what the old ones they reach
/// accept (`statedVersion`).
struct RemoteRelease: Equatable, Sendable {
    /// The release line of a version: `1.7` of `1.7.2` or `1.7.0-462`.
    struct Line: Comparable, Sendable {
        var major: Int
        var minor: Int

        init(major: Int, minor: Int) {
            self.major = major
            self.minor = minor
        }

        /// Nil for anything that is not `major.minor[.patch]`,
        /// `RemoteAccess.unknownVersion` included.
        init?(_ version: String) {
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
            self.init(major: major, minor: minor)
        }

        /// As a device states it: `1.7.0`.
        var version: String {
            "\(major).\(minor).0"
        }

        /// As a message names it: `1.7`.
        var name: String {
            "\(major).\(minor)"
        }

        static func < (lhs: Line, rhs: Line) -> Bool {
            (lhs.major, lhs.minor) < (rhs.major, rhs.minor)
        }
    }

    /// What another device stated: `appVersion`, and after 1.7.0-462 its
    /// line and floor.
    struct Statement: Equatable, Sendable {
        var version: String?
        var line: String?
        var floor: String?

        init(version: String?, line: String? = nil, floor: String? = nil) {
            self.version = version
            self.line = line
            self.floor = floor
        }

        /// From a `hello`, a `pairStart` or a refusal.
        init(_ message: xpc_object_t) {
            self.init(
                version: RemoteXPC.string(iGhostVTWireKey.appVersion, in: message),
                line: RemoteXPC.string(iGhostVTWireKey.releaseLine, in: message),
                floor: RemoteXPC.string(iGhostVTWireKey.releaseFloor, in: message),
            )
        }
    }

    /// Who has to update before two devices connect, and to which line.
    enum Shortfall: Equatable, Sendable {
        /// The other device, to this one's floor or later.
        case theirs(Line)
        /// This device, to the other's line or later.
        case ours(Line)
    }

    /// The oldest line this build connects to: 1.6, whose devices read
    /// `appVersion` alone. Raise it, never past this build's own line, to
    /// drop the devices of older lines.
    static let compatibilityFloor = Line(major: 1, minor: 6)

    /// The newest line with devices that read `appVersion` alone: 1.7.0-462.
    static let lastAppVersionOnlyLine = Line(major: 1, minor: 7)

    /// This build's; nil when it does not know its version
    /// (`RemoteAccess.unknownVersion`, a harness), which connects to every
    /// device.
    static let current = RemoteRelease(version: RemoteAccess.appVersion)

    var floor: Line
    var line: Line

    init(floor: Line, line: Line) {
        self.floor = floor
        self.line = line
    }

    /// A build running `version`, reaching back to `compatibilityFloor`.
    init?(version: String) {
        guard let line = Line(version) else { return nil }
        self.init(floor: min(Self.compatibilityFloor, line), line: line)
    }

    /// What this release puts in `appVersion` for devices up to 1.7.0-462,
    /// which accept their own line or `unknownVersion` alone: its floor when
    /// it reaches back to one line of theirs, `unknownVersion` when to more
    /// (1.6 and 1.7 both). The ones that accepts below the floor, this
    /// release refuses itself (`refusal(of:)`).
    var statedVersion: String {
        floor < min(line, Self.lastAppVersionOnlyLine) ? RemoteAccess.unknownVersion : floor.version
    }

    /// Nil when this release connects to a device that stated `statement`;
    /// else the version a refusal reports, the line that device runs (empty
    /// when it states none: before 1.4), as a host's refusal states its own
    /// (`stateRefusal(in:)`). A device that states `unknownVersion` alone is
    /// not judged.
    func refusal(of statement: Statement) -> String? {
        let theirs: RemoteRelease
        if let line = statement.line.flatMap(Line.init), let floor = statement.floor.flatMap(Line.init), floor <= line {
            theirs = RemoteRelease(floor: floor, line: line)
        } else if statement.version == RemoteAccess.unknownVersion {
            return nil
        } else if let line = statement.version.flatMap(Line.init) {
            theirs = RemoteRelease(floor: line, line: line)
        } else {
            return statement.version ?? ""
        }
        return theirs.line < floor || line < theirs.floor ? theirs.line.version : nil
    }

    /// Who has to update, from the version a refusal reported: this device,
    /// to that line, when it is newer than its own; else the other device,
    /// to this one's floor.
    func shortfall(reported version: String) -> Shortfall {
        if let needed = Line(version), line < needed {
            return .ours(needed)
        }
        return .theirs(floor)
    }

    /// `shortfall(reported:)` of this build. One that does not know its
    /// version refuses nothing, so the version it is told of is the other's.
    static func shortfall(reported version: String) -> Shortfall {
        current?.shortfall(reported: version) ?? .theirs(compatibilityFloor)
    }

    /// States this release in a `hello` or `pairStart`: `statedVersion`,
    /// and the line and floor apart.
    func state(in message: xpc_object_t) {
        state(in: message, appVersion: statedVersion)
    }

    /// States this release in a refusal: `appVersion` is its line, which a
    /// device up to 1.7.0-462 names to its user, and whose app, having
    /// updated a Mac to this release, waits to read in this refusal
    /// (`HostUpdateBatch.isRunning`).
    func stateRefusal(in message: xpc_object_t) {
        state(in: message, appVersion: line.version)
    }

    private func state(in message: xpc_object_t, appVersion: String) {
        xpc_dictionary_set_string(message, iGhostVTWireKey.appVersion, appVersion)
        xpc_dictionary_set_string(message, iGhostVTWireKey.releaseLine, line.version)
        xpc_dictionary_set_string(message, iGhostVTWireKey.releaseFloor, floor.version)
    }

    /// States `release` in a `hello` or `pairStart`; a build that does not
    /// know its version, `unknownVersion` alone.
    static func state(_ release: RemoteRelease? = current, in message: xpc_object_t) {
        guard let release else {
            xpc_dictionary_set_string(message, iGhostVTWireKey.appVersion, RemoteAccess.unknownVersion)
            return
        }
        release.state(in: message)
    }
}
