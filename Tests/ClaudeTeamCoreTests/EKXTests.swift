import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ClaudeTeamCore

/// A pretend EKX server: sign-in endpoints and the MCP endpoint, answered inside the process.
final class FakeEKX: URLProtocol, @unchecked Sendable {
    struct State {
        var knownClients: Set<String> = [EKXClient.defaultClientId]
        /// Clients that need a secret at /token.
        var secrets: [String: String] = [:]
        var validToken = "access-1"
        var refreshWorks = true
        var refreshes = 0
        var registrations = 0
        var emptyResults = false
        var calls: [(tool: String, args: JSONValue)] = []
        var issued = 0
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    static func with<T>(_ f: (inout State) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return f(&state)
    }

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeEKX.self]
        return URLSession(configuration: c)
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "ekx.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func body() -> Data {
        if let d = request.httpBody { return d }
        guard let s = request.httpBodyStream else { return Data() }
        s.open(); defer { s.close() }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = s.read(&buf, maxLength: buf.count)
            if n <= 0 { return out }
            out.append(buf, count: n)
        }
    }

    override func startLoading() {
        let (code, headers, text) = Self.answer(request, body())
        let resp = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func answer(_ req: URLRequest, _ body: Data) -> (Int, [String: String], String) {
        let json = ["Content-Type": "application/json"]
        let url = req.url!
        let base = "https://ekx.example"
        func form() -> [String: String] {
            var c = URLComponents()
            c.percentEncodedQuery = String(decoding: body, as: UTF8.self)
            return Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        }
        switch url.path {
        case "/.well-known/oauth-protected-resource/mcp":
            return (200, json, #"{"resource": "\#(base)/mcp", "authorization_servers": ["\#(base)"], "scopes_supported": ["ekx.read"]}"#)
        case "/.well-known/oauth-authorization-server":
            return (200, json, """
            {"issuer": "\(base)", "authorization_endpoint": "\(base)/authorize", "token_endpoint": "\(base)/token",
             "registration_endpoint": "\(base)/register",
             "token_endpoint_auth_methods_supported": ["client_secret_post", "client_secret_basic"]}
            """)
        case "/authorize":
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "client_id" }?.value ?? ""
            return with { $0.knownClients.contains(id) } ? (200, [:], "sign in") : (400, json, #"{"error": "invalid_client"}"#)
        case "/register":
            let method = JSONValue.parse(body)?["token_endpoint_auth_method"]?.stringValue ?? ""
            with { $0.registrations += 1; $0.knownClients.insert("own"); $0.secrets["own"] = "s3cret" }
            return (201, json, #"{"client_id": "own", "client_secret": "s3cret", "token_endpoint_auth_method": "\#(method)"}"#)
        case "/token":
            let f = form()
            return with { s in
                if let secret = s.secrets[f["client_id"] ?? ""], f["client_secret"] != secret {
                    return (401, json, #"{"error": "invalid_client"}"#)
                }
                if f["grant_type"] == "refresh_token" {
                    s.refreshes += 1
                    guard s.refreshWorks else { return (400, json, #"{"error": "invalid_grant"}"#) }
                }
                s.issued += 1
                s.validToken = "access-\(s.issued)"
                return (200, json, #"{"access_token": "\#(s.validToken)", "refresh_token": "r\#(s.issued)", "expires_in": 3600}"#)
            }
        case "/mcp":
            guard req.value(forHTTPHeaderField: "Authorization") == "Bearer \(with { $0.validToken })" else {
                return (401, ["WWW-Authenticate": "Bearer resource_metadata=\"\(base)/.well-known/oauth-protected-resource/mcp\""], "")
            }
            return mcp(JSONValue.parse(body) ?? .null)
        default:
            return (404, [:], "")
        }
    }

    static func mcp(_ m: JSONValue) -> (Int, [String: String], String) {
        guard let id = m["id"] else { return (202, [:], "") }
        let result: JSONValue
        switch m["method"]?.stringValue {
        case "initialize":
            result = ["protocolVersion": "2025-06-18", "instructions": "Read the ekx-graph-explorer skill first."]
        case "tools/list":
            let s: JSONValue = ["type": "string"], i: JSONValue = ["type": "integer"]
            result = ["tools": [
                ["name": "search_ekx", "inputSchema": ["properties": ["query": s, "fq": s, "fl": s, "hits": i, "start": i, "session_uuid": s], "required": ["query"]]],
                ["name": "suggest_ekx", "inputSchema": ["properties": ["beginning": s], "required": ["beginning"]]],
                ["name": "execute_sparql", "inputSchema": ["properties": ["sparql": s], "required": ["sparql"]]],
                ["name": "ekx_health_check", "inputSchema": ["properties": [:]]],
                ["name": "drop_graph", "inputSchema": ["properties": [:]]],
            ]]
        case "tools/call":
            let tool = m["params"]?["name"]?.stringValue ?? ""
            let args = m["params"]?["arguments"] ?? [:]
            with { $0.calls.append((tool, args)) }
            switch tool {
            case "search_ekx":
                let start = args["start"]?.intValue ?? 0, hits = args["hits"]?.intValue ?? 10
                let all = with { $0.emptyResults } ? 0 : 25
                let rows = (start..<max(start, min(all, start + hits))).map { n -> JSONValue in
                    ["uri": .string("https://ekg.cloud.sap/SAP/X/\(n)"), "label": "Sustainability", "subject_type": "Instance",
                     "stereotype_label": "05.06 Document"]
                }
                result = ["structuredContent": ["result": .array(rows)],
                          "content": .array(rows.map { ["type": "text", "text": .string($0.compactString())] })]
            case "suggest_ekx":
                result = ["structuredContent": ["result": ["sustainability", "sustainable product"]], "content": []]
            case "ekx_health_check":
                result = ["content": [["type": "text", "text": #"{"status":"ok","ekx_reachable":true}"#]]]
            default:
                result = ["content": [["type": "text", "text": "done"]]]
            }
        default:
            return (200, ["Content-Type": "application/json"],
                    JSONValue.object(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "no"]]).compactString())
        }
        // Streamable HTTP may answer as an event stream.
        return (200, ["Content-Type": "text/event-stream", "Mcp-Session-Id": "s1"],
                "event: message\ndata: " + JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).compactString() + "\n\n")
    }
}

/// Pretend `/usr/bin/security`: items by account.
final class FakeKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    private(set) var longestLine = 0
    var broken = false

    var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }

    var runner: EKXKeychainStore.Runner {
        { args, stdin in
            self.lock.lock(); defer { self.lock.unlock() }
            if args == ["-i"], let line = stdin {
                self.longestLine = max(self.longestLine, line.utf8.count)
                let f = line.components(separatedBy: "\"")
                if !self.broken { self.items[f[1]] = f[5] }
                return (0, "")
            }
            let account = args[2]
            guard let v = self.items[account] else { return (44, "") }
            if args[0] == "delete-generic-password" { self.items[account] = nil; return (0, "") }
            return (0, v + "\n")
        }
    }
}

final class EKXTests: XCTestCase {
    private let port: UInt16 = 28766
    private var keychain = FakeKeychain()

    override func setUp() {
        FakeEKX.with { $0 = FakeEKX.State() }
        keychain = FakeKeychain()
    }

    private func client() -> EKXClient {
        EKXClient(serverURL: URL(string: "https://ekx.example/mcp")!, port: port, store: EKXKeychainStore(run: keychain.runner),
                  session: FakeEKX.session())
    }

    /// Plays the browser: answers the redirect with a code.
    private func signIn(_ c: EKXClient, state override: String? = nil) async throws {
        let port = self.port
        try await c.signIn { url in
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            func v(_ n: String) -> String { q.first { $0.name == n }?.value ?? "" }
            XCTAssertEqual(v("redirect_uri"), "http://localhost:\(port)/mcp-callback")
            XCTAssertEqual(v("resource"), "https://ekx.example/mcp")
            XCTAssertEqual(v("scope"), "ekx.read")
            XCTAssertEqual(v("code_challenge_method"), "S256")
            Task.detached {
                _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/mcp-callback?code=c&state=\(override ?? v("state"))")!)
            }
        }
    }

    // MARK: Sign-in

    func testSignInThenSearch() async throws {
        let c = client()
        do { _ = try await c.search("x"); XCTFail("not signed in") } catch { XCTAssertEqual(error as? EKXError, .notSignedIn) }
        try await signIn(c)
        let page = try await c.search("sustainability", type: "Instance")
        XCTAssertEqual(page.items.count, 20)
        XCTAssertEqual(page.items.first?.stereotypeName, "Document")
        let call = FakeEKX.with { $0.calls.last! }
        XCTAssertEqual(call.args["fq"], "type:\"Instance\"")
        XCTAssertEqual(call.args["hits"], 20)
        XCTAssertEqual(FakeEKX.with { $0.registrations }, 0)
        // Next launch: signed in from the Keychain.
        let has = await client().hasToken
        XCTAssertTrue(has)
    }

    func testUnknownClientRegistersItself() async throws {
        FakeEKX.with { $0.knownClients = [] }
        let c = client()
        try await signIn(c)
        XCTAssertEqual(FakeEKX.with { $0.registrations }, 1)
        _ = try await c.search("a")
        // The registered client is used again.
        await c.signOut()
        try await signIn(c)
        XCTAssertEqual(FakeEKX.with { $0.registrations }, 1)
    }

    func testClientThatNeedsASecretRegistersItself() async throws {
        FakeEKX.with { $0.secrets[EKXClient.defaultClientId] = "unknown to us" }
        let c = client()
        try await signIn(c)
        XCTAssertEqual(FakeEKX.with { $0.registrations }, 1)
    }

    /// Only the host is given: the endpoint is found under /mcp and remembered.
    func testFindsTheEndpoint() async throws {
        func make() -> EKXClient {
            EKXClient(serverURL: URL(string: "https://ekx.example/")!, port: port, store: EKXKeychainStore(run: keychain.runner),
                      session: FakeEKX.session())
        }
        let c = make()
        try await signIn(c)
        let page = try await c.search("a")
        XCTAssertEqual(page.items.count, 20)
        let again = try await make().search("a")
        XCTAssertEqual(again.items.count, 20)
    }

    func testWrongStateIsRefused() async {
        let c = client()
        do { try await signIn(c, state: "other"); XCTFail("accepted") } catch { XCTAssertEqual(error as? OAuthError, .stateMismatch) }
        let has = await c.hasToken
        XCTAssertFalse(has)
    }

    func testPortInUse() async throws {
        let other = try LoopbackServer(port: port)
        defer { other.stop() }
        do { try await signIn(client()); XCTFail("port was busy") } catch {
            XCTAssertEqual(error as? EKXError, .portBusy(port))
            XCTAssertTrue(error.localizedDescription.contains("\(port)"))
        }
    }

    // MARK: Tokens

    func testRefreshOnceForParallelCalls() async throws {
        let c = client()
        try await signIn(c)
        FakeEKX.with { $0.validToken = "changed" }
        async let a = c.search("a")
        async let b = c.suggest("sus")
        async let d = c.search("d")
        let (x, y, z) = try await (a, b, d)
        XCTAssertEqual(x.items.count + z.items.count, 40)
        XCTAssertEqual(y, ["sustainability", "sustainable product"])
        XCTAssertEqual(FakeEKX.with { $0.refreshes }, 1)
    }

    func testRefusedRefreshSignsOut() async throws {
        let c = client()
        try await signIn(c)
        FakeEKX.with { $0.validToken = "changed"; $0.refreshWorks = false }
        do { _ = try await c.search("a"); XCTFail("token was refused") } catch { XCTAssertEqual(error as? EKXError, .notSignedIn) }
        let has = await client().hasToken
        XCTAssertFalse(has)
    }

    func testKeychainSplitsLongTokens() throws {
        let store = EKXKeychainStore(run: keychain.runner)
        let m = OAuthServerMetadata(issuer: nil, authorizationEndpoint: "https://a/authorize", tokenEndpoint: "https://a/token",
                                    registrationEndpoint: nil, scopesSupported: nil)
        var s = OAuthState(serverURL: "https://a/mcp", resource: nil, scope: nil, metadata: m, registration: nil,
                           tokens: OAuthTokens(accessToken: String(repeating: "x", count: 6000), refreshToken: "r",
                                               expiresAt: Date(timeIntervalSince1970: 100), scope: nil))
        try store.save(s)
        XCTAssertGreaterThan(keychain.count, 3)
        XCTAssertLessThan(keychain.longestLine, 4096)
        XCTAssertEqual(store.load(), s)
        s.tokens?.accessToken = "short"
        try store.save(s)
        XCTAssertEqual(keychain.count, 1)
        XCTAssertEqual(store.load(), s)
        try store.save(nil)
        XCTAssertEqual(keychain.count, 0)
        XCTAssertNil(store.load())
        keychain.broken = true
        XCTAssertThrowsError(try store.save(s))
    }

    // MARK: Results

    func testPagingAndEmptyResults() async throws {
        let c = client()
        try await signIn(c)
        let second = try await c.search("a", start: 20)
        XCTAssertEqual(second.items.map(\.path), (20..<25).map { "SAP/X/\($0)" })
        FakeEKX.with { $0.emptyResults = true }
        let none = try await c.search("a")
        XCTAssertTrue(none.items.isEmpty)
        XCTAssertFalse(none.unreadable)
        let ok = try await c.health()
        XCTAssertTrue(ok)
    }

    /// Shape of a real answer (2026-12-23): `{"result": [...]}`, `source_label` may be missing.
    func testParseRealShape() {
        let text = #"{"result":[{"uri":"https://ekg.cloud.sap/SAP/MXP/CM/FT/Sustainability","label":"Sustainability","subject_type":"Instance","stereotype_label":"03.01.01 Business Domain"},{"uri":"https://ekg.cloud.sap/SAP/S4H/GTNC/SACHAC/EHSSUS","label":"Sustainability","subject_type":"Derivative Instance","source_label":"SAP Global Technical Name Catalog","stereotype_label":"03.02.02.01 Solution Component"}]}"#
        let inner = JSONValue.parse(text)!
        let blocks = inner["result"]!.arrayValue!.map { v -> JSONValue in ["type": "text", "text": .string(v.compactString())] }
        for r: JSONValue in [["structuredContent": inner], ["content": [["type": "text", "text": .string(text)]]], ["content": .array(blocks)]] {
            let p = EKXParser.page(r)
            XCTAssertEqual(p.items.map(\.path), ["SAP/MXP/CM/FT/Sustainability", "SAP/S4H/GTNC/SACHAC/EHSSUS"])
            XCTAssertEqual(p.items[0].stereotypeName, "Business Domain")
            XCTAssertNil(p.items[0].source)
            XCTAssertEqual(p.items[1].source, "SAP Global Technical Name Catalog")
        }
        XCTAssertTrue(EKXParser.page(["content": [["type": "text", "text": "Something else"]]]).unreadable)
    }

    // MARK: Threads and chats

    func testReadToolsOnly() async throws {
        let c = client()
        try await signIn(c)
        let list = try await c.readTools()
        XCTAssertEqual(list["instructions"], "Read the ekx-graph-explorer skill first.")
        XCTAssertEqual(list["tools"]?.arrayValue?.count, 4)
        let text = try await c.callReadTool("search_ekx", arguments: ["query": "a", "hits": 2])
        XCTAssertTrue(text.contains("ekg.cloud.sap/SAP/X/1"))
        do { _ = try await c.callReadTool("drop_graph", arguments: [:]); XCTFail("not a read") } catch {
            XCTAssertEqual(error as? EKXError, .notReadTool("drop_graph"))
        }
        do { _ = try await c.callReadTool("execute_sparql", arguments: ["sparql": "DELETE WHERE { ?s ?p ?o }"]); XCTFail("not a read") } catch {
            XCTAssertEqual(error as? EKXError, .notReadQuery)
        }
        _ = try await c.callReadTool("execute_sparql", arguments: ["sparql": "SELECT * { ?s ?p ?o } LIMIT 1"])
    }

    func testReadQuery() {
        XCTAssertTrue(EKXClient.isReadQuery("# note\nPREFIX a: <http://x#>\nprefix : <http://y>\n select ?s { ?s ?p ?o }"))
        XCTAssertTrue(EKXClient.isReadQuery("ASK { ?s ?p ?o }"))
        XCTAssertFalse(EKXClient.isReadQuery("PREFIX a: <http://x#> INSERT DATA { a:b a:c a:d }"))
        XCTAssertFalse(EKXClient.isReadQuery("# SELECT\nDROP ALL"))
    }

    func testSkill() {
        XCTAssertEqual(EKXSkill.query(in: " /ekx  green ledger\n"), "green ledger")
        XCTAssertEqual(EKXSkill.query(in: "/Wiki"), "")
        XCTAssertNil(EKXSkill.query(in: "/ekxtra"))
        XCTAssertNil(EKXSkill.query(in: "see /ekx a"))
        XCTAssertEqual(EKXSkill.matches("/"), ["/ekx", "/wiki"])
        XCTAssertEqual(EKXSkill.matches("/w"), ["/wiki"])
        XCTAssertEqual(EKXSkill.matches("/ekx a"), [])
        // claude would read a leading slash as its own command.
        XCTAssertFalse(EKXSkill.prompt("a").hasPrefix("/"))
        XCTAssertEqual(EKXSkill.display(EKXSkill.prompt("green ledger")), "/ekx green ledger")
        XCTAssertEqual(EKXSkill.display("hello"), "hello")
    }

    func testConversationList() {
        let a = EKXConversation(title: "A"), b = EKXConversation(title: "B")
        XCTAssertEqual(EKXConversation.saving(a, in: [b, a]).map(\.title), ["A", "B"])
        XCTAssertEqual(EKXConversation.saving(EKXConversation(), in: [b]).map(\.title), ["B"])
        XCTAssertEqual(EKXConversation.saving(a, in: [b], max: 1).map(\.title), ["A"])
        XCTAssertEqual(EKXConversation.title(from: "what\n is  this"), "what is this")
    }

    func testWikiChatHasOnlyTheWikiTool() async {
        let id = EKXConversation().id
        XCTAssertNotNil(ThreadIdentity.rolePolicy(threadId: id, toolName: "Bash"))
        XCTAssertNotNil(ThreadIdentity.rolePolicy(threadId: id, toolName: "Read"))
        let broker = PermissionBroker(rules: { _ in [] }, saveRule: { _, _ in }, policy: { _, _, _ in nil }, autoAllow: { _, _, _ in false })
        let router = AppRouter(broker: broker, threadTools: { method, _, _ in .success(.string(method)) })
        for tool in ["jira_write", "terminal", "browser", "memory_read", "spawn_thread"] {
            guard case .failure = await router.handle(method: tool, params: [:], threadId: id) else { return XCTFail(tool) }
        }
        guard case .success = await router.handle(method: "ekx_read", params: [:], threadId: id) else { return XCTFail("ekx_read") }
    }
}
