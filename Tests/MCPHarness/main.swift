import CryptoKit
import Foundation
import Network

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

final class MockBackend: ShellBackend {
    var sessions: [UInt64: (info: MCPSessionInfo, buffer: String)] = [
        1: (
            MCPSessionInfo(
                id: 1,
                title: "user-tab",
                columns: 80,
                rows: 24,
                isAttached: true,
                processName: "zsh",
                currentDirectory: "/Users/test",
                isMCPOwned: false,
            ),
            "private user screen",
        ),
    ]
    var nextID: UInt64 = 10

    func listSessions(allowAll: Bool) throws -> [MCPSessionInfo] {
        let all = sessions.values.map(\.info).sorted { $0.id < $1.id }
        return allowAll ? all : all.filter(\.isMCPOwned)
    }

    func openSession(
        cwd: String?,
        shell: String?,
        command: [String]?,
        env: [String: String]?,
        columns: UInt16?,
        rows: UInt16?,
        showInApp: Bool,
    ) throws -> UInt64 {
        let id = nextID
        nextID += 1
        sessions[id] = (
            MCPSessionInfo(
                id: id,
                title: shell ?? "zsh",
                columns: columns ?? 80,
                rows: rows ?? 24,
                isAttached: showInApp,
                processName: command?.first ?? "zsh",
                currentDirectory: cwd ?? "/tmp",
                isMCPOwned: true,
            ),
            "ready> ",
        )
        return id
    }

    func sendInput(sessionID: UInt64, text: String?, keys: [String]?, allowAll: Bool) throws {
        guard var entry = sessions[sessionID], allowAll || entry.info.isMCPOwned else {
            throw MCPBackendError.sessionNotAccessible(sessionID)
        }
        if let text { entry.buffer += text }
        if let keys { entry.buffer += "[\(keys.joined(separator: ","))]" }
        sessions[sessionID] = entry
    }

    func readSession(sessionID: UInt64, full: Bool, allowAll: Bool) throws -> String {
        guard let entry = sessions[sessionID], allowAll || entry.info.isMCPOwned else {
            throw MCPBackendError.sessionNotAccessible(sessionID)
        }
        return full ? "FULL:\(entry.buffer)" : entry.buffer
    }

    func closeSession(sessionID: UInt64, allowAll: Bool) throws {
        guard let entry = sessions[sessionID], allowAll || entry.info.isMCPOwned else {
            throw MCPBackendError.sessionNotAccessible(sessionID)
        }
        sessions.removeValue(forKey: sessionID)
    }

    func execCommand(
        command: String,
        cwd: String?,
        shell: String?,
        env: [String: String]?,
        timeoutMs: Int,
        maxOutputBytes: Int,
    ) throws -> MCPExecResult {
        MCPExecResult(output: "ran:\(command)", exitCode: 0, timedOut: false)
    }
}

