//
//  TerminalSessionAttributes.swift
//  iGhostVT
//
//  Compiled into both the app and the widget extension; the Live Activity's
//  payload contract between the two.
//

#if os(iOS) && !targetEnvironment(macCatalyst)
    import ActivityKit
#endif

/// Live Activity payload shared by the app and widget extension.
/// `ActivityAttributes` conformance is left out on the Mac, where ActivityKit imports but `ActivityAttributes` is unavailable.
@available(iOS 16.2, *)
struct TerminalSessionAttributes {
    /// Presentation-ready tab snapshot (resolved before encoding to keep the ActivityKit payload small).
    struct Session: Codable, Hashable, Identifiable {
        enum Status: Int, Codable, Hashable {
            case starting
            case live
            case failed
        }

        var id: String
        /// OSC 0/2 title, empty when unset.
        var title: String
        /// OSC 7 directory already collapsed against home.
        var directory: String
        /// Basename of the user-configured shell, or empty when daemon-chosen.
        var shell: String
        /// Foreground process name from event 102; optional for backward payload decoding.
        var process: String?
        var number: UInt64?
        var status: Status
        var isActive: Bool
    }

    /// Host remote-access status (keeps the Live Activity up even with zero sessions).
    struct RemoteAccess: Codable, Hashable {
        var hostName: String
        var connectedCount: Int
        var isPairing: Bool
    }

    struct ContentState: Codable, Hashable {
        var sessions: [Session]
        var overflowCount: Int
        var detachedCount: Int
        /// Optional for backward payload decoding.
        var remoteAccess: RemoteAccess? = nil

        var totalCount: Int {
            sessions.count + overflowCount + detachedCount
        }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
    @available(iOS 16.2, *)
    extension TerminalSessionAttributes: ActivityAttributes {}
#endif
