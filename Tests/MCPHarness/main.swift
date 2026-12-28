import CryptoKit
import Foundation
import Network
import XPC

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

/// This device and one paired host, each with a session 1 of its own, and a host that is off.
final class MockBackend: ShellBackend {
    static let hostID = "HOST-A"

    var sessions: [MCPSessionReference: (info: MCPSessionInfo, buffer: String)] = [:]
    var nextID: UInt64 = 10

    init() {
        add(MCPSessionReference(id: 1), title: "user-tab", buffer: "user screen", isMCPOwned: false)
        add(MCPSessionReference(id: 1, host: Self.hostID), title: "host-tab", buffer: "host screen", isMCPOwned: false)
    }

    private func add(_ reference: MCPSessionReference, title: String, buffer: String, isMCPOwned: Bool) {
        sessions[reference] = (
            MCPSessionInfo(
                reference: reference,
                hostName: reference.host == nil ? nil : "Studio@Home",
                title: title,
                columns: 80,
                rows: 24,
                isAttached: true,
                processName: "zsh",
                currentDirectory: "/Users/test",
                isMCPOwned: isMCPOwned,
            ),
            buffer,
        )
    }

    private func resolve(_ host: String?) throws -> String? {
        guard let host else { return nil }
        guard [Self.hostID, "Studio@Home"].contains(host) else { throw CLIError.hostNotPaired(host) }
        return Self.hostID
    }

    private func resolve(_ session: MCPSessionReference) throws -> MCPSessionReference {
        let resolved = try MCPSessionReference(id: session.id, host: resolve(session.host))
        guard sessions[resolved] != nil else { throw CLIError.refused(.unknownSession, nil) }
        return resolved
    }

    func listSessions(host: String?) throws -> MCPSessionListing {
        let only = try resolve(host)
        return MCPSessionListing(
            sessions: sessions.values.map(\.info)
                .filter { only == nil || $0.reference.host == only }
                .sorted { ($0.reference.host ?? "", $0.reference.id) < ($1.reference.host ?? "", $1.reference.id) },
            hosts: [MCPHostInfo(id: Self.hostID, name: "Studio@Home")]
                + (only == nil ? [MCPHostInfo(id: "HOST-B", name: "Laptop", failure: "it is off")] : []),
        )
    }

    func openSession(
        host: String?,
        cwd _: String?,
        shell _: String?,
        command _: [String]?,
        env _: [String: String]?,
        columns _: UInt16?,
        rows _: UInt16?,
        showInApp _: Bool,
    ) throws -> MCPSessionReference {
        let reference = try MCPSessionReference(id: nextID, host: resolve(host))
        nextID += 1
        add(reference, title: "zsh", buffer: "ready> ", isMCPOwned: true)
        return reference
    }

    func sendInput(session: MCPSessionReference, text: String?, keys: [String]?) throws {
        let session = try resolve(session)
        sessions[session]?.buffer += (text ?? "") + (keys.map { "[\($0.joined(separator: ","))]" } ?? "")
    }

    func readSession(_ session: MCPSessionReference, full: Bool) throws -> String {
        let buffer = try sessions[resolve(session)]?.buffer ?? ""
        return full ? "FULL:\(buffer)" : buffer
    }

    func closeSession(_ session: MCPSessionReference) throws {
        try sessions.removeValue(forKey: resolve(session))
    }

