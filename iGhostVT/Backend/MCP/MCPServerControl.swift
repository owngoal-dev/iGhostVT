import Foundation
@preconcurrency import XPC

/// The MCP server as `mcpStatus` reports it.
struct MCPServerStatus: Equatable, Sendable {
    var isEnabled = false
    var state: MCPServerState = .off
    /// Clients holding a token, as the server last said.
    var authorizedClients = 0
    /// The daemon could not be asked at all.
    var isUnavailable = false
}

/// A client waiting for the person's answer (`mcpConsentRequests`).
struct MCPConsentRequest: Identifiable, Equatable, Sendable {
    var id: UInt64
    var clientName: String
    var redirect: String
    var code: String
    var expiresAt: Date

    /// The code as the consent page shows it, in two groups of three.
    var spacedCode: String {
        guard code.count == 6 else { return code }
        return String(code.prefix(3)) + " " + String(code.suffix(3))
    }
}

/// Local-daemon MCP management operations (`MCPSupervisor`).
enum MCPServerControl {
    static func status() async -> MCPServerStatus {
        parseStatus(await request(.mcpStatus))
    }

    static func setEnabled(_ enabled: Bool) async -> MCPServerStatus {
        parseStatus(await request(.setMCPServer) { xpc_dictionary_set_bool($0, iGhostVTWireKey.enabled, enabled) })
    }

    static func forgetClients() async -> MCPServerStatus {
        parseStatus(await request(.forgetMCPClients))
    }

    /// Closing the consent window rejects any pending requests.
    @discardableResult
    static func setConsentWindow(open: Bool) async -> Bool {
        let reply = await request(.setMCPConsentWindow) { xpc_dictionary_set_bool($0, iGhostVTWireKey.open, open) }
        return reply.map(isSuccess) ?? false
    }

    static func waitingRequests() async -> [MCPConsentRequest] {
        guard let reply = await request(.mcpConsentRequests), isSuccess(reply),
              let array = xpc_dictionary_get_value(reply, iGhostVTWireKey.requests),
              xpc_get_type(array) == iGhostVTXPC.typeArray
        else { return [] }
        return (0 ..< xpc_array_get_count(array)).compactMap { index in
            let entry = xpc_array_get_value(array, index)
            guard xpc_get_type(entry) == iGhostVTXPC.typeDictionary,
                  let code = XPCWire.string(iGhostVTWireKey.consentCode, in: entry)
            else { return nil }
            return MCPConsentRequest(
                id: xpc_dictionary_get_uint64(entry, iGhostVTWireKey.requestID),
                clientName: XPCWire.string(iGhostVTWireKey.clientName, in: entry) ?? "",
                redirect: XPCWire.string(iGhostVTWireKey.redirect, in: entry) ?? "",
                code: code,
                expiresAt: Date(timeIntervalSince1970: TimeInterval(xpc_dictionary_get_int64(entry, iGhostVTWireKey.expiresAt))),
            )
        }
    }

    @discardableResult
    static func answer(_ requestID: UInt64, allow: Bool) async -> Bool {
        let reply = await request(.answerMCPConsent) { message in
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.requestID, requestID)
            xpc_dictionary_set_bool(message, iGhostVTWireKey.allow, allow)
        }
        return reply.map(isSuccess) ?? false
    }

    // MARK: - The wire

    private static func request(
        _ operation: iGhostVTOperation,
        _ fill: (xpc_object_t) -> Void = { _ in },
    ) async -> xpc_object_t? {
        let box = await DaemonEndpoint.local.request(
            operation,
            queueLabel: "wiki.qaq.ighostvt.client.mcp",
            configure: fill,
            decode: { xpc_get_type($0) == iGhostVTXPC.typeDictionary ? XPCBox($0) : nil },
        )
        return box?.object
    }

    private static func parseStatus(_ reply: xpc_object_t?) -> MCPServerStatus {
        guard let reply, isSuccess(reply) else { return MCPServerStatus(isUnavailable: true) }
        return MCPServerStatus(
            isEnabled: xpc_dictionary_get_bool(reply, iGhostVTWireKey.enabled),
            state: XPCWire.string(iGhostVTWireKey.mcpState, in: reply).flatMap(MCPServerState.init(rawValue:)) ?? .off,
            authorizedClients: Int(clamping: xpc_dictionary_get_uint64(reply, iGhostVTWireKey.mcpClients)),
        )
    }

    private static func isSuccess(_ reply: xpc_object_t) -> Bool {
        XPCWire.replyCode(of: reply) == .success
    }
}
