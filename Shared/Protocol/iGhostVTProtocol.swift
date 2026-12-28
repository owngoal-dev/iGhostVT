import Darwin

/// Wire contract shared by the app, `ighostvt-cli`, and `ighostvtd`.
/// Only the daemon spawns processes and owns PTYs/replay buffers; clients attach or run one-shot queries.
enum iGhostVTProtocol {
    /// Checked both ways; mismatch returns `unsupportedVersion`.
    static let version: UInt64 = 2

    #if !GHOST_REMOTE
        static let serviceName = "wiki.qaq.ighostvt.service"
        static let clientEntitlement = "wiki.qaq.ighostvt.client"

        /// Root-owned executables permitted to open a session, relative to the bootstrap root (roothide/rootless).
        static let clientPaths = [
            "/Applications/iGhostVT.app/iGhostVT",
            "/Applications/iGhostVT.app/ighostvt-cli",
        ]
    #endif

    /// Hard cap on `data` in a single frame; anything larger returns `invalidRequest`.
    static let maximumMessageDataByteCount = 1 << 20

    /// Per-chunk cap for `write` / `injectInput` (half the message cap to leave room for frame keys; FIFO delivery preserves order).
    static let inputChunkByteCount = 512 * 1024

    /// Per-session pending PTY input cap in `ighostvtd-io` before refusing whole with `inputBacklog`.
    static let sessionPendingInputByteCount = 4 << 20

    static let maximumSessionsPerPeer = 32

    static let maximumUploadByteCount: UInt64 = 4 << 30
    static let maximumPendingUploadCount = 16
    static let uploadChunkByteCount = 256 * 1024
    static let maximumCommandArgumentCount = 64
    static let maximumListedShellCount = 4

    /// Global cap across all peers (sessions outlive the connection that opened them).
    static let maximumSessions = 64

    /// Retained output per session for attach replay (front-trimmed in batches, max 2x in memory).
    static let sessionReplayByteCount = 256 * 1024

    /// Caps on `setSessionAttributes`: key count and combined UTF-8 byte count.
    static let maximumSessionAttributeCount = 16
    static let maximumSessionAttributeByteCount = 4096

    static let defaultColumns: UInt16 = 80
    static let defaultRows: UInt16 = 24
    static let maximumColumns: UInt16 = 2000
    static let maximumRows: UInt16 = 2000

    #if !GHOST_REMOTE
        /// Shared log path written by `DaemonFileLog` (rotated once to `.1` at 512 KB) and read by the app.
        static var daemonLogPath: String {
            #if os(macOS) || targetEnvironment(macCatalyst)
                let home = getenv("HOME").map { String(cString: $0) } ?? "/tmp"
                return home + "/Library/Logs/ighostvtd.log"
            #else
                return "/var/mobile/Library/Logs/ighostvtd.log"
            #endif
        }

        static var rotatedDaemonLogPath: String {
            daemonLogPath + ".1"
        }

        /// Fallback notification posted by `ighostvtd-io` if an older Mac app ignores `updateQuitNotification`. Per-user because notify names are system-wide.
        static var updateInstalledNotification: String {
            "wiki.qaq.ighostvt.update-installed.\(getuid())"
        }

        /// Posted by `ighostvtd-io` after staging a Mac update so the app quits before the helper launches the new copy.
        static var updateQuitNotification: String {
            "wiki.qaq.ighostvt.update-quit.\(getuid())"
        }

        /// Posted by `ighostvt-cli app attach` with the session id as notification state.
        static let showSessionNotification = "wiki.qaq.ighostvt.show-session"
    #endif
}

/// Client-initiated requests. Each gets one reply.
enum iGhostVTOperation: UInt64, Sendable {
    /// `watchSessions` subscribes the connection to `sessionOpened` / `sessionReleased` events.
    case hello = 1
    case listSessions = 2
    /// `holder` names the device opening the session.
    case openSession = 3
    /// Exclusive per peer unless `takeover` is set (detaches previous holder with `sessionTaken`). `outputOffset` enables gapless resume.
    case attachSession = 4
    case detachSession = 5
    case write = 6
    case resize = 7
    case closeSession = 8
    case goodbye = 9
    /// Exits the daemon when no session is held; `sessionBusy` otherwise (Mac only).
    case shutdown = 10
    /// Returns screen state and replay buffer without attaching (CLI `capture`).
    case snapshotSession = 11
    /// Writes to a session's PTY without attaching (CLI `send`).
    case injectInput = 12
    /// Lists login shells executable by the daemon against the bootstrap.
    case listShells = 13
    /// Replaces a session's opaque string-to-string `attributes` dictionary (not merged).
    case setSessionAttributes = 14
    /// Resumable file upload: begin (`fileName`, `fileSize`), chunk (`upload`, `offset`, `data`), or query/cancel (`upload`, optional `cancel`).
    case uploadFile = 15
    /// Triggers/polls Mac self-update in `ighostvtd-io` (`MacUpdater`); `unsupported` on iOS or ad-hoc Mac builds.
    case hostUpdate = 16
    /// The helpers take the installed binaries in place, every session kept. Never remote: the app on a Mac, root on a device.
    case reloadHelpers = 17