    func execCommand(
        host: String?,
        command: String,
        cwd _: String?,
        shell _: String?,
        env _: [String: String]?,
        timeoutMs _: Int,
        maxOutputBytes _: Int,
    ) throws -> MCPExecResult {
        try MCPExecResult(output: "ran:\(command)@\(resolve(host) ?? "here")", exitCode: 0, timedOut: false)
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
let mcp = MCPHandler(backend: backend)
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

// 6. Authenticated MCP calls, over every session on this device and the paired hosts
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

func call(_ tool: String, _ arguments: [String: Any]) -> (text: String, isError: Bool) {
    let response = router.handle(makeJSONRequest("POST", "/mcp", headers: authHeader, json: [
        "jsonrpc": "2.0",
        "id": 3,
        "method": "tools/call",
        "params": ["name": tool, "arguments": arguments],
    ]))
    let result = jsonBody(response)["result"] as! [String: Any]
    let content = result["content"] as! [[String: Any]]
    return (content[0]["text"] as! String, result["isError"] as! Bool)
}

func object(_ reply: (text: String, isError: Bool)) -> [String: Any] {
    expect(!reply.isError, "a tool failed: \(reply.text)")
    return (try? JSONSerialization.jsonObject(with: Data(reply.text.utf8))) as? [String: Any] ?? [:]
}

// The list holds the person's own tabs and the hosts', each under an id of its own.
let listed = object(call("session_list", [:]))
let rows = listed["sessions"] as! [[String: Any]]
expect(rows.map { $0["session_id"] as? String } == ["1", "1@HOST-A"], "session_list lost a session: \(rows)")
expect(rows.map { $0["title"] as? String } == ["user-tab", "host-tab"], "session_list lost a title: \(rows)")
expect(rows[0]["host"] == nil && rows[1]["host"] as? String == "Studio@Home", "a host's rows must name it, and only they")
let hosts = listed["hosts"] as! [[String: Any]]
expect(hosts.map { $0["host_id"] as? String } == ["HOST-A", "HOST-B"], "session_list lost a host: \(hosts)")
expect(
    hosts[0]["reachable"] as? Bool == true && hosts[0]["error"] == nil
        && hosts[1]["reachable"] as? Bool == false && hosts[1]["error"] as? String == "it is off",
    "a host that is off must be said to be, not left out: \(hosts)",
)
let onHost = object(call("session_list", ["host": "Studio@Home"]))["sessions"] as! [[String: Any]]
expect(onHost.map { $0["session_id"] as? String } == ["1@HOST-A"], "session_list must keep to the host asked for")
let unpaired = call("session_list", ["host": "Nowhere"])
expect(unpaired.isError && unpaired.text.contains("session_list"), "an unpaired host must be refused in the tools' terms")

// The same number on two devices is two sessions, however the client puts the id.
for (arguments, screen) in [
    (["session_id": "1"], "user screen"),
    (["session_id": 1], "user screen"),
    (["session_id": "1@HOST-A"], "host screen"),
    (["session_id": "1@Studio@Home"], "host screen"),
    (["session_id": 1, "host": "HOST-A"], "host screen"),
] as [([String: Any], String)] {
    let read = call("session_read", arguments)
    expect(!read.isError && read.text == screen, "session_read \(arguments) read \(read.text)")
}
for id in ["", "@HOST-A", "1@", "x@HOST-A", "-1", -1, 2, "2@HOST-A"] as [Any] {
    expect(call("session_read", ["session_id": id]).isError, "session_id \(id) must be refused")
}

// Open, send input, read and close, here and on the host.
for (host, id) in [(nil, "10"), ("HOST-A", "11@HOST-A")] as [(String?, String)] {
    var arguments: [String: Any] = ["cwd": "/tmp"]
    arguments["host"] = host
    expect(object(call("session_open", arguments))["session_id"] as? String == id, "session_open must return \(id)")
    _ = object(call("session_send", ["session_id": id, "text": "ls", "keys": ["Enter"]]))
    expect(call("session_read", ["session_id": id]).text.contains("ls[Enter]"), "session_read should contain sent input")
    _ = object(call("session_close", ["session_id": id]))
    expect(call("session_read", ["session_id": id]).isError, "a closed session must be gone")
}
expect(call("session_read", ["session_id": "1"]).text == "user screen", "the host's input reached this device's session")

expect(call("shell_exec", ["command": "echo hi"]).text.contains("ran:echo hi@here"), "shell_exec should return output")
expect(
    call("shell_exec", ["command": "echo hi", "host": "HOST-A"]).text.contains("ran:echo hi@HOST-A"),
    "shell_exec must run on the host asked for",
)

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

/// A host that opens a session, shows some looks at it, then does what `then` says of every request.
private final class FadingHost: DaemonRequester {
    enum Fate {
        /// The link is up but nothing answers.
        case stalls
        /// The link is gone.
        case drops
        /// The session is gone.
        case exits
        /// The command goes on.
        case answers
    }

    var requestTimeout: TimeInterval = 30
    private var looks: Int
    private let fate: Fate
    private(set) var isClosed = false

    init(looks: Int, then fate: Fate) {
        self.looks = looks
        self.fate = fate
    }

    func request(_ operation: iGhostVTOperation, _ fill: (xpc_object_t) -> Void) throws -> xpc_object_t {
        fill(xpc_dictionary_create(nil, nil, 0))
        let reply = xpc_dictionary_create(nil, nil, 0)
        switch operation {
        case .openSession:
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.sessionID, 7)
        case .snapshotSession where looks > 0 || fate == .answers:
            looks -= 1
            DaemonClient.setData(Data("partial".utf8), iGhostVTWireKey.data, in: reply)
        case .snapshotSession:
            switch fate {
            case .stalls:
                usleep(UInt32(requestTimeout * 1_000_000))
                throw CLIError.hostTimedOut("Studio")
            case .drops, .answers:
                throw CLIError.hostLost("Studio")
            case .exits:
                throw CLIError.refused(.unknownSession, nil)
            }
        case .closeSession:
            isClosed = true
        default:
            break
        }
        return reply
    }

    func cancel() {}
}

private func execute(over client: FadingHost, timeout: TimeInterval) -> (Result<MCPExecResult, Error>, TimeInterval) {
    let start = Date()
    let result = Result {
        try DaemonShellBackend.execute(
            "sleep 60",
            cwd: nil,
            shell: "/bin/sh",
            env: nil,
            timeout: timeout,
            maxOutputBytes: 1024,
            over: client,
            on: nil,
        )
    }
    return (result, Date().timeIntervalSince(start))
}

// 8. A command whose device goes quiet is answered for in time, with what it had printed.
for fate in [FadingHost.Fate.stalls, .answers] {
    let host = FadingHost(looks: 1, then: fate)
    let (result, elapsed) = execute(over: host, timeout: 1.5)
    let given = try? result.get()
    expect(given?.timedOut == true && given?.output == "partial", "\(fate): the output so far was lost: \(result)")
    expect(elapsed < 3, "\(fate): the command held its caller for \(elapsed) s of the 1.5 asked for")
    expect(host.isClosed, "\(fate): the command's session was left open")
}
if case let (.failure(error), _) = execute(over: FadingHost(looks: 1, then: .drops), timeout: 10) {
    expect(error.localizedDescription.contains("partial"), "a lost host must not take the output along: \(error)")
} else {
    expect(false, "a lost host must be an error, not a finished command")
}
let exited = try? execute(over: FadingHost(looks: 1, then: .exits), timeout: 10).0.get()
expect(exited?.output == "partial" && exited?.timedOut == false && exited?.exitCode == nil, "an exited session gives its output")

// 9. End-to-end TCP loopback smoke test via LocalHTTPServer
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
