import Darwin
import Dispatch
import XPC

/// Supervises `ighostvt-mcp` while enabled and mediates OAuth client consent (app-only while Settings is open).
final class MCPSupervisor {
    static let executableName = "ighostvt-mcp"

    enum Sender {
        case app
        case otherClient
        case server
    }

    private struct Request {
        var clientName: String
        var redirect: String
        var code: String
        var expiresAt: Double
        var state: MCPConsentState
        var settledAt: Double = 0
    }

    private let queue: DispatchQueue
    let executablePath: String

    private var childPID: pid_t = 0
    private var exitSource: DispatchSourceProcess?
    private var lastSpawn: Double = 0
    private var quickExits = 0
    private var respawnScheduled = false
    private var forgetOnNextStart = false
    private var authorizedClients: UInt64 = 0

    private var windowOpenUntil: Double = 0
    private var requests: [UInt64: Request] = [:]
    private var nextRequestID = UInt64(arc4random()) + 1

    init(queue: DispatchQueue, executablePath: String) {
        self.queue = queue
        self.executablePath = executablePath
    }

    // MARK: - The switch

    private static let flag = FlagFile(
        macName: "ighostvtd.mcp-server",
        devicePath: "/var/lib/ighostvt/mcp-server",
        logPrefix: "mcp",
    )

    static var flagPath: String {
        flag.path
    }

    var isEnabled: Bool {
        Self.flag.isEnabled
    }

    var serverProcessID: pid_t {
        childPID
    }

    func startIfEnabled() {
        guard isEnabled else { return }
        DaemonFileLog.log("mcp server is on, starting it")
        spawnOrRetry()
    }

    // MARK: - Requests