    // Local management of `ighostvtd-remote` (proxy handles `setRemoteAccess`, forwards the rest; never network-reachable).
    case remoteStatus = 20
    case setRemoteAccess = 21
    case beginPairing = 22
    case endPairing = 23
    case revokeRemoteDevice = 24
    case setHostName = 25
    /// `relay` holds raw `.vtrpsc` bytes (contains a private key — never log it); empty clears the relay.
    case setRelayConfiguration = 26

    // Spoken over the remote TLS link to `ighostvtd-remote`, never to the local daemon.
    case pairStart = 30
    case pairFinish = 31
    /// End-to-end heartbeat answered directly by `ighostvtd-remote` to detect dead relay/NAT paths.
    case ping = 32

    // Local management of `ighostvt-mcp`, handled directly by `MCPSupervisor` in the proxy.
    case mcpStatus = 40
    case setMCPServer = 41
    case setMCPConsentWindow = 42
    case mcpConsentRequests = 43
    case answerMCPConsent = 44
    case beginMCPConsent = 45
    case mcpConsentState = 46
    case forgetMCPClients = 47
    case reportMCPClients = 48
}

/// Opaque attribute keys/values stored on a session via `setSessionAttributes` and read by the app and CLI.
enum iGhostVTSessionAttribute {
    static let lock = "lock"
    static let interactionLock = "interaction"
    static let keyboardLock = "keyboard"
    static let title = "title"
    /// Signed point offset from the device's Text Size setting; absent at zero.
    static let fontOffset = "fontoffset"
    /// Present on a session an MCP client opened.
    static let mcp = "mcp"
}

/// Daemon-initiated pushes on an attached connection (no reply).
enum iGhostVTEvent: UInt64, Sendable {
    case output = 100
    case sessionExit = 101
    /// Carries `processName`, `foregroundIsShell`, `currentDirectory`, and optional `displayDirectory`.
    case processName = 102
    /// Sent to a peer detached by another peer's `takeover`.
    case sessionTaken = 103
    /// Sent to watchers when a session is opened or attached for a device (`holder`).
    case sessionOpened = 104
    /// Sent to watchers when the holding device detaches or disconnects.
    case sessionReleased = 105
}

enum iGhostVTReplyCode: Int64, Sendable {
    case success = 0
    case invalidRequest = 1
    case unsupportedVersion = 2
    case handshakeRequired = 3
    case sessionLimitReached = 4
    case unknownSession = 5
    case sessionBusy = 6
    case spawnFailed = 7
    case operationFailed = 8
    /// `write` / `injectInput` refused whole because pending PTY input reached `sessionPendingInputByteCount`.
    case inputBacklog = 9
}

enum iGhostVTWireKey {
    static let version = "v"
    static let operation = "op"
    static let event = "ev"
    static let code = "code"
    static let sessionID = "sid"
    static let sessions = "sessions"
    static let shells = "shells"
    /// Beside `shells`: the one that starts when none is asked for. Helpers up to 1.7.5-470 do not say.
    static let automaticShell = "automatic-shell"
    static let data = "data"
    /// Groups chunks of one multi-message paste so a backlog refusal drops all trailing chunks with the same id.
    static let paste = "paste"
    static let columns = "cols"
    static let rows = "rows"
    /// Verbatim argv for `openSession`; absent/empty launches a login shell.
    static let command = "cmd"
    static let shell = "shell"
    static let environment = "env"
    /// Live session id whose kernel cwd `openSession` inherits (takes precedence over `startDirectory`).
    static let inheritDirectoryFrom = "cwdsid"
    /// Explicit kernel cwd path for `openSession`; falls back to home if unreachable.
    static let startDirectory = "cwdpath"
    static let title = "title"
    static let isAttached = "attached"
    static let processName = "proc"
    static let foregroundIsShell = "fgshell"
    static let exitCode = "exit"
    /// Kernel-resolved cwd path; pass back in `startDirectory`.
    static let currentDirectory = "cwd"
    /// Display-only cwd (`~` or `@jb` prefixed by the daemon); never pass to `chdir`.
    static let displayDirectory = "cwddisp"
    static let errorMessage = "err"
    static let attributes = "attrs"
    static let holder = "holder"
    static let takeover = "takeover"
    static let watchSessions = "watch"