private func base64URLSHA256(_ input: String) -> String {
    let digest = SHA256.hash(data: Data(input.utf8))
    return Data(digest)
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func jsonBody(_ response: HTTPResponse) -> [String: Any] {
    guard let obj = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else {
        fputs("FAIL: expected JSON body, got: \(String(decoding: response.body, as: UTF8.self))\n", stderr)
        exit(1)
    }
    return obj
}

private func makeRequest(
    _ method: String,
    _ path: String,
    query: [String: String] = [:],
    headers: [String: String] = [:],
    body: Data = Data(),
) -> HTTPRequest {
    var lower: [String: String] = [:]
    for (k, v) in headers { lower[k.lowercased()] = v }
    return HTTPRequest(method: method, path: path, query: query, headers: lower, body: body)
}

private func makeJSONRequest(
    _ method: String,
    _ path: String,
    headers: [String: String] = [:],
    json: Any,
) -> HTTPRequest {
    let data = try! JSONSerialization.data(withJSONObject: json)
    var h = headers
    h["Content-Type"] = "application/json"
    return makeRequest(method, path, headers: h, body: data)
}

private func makeFormRequest(
    _ method: String,
    _ path: String,
    form: [String: String],
) -> HTTPRequest {
    let encoded = form.map { k, v in
        let ek = k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k
        let ev = v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v
        return "\(ek)=\(ev)"
    }.joined(separator: "&")
    return makeRequest(
        method,
        path,
        headers: ["Content-Type": "application/x-www-form-urlencoded"],
        body: Data(encoded.utf8)
    )
}

private func extractHiddenNonce(from html: String) -> String? {
    let marker = "name=\"nonce\" value=\""
    guard let start = html.range(of: marker)?.upperBound else { return nil }
    guard let end = html[start...].firstIndex(of: "\"") else { return nil }
    return String(html[start ..< end])
}

// MARK: - Run Tests

let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ighostvt-mcp-test-\(getpid())")
try! FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

let stateFile = tempDir.appendingPathComponent("oauth.json")
let issuer = "http://127.0.0.1:18765"
/// The proxy's side of consent, which only the app answers.
final class FakeAuthority: ConsentAuthority {
    var isWindowOpen = false
    var states: [UInt64: MCPConsentState] = [:]
    var lastID: UInt64 = 0

    func beginConsent(clientName _: String, redirect _: String) throws -> (id: UInt64, code: String) {
        guard isWindowOpen else { throw MCPBackendError.refused("Open iGhostVT Settings to approve a new client.") }
        lastID += 1
        states[lastID] = .pending
        return (lastID, String(123_456 + Int(lastID)))
    }

    func consentState(of id: UInt64) throws -> MCPConsentState {
        states[id] ?? .expired
    }

    private let reportLock = NSLock()
    private var reported: [Int] = []

    func authorizedClientsChanged(to count: Int) {
        reportLock.withLock { reported.append(count) }
    }

    /// The counts told so far, once they are `expected` or two seconds on:
    /// the store tells them from a queue of its own.
    func reports(settlingOn expected: [Int]) -> [Int] {
        let deadline = Date().addingTimeInterval(2)
        while true {
            let now = reportLock.withLock { reported }
            if now == expected || Date() > deadline {
                return now
            }
            usleep(10000)
        }
    }
}

let authority = FakeAuthority()
let oauth = OAuthStore(stateURL: stateFile, authority: authority)
let backend = MockBackend()
let mcp = MCPHandler(backend: backend, allowAllSessions: false)
let router = MCPRouter(oauth: oauth, mcp: mcp, port: 18765)
expect(authority.reports(settlingOn: [0]) == [0], "a fresh store must report no authorized clients")

// 1. Discovery metadata
let prm = router.handle(makeRequest("GET", "/.well-known/oauth-protected-resource"))
expect(prm.status == 200, "protected resource metadata should return 200")
expect((jsonBody(prm)["resource"] as? String) == "\(issuer)/mcp", "resource mismatch")

let asm = router.handle(makeRequest("GET", "/.well-known/oauth-authorization-server"))
expect(asm.status == 200, "auth server metadata should return 200")
expect((jsonBody(asm)["registration_endpoint"] as? String) == "\(issuer)/register", "registration_endpoint mismatch")

// 1b. The issuer is the server as the request reached it, and only by a
// name of its own: another device on the network names it by `.local` or
// by address; a DNS name pointed at it (rebinding) is turned away.
for host in ["mac.local:18765", "192.168.1.5:18765", "[fe80::1]:18765", "localhost:18765", "Mac.Local."] {
    let reply = router.handle(makeRequest("GET", "/.well-known/oauth-authorization-server", headers: ["Host": host]))
    expect(reply.status == 200, "Host \(host) must be served")
    expect((jsonBody(reply)["issuer"] as? String) == "http://\(host)", "issuer must follow Host \(host)")
    let resource = router.handle(makeRequest("GET", "/.well-known/oauth-protected-resource", headers: ["Host": host]))
    expect((jsonBody(resource)["resource"] as? String) == "http://\(host)/mcp", "resource must follow Host \(host)")
}
for host in ["evil.example", "evil.example:18765", "local", ".local", "mac.local:port", "[fe80::1", "a:b:c"] {
    let reply = router.handle(makeRequest("GET", "/health", headers: ["Host": host]))
    expect(reply.status == 421, "Host \(host) must be refused")
}
let lanUnauth = router.handle(makeJSONRequest(
    "POST",
    "/mcp",
    headers: ["Host": "mac.local:18765"],
    json: ["jsonrpc": "2.0", "id": 1, "method": "ping"],
))
expect(lanUnauth.status == 401, "unauthenticated /mcp over the LAN must return 401")
let lanAuth = lanUnauth.headers.first { $0.0.lowercased() == "www-authenticate" }?.1 ?? ""
expect(
    lanAuth.contains("resource_metadata=\"http://mac.local:18765/.well-known/oauth-protected-resource\""),
    "401 must name the metadata by the request's Host",
)

// 2. Origin CSRF guard
let badOrigin = router.handle(makeRequest("GET", "/health", headers: ["Origin": "https://evil.example"]))
expect(badOrigin.status == 403, "cross-origin request must be 403")
for origin in ["http://mac.local:18765", "http://192.168.1.5:18765", "http://[::1]:18765", "http://127.0.0.1:5173"] {
    let reply = router.handle(makeRequest("GET", "/health", headers: ["Origin": origin, "Host": "mac.local:18765"]))
    expect(reply.status == 200, "the server's own origin \(origin) must be allowed")
}
for origin in ["null", "file:///", "http://evil.local.example", "chrome-extension://abc"] {
    let reply = router.handle(makeRequest("GET", "/health", headers: ["Origin": origin]))
    expect(reply.status == 403, "origin \(origin) must be refused")
}

// 2b. Only this device and the local network are served.
for address in [
    "127.0.0.1", "192.168.1.9", "10.0.0.2", "172.20.1.1", "169.254.3.4",
    "::1", "fe80::1", "fd00::5", "::ffff:192.168.1.9"
] {
    expect(
        RemoteNetwork.isLocal(.hostPort(host: NWEndpoint.Host(address), port: 1)),
        "\(address) is on the local network"
    )
}
for address in ["8.8.8.8", "100.100.1.1", "2001:4860:4860::8888", "::ffff:8.8.8.8"] {
    expect(
        !RemoteNetwork.isLocal(.hostPort(host: NWEndpoint.Host(address), port: 1)),
        "\(address) is not on the local network"
    )
}

// 3. Unauthenticated /mcp returns 401 with resource_metadata
let unauth = router.handle(makeJSONRequest("POST", "/mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "ping"]))
expect(unauth.status == 401, "unauthenticated /mcp must return 401")
let wwwAuth = unauth.headers.first { $0.0.lowercased() == "www-authenticate" }?.1 ?? ""
expect(wwwAuth.contains("resource_metadata="), "401 must include WWW-Authenticate resource_metadata")

// 4. Dynamic Client Registration validation
let badReg = router.handle(makeJSONRequest("POST", "/register", json: [
    "client_name": "Evil",
    "redirect_uris": ["http://evil.example/cb"],
]))
expect(badReg.status == 400, "non-loopback http redirect_uri must be rejected")

let redirectURI = "http://127.0.0.1:54321/callback"
let reg = router.handle(makeJSONRequest("POST", "/register", json: [
    "client_name": "Claude Code",
    "redirect_uris": [redirectURI],
]))
expect(reg.status == 201, "valid DCR must return 201")
let clientID = jsonBody(reg)["client_id"] as! String

// 5. OAuth 2.1 Authorization Code + PKCE S256
let verifier = "test-pkce-verifier-0123456789abcdef"
let challenge = base64URLSHA256(verifier)

func authorizeQuery(state: String? = nil) -> [String: String] {
    var query = [
        "response_type": "code",
        "client_id": clientID,
        "redirect_uri": redirectURI,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
    ]
    query["state"] = state
    return query
}

func status(_ nonce: String) -> [String: Any] {
    jsonBody(router.handle(makeRequest("GET", "/authorize/status", query: ["nonce": nonce])))
}

/// Starts a request, has the app answer it, and returns where the consent
/// page is sent.
func authorize(answer: MCPConsentState, state: String? = nil) -> String {
    let page = router.handle(makeRequest("GET", "/authorize", query: authorizeQuery(state: state)))
    expect(page.status == 200, "GET /authorize with the window open must serve the waiting page")
    let nonce = extractHiddenNonce(from: String(decoding: page.body, as: UTF8.self))!
    expect((status(nonce)["state"] as? String) == "pending", "an unanswered request must read pending")
    authority.states[authority.lastID] = answer
    let answered = status(nonce)
    expect((answered["state"] as? String) == answer.rawValue, "status must report the app's answer")
    expect((status(nonce)["state"] as? String) == "expired", "an answer must be read once")
    return answered["location"] as! String
}

// No settings page open in the app: nobody can be asked, nothing is pending.
authority.isWindowOpen = false
let closed = router.handle(makeRequest("GET", "/authorize", query: authorizeQuery()))
expect(closed.status == 403, "GET /authorize with no consent window must be refused")
expect(
    extractHiddenNonce(from: String(decoding: closed.body, as: UTF8.self)) == nil,
    "a refused request must carry no nonce"
)
expect(authority.lastID == 0, "a refused request must not reach the app")

authority.isWindowOpen = true

// The page cannot approve itself: the consent bypass that let any local
// process mint a token by posting the form.
let waiting = router.handle(makeRequest("GET", "/authorize", query: authorizeQuery()))
let html = String(decoding: waiting.body, as: UTF8.self)
expect(html.contains("123 457"), "the waiting page must show the request's code")
if let styleStart = html.range(of: "<style>"),
   let styleEnd = html.range(of: "</style>", range: styleStart.upperBound ..< html.endIndex)
{
    let css = html[styleStart.upperBound ..< styleEnd.lowerBound]
    let baseRoot = css.range(of: ":root")
    let darkMedia = css.range(of: "@media (prefers-color-scheme: dark)")
    expect(
        baseRoot != nil && darkMedia != nil && baseRoot!.lowerBound < darkMedia!.lowerBound,
        "consent HTML must place @media (prefers-color-scheme: dark) after the base :root CSS rule",
    )
    if let darkMedia {
        let darkRoot = css.range(of: ":root", range: darkMedia.upperBound ..< css.endIndex)
        expect(
            darkRoot != nil && css.range(of: ":root", range: darkRoot!.upperBound ..< css.endIndex) == nil,
            "consent HTML must override :root inside @media (prefers-color-scheme: dark) without a later :root rule shadowing it",
        )
    }
} else {
    expect(false, "consent HTML must include a <style> block")
}
let csp = waiting.headers.first { $0.0 == "Content-Security-Policy" }?.1 ?? ""
expect(
    csp.contains("script-src 'nonce-") && csp.contains("connect-src 'self'"),
    "the waiting page's CSP must allow only its own script and polling"
)
let nonce = extractHiddenNonce(from: html)!
let selfApproval = router.handle(makeFormRequest("POST", "/authorize", form: ["nonce": nonce, "decision": "approve"]))
expect(selfApproval.status == 403, "POST /authorize approve must be refused")
expect((status(nonce)["state"] as? String) == "pending", "a refused self-approval must leave the request waiting")
let cancel = router.handle(makeFormRequest("POST", "/authorize", form: ["nonce": nonce, "decision": "deny"]))
expect(cancel.status == 302, "Cancel must redirect")
expect(
    (cancel.headers.first { $0.0.lowercased() == "location" }?.1 ?? "").contains("error=access_denied"),
    "Cancel must deny"
)

// Refused in the app.
let refused = authorize(answer: .denied, state: "s0")
expect(
    refused.contains("error=access_denied") && refused.contains("state=s0"),
    "a refusal must reach the client as access_denied"
)

// Allowed in the app.
let location = authorize(answer: .allowed, state: "xyz123")
let callbackComponents = URLComponents(string: location)!
let code = callbackComponents.queryItems!.first { $0.name == "code" }!.value!
let returnedState = callbackComponents.queryItems!.first { $0.name == "state" }!.value!
expect(returnedState == "xyz123", "state must round-trip")

// Wrong PKCE verifier must fail & consume code
let badTok = router.handle(makeFormRequest("POST", "/token", form: [
    "grant_type": "authorization_code",
    "code": code,
    "client_id": clientID,
    "redirect_uri": redirectURI,
    "code_verifier": "wrong-verifier",
]))
expect(badTok.status == 400, "wrong PKCE verifier must fail")

// Re-authorize and succeed
let code2 = URLComponents(string: authorize(answer: .allowed))!
    .queryItems!.first { $0.name == "code" }!.value!

let tok = router.handle(makeFormRequest("POST", "/token", form: [
    "grant_type": "authorization_code",
    "code": code2,
    "client_id": clientID,
    "redirect_uri": redirectURI,
    "code_verifier": verifier,
]))
expect(tok.status == 200, "valid PKCE exchange must succeed")
let tokJSON = jsonBody(tok)
let accessToken = tokJSON["access_token"] as! String
let refreshToken = tokJSON["refresh_token"] as! String

// Refresh token rotation
let refreshed = router.handle(makeFormRequest("POST", "/token", form: [
    "grant_type": "refresh_token",
    "refresh_token": refreshToken,
    "client_id": clientID,
]))
expect(refreshed.status == 200, "refresh_token grant must succeed")
let newAccessToken = jsonBody(refreshed)["access_token"] as! String
expect(newAccessToken != accessToken, "refresh must rotate access_token")
expect(
    authority.reports(settlingOn: [0, 1]) == [0, 1],
    "a token must report one authorized client, and a refresh no change"
)

// 6. Authenticated MCP calls + session isolation
let authHeader = ["Authorization": "Bearer \(newAccessToken)"]

let initResp = router.handle(makeJSONRequest("POST", "/mcp", headers: authHeader, json: [
    "jsonrpc": "2.0",
    "id": 1,
    "method": "initialize",
    "params": ["protocolVersion": "2025-03-26"],
]))
expect(initResp.status == 200, "initialize must succeed")
expect(initResp.headers.contains { $0.0.lowercased() == "mcp-session-id" }, "initialize must return Mcp-Session-Id")

let listToolsResp = router.handle(makeJSONRequest("POST", "/mcp", headers: authHeader, json: [
    "jsonrpc": "2.0",
    "id": 2,
    "method": "tools/list",
]))
let tools = (jsonBody(listToolsResp)["result"] as! [String: Any])["tools"] as! [[String: Any]]
expect(tools.count == 6, "expected 6 MCP tools, got \(tools.count)")

// Private user session 1 must NOT be readable when allowAllSessions == false
let readPrivate = router.handle(makeJSONRequest("POST", "/mcp", headers: authHeader, json: [
    "jsonrpc": "2.0",
    "id": 3,
    "method": "tools/call",
    "params": ["name": "session_read", "arguments": ["session_id": 1]],
]))
let readPrivateResult = jsonBody(readPrivate)["result"] as! [String: Any]
expect((readPrivateResult["isError"] as? Bool) == true, "non-MCP session must be denied by default")

// Open MCP session, send input, read, close
let openResp = router.handle(makeJSONRequest("POST", "/mcp", headers: authHeader, json: [
    "jsonrpc": "2.0",
    "id": 4,
    "method": "tools/call",
    "params": ["name": "session_open", "arguments": ["cwd": "/tmp"]],
]))
let openResult = jsonBody(openResp)["result"] as! [String: Any]
expect((openResult["isError"] as? Bool) == false, "session_open should succeed")

let sendResp = router.handle(makeJSONRequest("POST", "/mcp", headers: authHeader, json: [
    "jsonrpc": "2.0",
    "id": 5,
    "method": "tools/call",
    "params": ["name": "session_send", "arguments": ["session_id": 10, "text": "ls", "keys": ["Enter"]]],
]))
expect(((jsonBody(sendResp)["result"] as! [String: Any])["isError"] as? Bool) == false, "session_send should succeed")

let readResp = router.handle(makeJSONRequest("POST", "/mcp", headers: authHeader, json: [
    "jsonrpc": "2.0",
    "id": 6,
    "method": "tools/call",
    "params": ["name": "session_read", "arguments": ["session_id": 10]],
]))
let readContent = ((jsonBody(readResp)["result"] as! [String: Any])["content"] as! [[String: Any]])[0]["text"] as! String
expect(readContent.contains("ls[Enter]"), "session_read should contain sent input")

let execResp = router.handle(makeJSONRequest("POST", "/mcp", headers: authHeader, json: [
    "jsonrpc": "2.0",
    "id": 7,
    "method": "tools/call",
    "params": ["name": "shell_exec", "arguments": ["command": "echo hi"]],
]))
let execText = ((jsonBody(execResp)["result"] as! [String: Any])["content"] as! [[String: Any]])[0]["text"] as! String
expect(execText.contains("ran:echo hi"), "shell_exec should return output")

// Revoke token and verify 401
let revokeResp = router.handle(makeFormRequest("POST", "/revoke", form: ["token": newAccessToken]))
expect(revokeResp.status == 200, "revoke should return 200")
let afterRevoke = router.handle(makeJSONRequest("POST", "/mcp", headers: authHeader, json: [
    "jsonrpc": "2.0",
    "id": 8,
    "method": "ping",
]))
expect(afterRevoke.status == 401, "revoked token must return 401")
expect(
    authority.reports(settlingOn: [0, 1, 0]) == [0, 1, 0],
    "revoking the last token must report no authorized clients"
)

// 7. Marker parsing check
let parsed = DaemonShellBackend.extractMarker(from: "hello world\n__MARKER__:42\n", marker: "__MARKER__")
expect(parsed?.output == "hello world" && parsed?.exitCode == 42, "marker extraction failed")

/// The shell a command runs in prints the marker however the command ends.
private func exec(_ command: String, shell: String) -> (output: String, exitCode: Int)? {
    let marker = "__TEST_EXIT__"
    let arguments = DaemonShellBackend.execArguments(shell: shell, command: command, marker: marker)
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: arguments[0])
    process.arguments = Array(arguments.dropFirst())
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    try! process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return DaemonShellBackend.extractMarker(from: String(decoding: output, as: UTF8.self), marker: marker)
}

for shell in ["/bin/sh", "/bin/zsh"] {
    for (command, exitCode) in [
        ("echo hi", 0),
        ("echo hi\nfalse", 1),
        ("echo hi; exit 3", 3),
        ("set -e; echo hi; false; echo no", 1),
        ("echo hi; exec /usr/bin/false", 1),
    ] {
        let result = exec(command, shell: shell)
        expect(
            result?.output == "hi" && result?.exitCode == exitCode,
            "\(shell) lost the end of '\(command)': \(String(describing: result))",
        )
    }
    let unparsed = exec("echo hi; if", shell: shell)
    expect(unparsed.map { $0.exitCode != 0 && !$0.output.isEmpty } == true, "\(shell) lost a syntax error")
}

// 8. End-to-end TCP loopback smoke test via LocalHTTPServer
let liveServer = LocalHTTPServer(port: 0) { req in
    router.handle(req)
}
try! liveServer.start()
defer { liveServer.stop() }
expect(liveServer.boundPort > 0, "LocalHTTPServer must bind an ephemeral port")

let healthURL = URL(string: "http://127.0.0.1:\(liveServer.boundPort)/health")!
let sem = DispatchSemaphore(value: 0)
var healthOK = false
URLSession.shared.dataTask(with: healthURL) { data, resp, _ in
    if let http = resp as? HTTPURLResponse, http.statusCode == 200, let data,
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       (obj["ok"] as? Bool) == true
    {
        healthOK = true
    }
    sem.signal()
}.resume()
expect(sem.wait(timeout: .now() + 5) == .success && healthOK, "live TCP /health check failed")

print("MCPHarness: all tests passed")