    func handle(_ message: xpc_object_t, from sender: Sender) -> xpc_object_t {
        let operation = iGhostVTOperation(rawValue: xpc_dictionary_get_uint64(message, iGhostVTWireKey.operation))
        guard let operation, Self.may(sender, send: operation) else {
            return XPCMessage.reply(.invalidRequest, message: "Not allowed from this client.")
        }
        let reply = xpc_dictionary_create(nil, nil, 0)
        let now = Self.now()
        prune(now: now)
        switch operation {
        case .mcpStatus:
            fillStatus(reply)
        case .setMCPServer:
            setEnabled(xpc_dictionary_get_bool(message, iGhostVTWireKey.enabled))
            fillStatus(reply)
        case .setMCPConsentWindow:
            if xpc_dictionary_get_bool(message, iGhostVTWireKey.open) {
                windowOpenUntil = now + MCPConsent.windowSeconds
            } else {
                windowOpenUntil = 0
                settleWaiting(as: .denied, now: now)
            }
        case .mcpConsentRequests:
            fillRequests(reply, now: now)
        case .answerMCPConsent:
            let id = xpc_dictionary_get_uint64(message, iGhostVTWireKey.requestID)
            guard now < windowOpenUntil, var request = requests[id], request.state == .pending else {
                return XPCMessage.reply(.invalidRequest, message: "That request is no longer waiting.")
            }
            request.state = xpc_dictionary_get_bool(message, iGhostVTWireKey.allow) ? .allowed : .denied
            request.settledAt = now
            requests[id] = request
            DaemonFileLog.log("mcp: consent \(id) for \(request.clientName) \(request.state.rawValue)")
        case .beginMCPConsent:
            guard now < windowOpenUntil else {
                return XPCMessage.reply(.operationFailed, message: "Open iGhostVT Settings to approve a new client.")
            }
            guard requests.values.filter({ $0.state == .pending }).count < MCPConsent.maximumPendingRequests else {
                return XPCMessage.reply(.operationFailed, message: "Too many requests are waiting.")
            }
            let id = nextRequestID
            nextRequestID &+= 1
            let code = Self.consentCode()
            requests[id] = Request(
                clientName: Self.field(iGhostVTWireKey.clientName, in: message),
                redirect: Self.field(iGhostVTWireKey.redirect, in: message),
                code: code,
                expiresAt: now + MCPConsent.requestSeconds,
                state: .pending,
            )
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.requestID, id)
            xpc_dictionary_set_string(reply, iGhostVTWireKey.consentCode, code)
        case .mcpConsentState:
            let id = xpc_dictionary_get_uint64(message, iGhostVTWireKey.requestID)
            let state = requests[id]?.state ?? .expired
            xpc_dictionary_set_string(reply, iGhostVTWireKey.mcpConsent, state.rawValue)
        case .forgetMCPClients:
            forgetClients()
            authorizedClients = 0
            fillStatus(reply)
        case .reportMCPClients:
            authorizedClients = xpc_dictionary_get_uint64(message, iGhostVTWireKey.mcpClients)
        default:
            return XPCMessage.reply(.invalidRequest, message: "Not an MCP operation.")
        }
        return XPCMessage.stampReply(reply, code: .success)
    }

    static func isMCPOperation(_ code: UInt64) -> Bool {
        (iGhostVTOperation.mcpStatus.rawValue ... iGhostVTOperation.reportMCPClients.rawValue).contains(code)
    }

    private static func may(_ sender: Sender, send operation: iGhostVTOperation) -> Bool {
        switch operation {
        case .mcpStatus:
            true
        case .setMCPServer, .setMCPConsentWindow, .mcpConsentRequests, .answerMCPConsent, .forgetMCPClients:
            sender == .app
        case .beginMCPConsent, .mcpConsentState, .reportMCPClients:
            sender == .server
        default:
            false
        }
    }

    private func fillStatus(_ reply: xpc_object_t) {
        let enabled = isEnabled
        let state: MCPServerState = !enabled ? .off : (childPID > 0 ? .running : .starting)
        xpc_dictionary_set_bool(reply, iGhostVTWireKey.enabled, enabled)
        xpc_dictionary_set_string(reply, iGhostVTWireKey.mcpState, state.rawValue)
        xpc_dictionary_set_uint64(reply, iGhostVTWireKey.port, UInt64(MCPConsent.port))
        xpc_dictionary_set_uint64(reply, iGhostVTWireKey.mcpClients, authorizedClients)
    }

    private func fillRequests(_ reply: xpc_object_t, now: Double) {
        let list = xpc_array_create(nil, 0)
        let wall = Double(time(nil))
        for (id, request) in requests.sorted(by: { $0.key < $1.key }) where request.state == .pending {
            let entry = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_uint64(entry, iGhostVTWireKey.requestID, id)
            xpc_dictionary_set_string(entry, iGhostVTWireKey.clientName, request.clientName)
            xpc_dictionary_set_string(entry, iGhostVTWireKey.redirect, request.redirect)
            xpc_dictionary_set_string(entry, iGhostVTWireKey.consentCode, request.code)
            xpc_dictionary_set_int64(entry, iGhostVTWireKey.expiresAt, Int64(wall + request.expiresAt - now))
            xpc_array_append_value(list, entry)
        }
        xpc_dictionary_set_value(reply, iGhostVTWireKey.requests, list)
    }

    private func prune(now: Double) {
        if windowOpenUntil > 0, now >= windowOpenUntil {
            windowOpenUntil = 0
            settleWaiting(as: .expired, now: now)
        }
        for (id, request) in requests {
            if request.state == .pending, now >= request.expiresAt {
                requests[id]?.state = .expired
                requests[id]?.settledAt = now
            } else if request.state != .pending, now - request.settledAt > 60 {
                requests.removeValue(forKey: id)
            }
        }
    }

    private func settleWaiting(as state: MCPConsentState, now: Double) {
        for (id, request) in requests where request.state == .pending {
            requests[id]?.state = state
            requests[id]?.settledAt = now
        }
    }

    private static func field(_ key: String, in message: xpc_object_t) -> String {
        guard let pointer = xpc_dictionary_get_string(message, key) else { return "" }
        let text = String(cString: pointer)
        guard text.utf8.count > MCPConsent.maximumFieldLength else { return text }
        var cut = ""
        for character in text {
            guard cut.utf8.count + String(character).utf8.count <= MCPConsent.maximumFieldLength else { break }
            cut.append(character)
        }
        return cut
    }

    private static func consentCode() -> String {
        var digits = String(arc4random_uniform(1_000_000))
        while digits.utf8.count < 6 {
            digits = "0" + digits
        }
        return digits
    }

    private static func now() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    // MARK: - The child

    private func setEnabled(_ enabled: Bool) {
        Self.flag.setEnabled(enabled)
        if enabled {
            DaemonFileLog.log("mcp server turned on")
            quickExits = 0
            if childPID == 0 {
                spawnOrRetry()
            }
        } else {
            DaemonFileLog.log("mcp server turned off")
            windowOpenUntil = 0
            settleWaiting(as: .denied, now: Self.now())
            stop()
        }
    }

    private func forgetClients() {
        DaemonFileLog.log("mcp: forgetting every authorized client")
        if childPID > 0 {
            forgetOnNextStart = true
            stop()
        } else if isEnabled {
            forgetOnNextStart = true
            spawnOrRetry()
        } else {
            _ = launch([executablePath, "revoke-all"])
        }
    }

    private func stop() {
        guard childPID > 0 else { return }
        kill(childPID, SIGTERM)
    }

    private func spawnOrRetry() {
        guard childPID == 0 else { return }
        var arguments = [executablePath, "serve"]
        if forgetOnNextStart {
            arguments.append("--forget")
        }
        guard let pid = launch(arguments) else {
            scheduleRespawn()
            return
        }
        forgetOnNextStart = false
        childPID = pid
        lastSpawn = Self.now()
        let exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exitSource.setEventHandler { [weak self] in
            self?.reap()
        }
        self.exitSource = exitSource
        exitSource.activate()
        DaemonFileLog.log("mcp server spawned as pid \(pid)")
    }

    private func launch(_ arguments: [String]) -> pid_t? {
        guard let pid = ChildLauncher.spawn(executablePath: executablePath, arguments: arguments, logPrefix: "mcp") else {
            return nil
        }
        if arguments.count > 1, arguments[1] != "serve" {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            source.setEventHandler { [source] in
                var status: Int32 = 0
                _ = waitNoHang(pid, status: &status)
                source.cancel()
            }
            source.activate()
        }
        return pid
    }

    /// Polled: XNU posts `NOTE_EXIT` before the child is waitable.
    private func reap(attempt: Int = 0) {
        guard childPID > 0 else { return }
        var status: Int32 = 0
        if waitNoHang(childPID, status: &status) == 0 {
            let delay: DispatchTimeInterval = attempt < 100 ? .milliseconds(20) : .seconds(1)
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.reap(attempt: attempt + 1)
            }
            return
        }
        exitSource?.cancel()
        exitSource = nil
        childPID = 0
        quickExits = Self.now() - lastSpawn < 10 ? quickExits + 1 : 0
        DaemonFileLog.log("mcp server exited (status \(status))")
        if isEnabled {
            scheduleRespawn()
        }
    }

    /// Exponential backoff (2s up to 60s) on quick exits.
    private func scheduleRespawn() {
        guard !respawnScheduled else { return }
        respawnScheduled = true
        let seconds = min(60, 2 << min(quickExits, 5))
        queue.asyncAfter(deadline: .now() + .seconds(forgetOnNextStart ? 0 : seconds)) { [weak self] in
            guard let self else { return }
            respawnScheduled = false
            guard isEnabled, childPID == 0 else { return }
            spawnOrRetry()
        }
    }
}