    /// Total output bytes produced by the session (or held by the attaching client).
    static let outputOffset = "ooff"
    /// Present on an attach reply when `data` is an exact continuation after the client's `outputOffset`.
    static let outputResumed = "ores"
    /// On a hello: the connection is a spare, said hello to before a tab
    /// needs it, so the host does not count it as a device connected until
    /// it is used. On a host's hello reply: it takes spares. 1.7.0 (462)
    /// has neither, and an app sends it none.
    static let spare = "spare"
    static let transferUnderway = "xfer"

    static let fileName = "fname"
    static let fileSize = "fsize"
    static let upload = "upid"
    static let offset = "off"
    static let path = "path"
    static let cancel = "cancel"

    static let enabled = "enabled"
    /// Cumulative frame bytes received by a remote client for flow-control windowing.
    static let received = "rcvd"
    /// On a receipt (`received`), from 1.7: the spacing the device's
    /// receipts keep. A host may widen the link's window past 1.6's for a
    /// device that names it (`RemoteOutputWindow`); a 1.6 host reads only
    /// `received`.
    static let receiptByteCount = "rcvdstep"
    static let compression = "cmpr"
    static let remoteState = "rstate"
    static let hostID = "hostid"
    static let hostName = "hostname"
    static let port = "port"
    static let pairingCode = "paircode"
    /// Unix epoch seconds (`int64`).
    static let pairingExpiresAt = "pairexp"
    static let pairingFailures = "pairfail"
    static let address = "addr"
    static let time = "time"
    static let devices = "devices"
    static let deviceID = "devid"
    static let deviceName = "devname"
    static let lastSeen = "seen"
    static let share = "share"
    static let confirmation = "confirm"
    static let connectedCount = "connected"
    static let appVersion = "appver"
    static let relay = "relay"
    static let relayFingerprint = "relayfp"
    static let relayState = "relaystate"
    static let relayName = "relayname"
    static let relayMessage = "relaymsg"
    static let relayPairing = "relaypair"
    static let updateCheck = "updcheck"
    static let updateInstall = "updinstall"
    static let updateCancel = "updcancel"
    static let updateState = "updstate"
    static let updateVersion = "updver"
    /// Download progress in permille (`uint64`, 0...1000) because `IOCodec` does not carry `double`.
    static let updateProgress = "updpermille"
    /// Full release id (`ReleaseVersion.id`) on remote `hello` replies, distinct from `appVersion`'s release line.
    static let installedVersion = "instver"
    static let selfUpdating = "selfupd"
    static let updateKeepsSessions = "updkeeps"
    static let reloading = "reloading"
    static let mcpState = "mcpstate"
    static let open = "open"
    static let requests = "requests"
    static let requestID = "reqid"
    static let clientName = "client"
    static let redirect = "redirect"
    static let consentCode = "consentcode"
    static let expiresAt = "expires"
    static let allow = "allow"
    static let mcpConsent = "consent"
    static let mcpClients = "mcpclients"
}

enum HostUpdateState: String, Sendable {
    case unsupported
    case idle
    case checking
    case upToDate
    case available
    case downloading
    case verifying
    case installing
    case installed
    case failed

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing: true
        default: false
        }
    }
}

enum MCPServerState: String, Sendable {
    case off
    case starting
    case running
}

enum MCPConsentState: String, Sendable {
    case pending
    case allowed
    case denied
    case expired
}

enum MCPConsent {
    static let port: UInt16 = 18765
    static let windowSeconds: Double = 180
    static let requestSeconds: Double = 300
    static let maximumPendingRequests = 4
    static let maximumFieldLength = 256
}

enum RemoteAccessState: String, Sendable {
    case off
    case starting
    case listening
    case failed
}

enum RelayState: String, Sendable {
    case off
    case connecting
    case registered
    case failed
    /// Another machine registered this host id with the same host key; not retried until config changes.
    case conflict
    /// Relay speaks an incompatible protocol version; not retried.
    case versionMismatch
}

/// Reply code paired with a daemon-authored diagnostic message.
struct iGhostVTFailure: Error, Equatable, Sendable {
    var code: iGhostVTReplyCode
    var message: String

    init(_ code: iGhostVTReplyCode, _ message: String) {
        self.code = code
        self.message = message
    }
}
