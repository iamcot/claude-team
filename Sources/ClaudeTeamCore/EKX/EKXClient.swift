import Foundation

public enum EKXError: Error, LocalizedError, Equatable {
    case notSignedIn
    case portBusy(UInt16)
    case noTool(String)
    case notReadTool(String)
    case notReadQuery

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Sign in to EKX first."
        case .portBusy(let p):
            return "Port \(p) is in use by another app, and the EKX sign-in needs it. Close that app and try again. "
                + "To see which app it is, run in Terminal: lsof -i :\(p)"
        case .noTool(let t): return "The EKX server has no \(t) tool."
        case .notReadTool(let t): return "\(t) is not a read tool of EKX. ekx_read only reads."
        case .notReadQuery: return "Only SPARQL SELECT and ASK queries are allowed."
        }
    }
}

/// Lets one caller in at a time: `MCPHTTPClient` is not made for parallel calls.
private actor Gate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
}

/// Answers a redirect with the redirect itself instead of following it.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The company knowledge graph (SAP EKX) through its MCP server, read-only. Same sign-in idea as `JiraClient`, but with
/// a client the user registered: fixed port and path for the browser's answer, tokens in the Keychain.
public actor EKXClient {
    public static let defaultServer = URL(string: "https://mcp.ekx.cloud.sap/")!
    public static let serverKey = "claudeteam.ekxServerURL"
    public static let defaultClientId = "69ea0e13-3554-4694-a75e-67e8263370aa"
    public static let callbackPort: UInt16 = 18766
    public static let callbackPath = "/mcp-callback"

    private let serverURL: URL
    private let clientId: String
    private let port: UInt16
    private let store: any EKXStateStore
    private let oauth: OAuthClient
    /// Suggestions have their own connection, so a slow search does not hold them up (and the other way round).
    private var main: MCPHTTPClient
    private var quick: MCPHTTPClient
    private let mainGate = Gate()
    private let quickGate = Gate()

    private var loaded = false
    private var state: OAuthState?
    private var refreshing: Task<OAuthTokens, Error>?
    private var toolDefs: [JSONValue]?

    public init(serverURL: URL = EKXClient.configuredServer(), clientId: String = EKXClient.defaultClientId,
                port: UInt16 = EKXClient.callbackPort, store: any EKXStateStore = EKXKeychainStore(),
                session: URLSession = .shared) {
        self.serverURL = serverURL
        self.clientId = clientId
        self.port = port
        self.store = store
        oauth = OAuthClient(session: session)
        main = MCPHTTPClient(url: serverURL, session: session)
        quick = MCPHTTPClient(url: serverURL, session: session)
    }

    /// `UserDefaults` `claudeteam.ekxServerURL` overrides the default server.
    public static func configuredServer() -> URL {
        UserDefaults.standard.string(forKey: serverKey).flatMap { $0.isEmpty ? nil : URL(string: $0) } ?? defaultServer
    }

    public nonisolated var server: URL { serverURL }

    public var hasToken: Bool { current()?.tokens != nil }

    /// The Keychain is read on first use, not at launch.
    private func current() -> OAuthState? {
        if !loaded {
            loaded = true
            let saved = store.load()
            state = saved?.serverURL == serverURL.absoluteString ? saved : nil
            if let u = state?.endpoint.flatMap({ URL(string: $0) }) { connect(to: u) }
        }
        return state
    }

    private func keep(_ s: OAuthState?) {
        loaded = true
        state = s
        do { try store.save(s) } catch { DiagLog.shared.log("ekx: \(error.localizedDescription)") }
    }

    private func connect(to url: URL) {
        guard url != main.url else { return }
        main = MCPHTTPClient(url: url, session: oauth.session)
        quick = MCPHTTPClient(url: url, session: oauth.session)
    }

    /// Addresses the MCP endpoint may have: the one given, and `/mcp` when only a host was given.
    static func endpoints(for server: URL) -> [URL] {
        ["", "/"].contains(server.path) ? [server, server.appendingPathComponent("mcp")] : [server]
    }

    // MARK: Sign-in

    /// Opens the browser (through `openBrowser`) and waits for its answer on the fixed port. Uses the client that worked
    /// last time, else the app's registered one; if the server does not accept it, the app registers itself.
    public func signIn(openBrowser: @escaping @Sendable (URL) -> Void) async throws {
        var challenge: String?
        var asked = serverURL
        for url in Self.endpoints(for: serverURL) {
            do {
                try await MCPHTTPClient(url: url, session: oauth.session).initialize(token: nil)
            } catch MCPHTTPError.unauthorized(let h) {
                challenge = h
                asked = url
                break
            } catch let e as MCPHTTPError {
                if case .network = e { throw e }
                DiagLog.shared.log("ekx: \(url.absoluteString) without a token: \(e.localizedDescription)")
            }
        }
        var next = try await oauth.discover(serverURL: asked, wwwAuthenticate: challenge)
        next.serverURL = serverURL.absoluteString

        let redirect = "http://localhost:\(port)\(Self.callbackPath)"
        let given = OAuthClientRegistration(clientId: clientId, clientSecret: nil, authMethod: "none", redirectURI: redirect, port: port)
        var candidates = [given]
        if let old = current(), old.metadata.authorizationEndpoint == next.metadata.authorizationEndpoint,
           let reg = old.registration, reg.redirectURI == redirect, reg != given {
            candidates.insert(reg, at: 0)
        }

        for reg in candidates {
            next.registration = reg
            guard await accepts(next, reg) else {
                DiagLog.shared.log("ekx: the server does not accept client \(reg.clientId)")
                continue
            }
            do {
                return try await finishSignIn(next, reg, openBrowser)
            } catch OAuthError.tokenFailed(let why) {
                DiagLog.shared.log("ekx: client \(reg.clientId) got no token: \(why)")
            }
        }

        let methods = next.metadata.tokenAuthMethods ?? ["none"]
        let reg = try await oauth.register(metadata: next.metadata, redirectURI: redirect, port: port, scope: next.scope,
                                           authMethod: methods.contains("none") ? "none" : methods.first ?? "none")
        next.registration = reg
        try await finishSignIn(next, reg, openBrowser)
    }

    /// Asks the sign-in page once without the browser: a server that does not know the client answers 4xx there, which
    /// the user would otherwise see as an error page while the app waits for nothing.
    private func accepts(_ s: OAuthState, _ reg: OAuthClientRegistration) async -> Bool {
        guard let url = oauth.authorizationURL(state: s, registration: reg, challenge: PKCE.challenge(PKCE.verifier()),
                                               csrf: PKCE.verifier()) else { return false }
        guard let (_, resp) = try? await oauth.session.data(for: URLRequest(url: url, timeoutInterval: 20), delegate: NoRedirect()),
              let code = (resp as? HTTPURLResponse)?.statusCode else { return true }
        return !(400..<500).contains(code)
    }

    private func finishSignIn(_ s: OAuthState, _ reg: OAuthClientRegistration,
                              _ openBrowser: @Sendable (URL) -> Void) async throws {
        let listener: LoopbackServer
        do {
            listener = try LoopbackServer(port: port, path: Self.callbackPath, service: "EKX")
        } catch {
            throw EKXError.portBusy(port)
        }
        defer { listener.stop() }
        let verifier = PKCE.verifier()
        let csrf = PKCE.verifier()
        guard let url = oauth.authorizationURL(state: s, registration: reg, challenge: PKCE.challenge(verifier), csrf: csrf) else {
            throw OAuthError.discoveryFailed("bad authorization endpoint")
        }
        openBrowser(url)
        let query = try await listener.waitForCallback()
        // Checked before anything else in the answer: another page could call this port too.
        guard query["state"] == csrf else { throw OAuthError.stateMismatch }
        if let e = query["error"] { throw OAuthError.authorizationDenied(query["error_description"] ?? e) }
        guard let code = query["code"], !code.isEmpty else { throw OAuthError.authorizationDenied("no code returned") }
        var done = s
        let tokens = try await oauth.exchange(code: code, verifier: verifier, state: s, registration: reg)
        done.tokens = tokens
        if let url = await findEndpoint(s, token: tokens.accessToken) {
            done.endpoint = url.absoluteString
            connect(to: url)
        }
        keep(done)
        toolDefs = nil
        DiagLog.shared.log("ekx: signed in")
    }

    /// The first address that answers MCP with this token. The server's metadata may name it (`resource`); only an
    /// address on the same host is tried, so the token goes nowhere else.
    private func findEndpoint(_ s: OAuthState, token: String) async -> URL? {
        var urls = Self.endpoints(for: serverURL)
        if let r = s.resource.flatMap({ URL(string: $0) }), r.scheme == serverURL.scheme, r.host == serverURL.host,
           r.port == serverURL.port, !urls.contains(r) {
            urls.append(r)
        }
        guard urls.count > 1 else { return nil }
        for url in urls {
            do {
                try await MCPHTTPClient(url: url, session: oauth.session).initialize(token: token)
                return url
            } catch {
                DiagLog.shared.log("ekx: \(url.absoluteString) does not answer MCP: \(error.localizedDescription)")
            }
        }
        return nil
    }

    /// Forgets the tokens. The client registration stays, so the next sign-in is shorter.
    public func signOut() {
        guard var s = current() else { return }
        s.tokens = nil
        keep(s)
        toolDefs = nil
    }

    /// A token to use now. `rejected`: the one the server just answered 401 to.
    private func validToken(rejected: String? = nil) async throws -> String {
        guard let s = current(), let t = s.tokens else { throw EKXError.notSignedIn }
        if t.accessToken != rejected, !t.isExpired() { return t.accessToken }
        // One refresh for all callers: servers replace the refresh token, so a second one would be refused.
        if let r = refreshing { return try await r.value.accessToken }
        guard let reg = s.registration, let rt = t.refreshToken else {
            signOut()
            throw EKXError.notSignedIn
        }
        let task = Task { [oauth] in try await oauth.refresh(state: s, registration: reg, refreshToken: rt) }
        refreshing = task
        defer { refreshing = nil }
        do {
            let fresh = try await task.value
            // Signed out while waiting: do not bring the tokens back.
            guard state?.tokens == t else { throw EKXError.notSignedIn }
            var n = s
            n.tokens = fresh
            keep(n)
            return fresh.accessToken
        } catch OAuthError.refreshRejected(let why) {
            DiagLog.shared.log("ekx: refresh rejected: \(why)")
            if state?.tokens == t { signOut() }
            throw EKXError.notSignedIn
        }
    }

    /// Runs `body` with a token, one call at a time per connection; on 401 refreshes once and tries again.
    private func withToken<T: Sendable>(quick useQuick: Bool = false,
                                        _ body: (MCPHTTPClient, String) async throws -> T) async throws -> T {
        _ = current()  // the saved sign-in may name another address, which replaces the connections
        let mcp = useQuick ? quick : main
        let gate = useQuick ? quickGate : mainGate
        await gate.enter()
        do {
            let r = try await attempt(mcp, body)
            await gate.leave()
            return r
        } catch {
            await gate.leave()
            throw error
        }
    }

    private func attempt<T: Sendable>(_ mcp: MCPHTTPClient, _ body: (MCPHTTPClient, String) async throws -> T) async throws -> T {
        let token = try await validToken()
        do {
            return try await body(mcp, token)
        } catch MCPHTTPError.unauthorized {
            mcp.reset()
            let fresh = try await validToken(rejected: token)
            do {
                return try await body(mcp, fresh)
            } catch MCPHTTPError.unauthorized {
                signOut()
                throw EKXError.notSignedIn
            }
        }
    }

    // MARK: Window

    public func search(_ query: String, type: String? = nil, start: Int = 0, hits: Int = 20) async throws -> EKXSearchPage {
        var args: [([String], JSONValue)] = [
            (["query"], .string(query)),
            (["hits"], .number(Double(hits))),
            (["start"], .number(Double(start))),
        ]
        if let type { args.append((["fq"], .string(Self.typeFilter(type)))) }
        return EKXParser.page(try await call("search_ekx", args))
    }

    /// `type:"Instance"`; quotes in the value are dropped so it stays one value.
    static func typeFilter(_ type: String) -> String {
        "type:\"" + type.filter { $0 != "\"" && $0 != "\\" } + "\""
    }

    public func suggest(_ term: String) async throws -> [String] {
        EKXParser.suggestions(try await call("suggest_ekx", [
            (["partial_term", "partial", "term", "query", "prefix", "q", "text"], .string(term)),
        ], quick: true))
    }

    /// True when the server says it reaches EKX.
    public func health() async throws -> Bool {
        let r = try await call("ekx_health_check", [], quick: true)
        guard var v = MCPHTTPClient.json(of: r) else { return false }
        if let inner = v["result"], inner.objectValue != nil { v = inner }
        return v["status"]?.stringValue == "ok" && v["ekx_reachable"]?.boolValue != false
    }

    /// Everything the server says about itself (instructions, tools, resources, prompts), to look at or to copy.
    public func serverInfo() async throws -> String {
        try await withToken { mcp, token in
            var o: [String: JSONValue] = ["tools": .array(try await self.tools(mcp, token))]
            if mcp.instructions == nil { try await mcp.initialize(token: token) }
            o["instructions"] = mcp.instructions.map { .string($0) } ?? .null
            for m in ["resources/list", "prompts/list"] {
                if let r = try? await mcp.request(m, params: nil, token: token) { o[m] = r }
            }
            return JSONValue.object(o).compactString()
        }
    }

    // MARK: Threads (ekx_read)

    public static let readToolNames: Set<String> = ["search_ekx", "suggest_ekx", "execute_sparql", "ekx_health_check"]

    /// The known read tools, and later ones the server itself marks as read-only.
    public static func isReadTool(_ name: String, annotations: JSONValue? = nil) -> Bool {
        if annotations?["readOnlyHint"]?.boolValue == false || annotations?["destructiveHint"]?.boolValue == true { return false }
        return readToolNames.contains(name) || annotations?["readOnlyHint"]?.boolValue == true
    }

    /// SELECT or ASK after any PREFIX, BASE and comment lines.
    public static func isReadQuery(_ sparql: String) -> Bool {
        sparql.range(of: #"^(\s+|#[^\n]*(\n|$)|PREFIX\s+[^\s<]*\s*<[^>]*>|BASE\s*<[^>]*>)*(SELECT|ASK)\b"#,
                     options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The server's instructions and read tools with their arguments, for a thread that asks what it can call.
    public func readTools() async throws -> JSONValue {
        try await withToken { mcp, token in
            let list = try await self.tools(mcp, token).compactMap { t -> JSONValue? in
                guard let name = t["name"]?.stringValue, Self.isReadTool(name, annotations: t["annotations"]) else { return nil }
                var o: [String: JSONValue] = ["name": .string(name)]
                if let d = t["description"]?.stringValue { o["description"] = .string(String(d.prefix(1500))) }
                if let props = t["inputSchema"]?["properties"] { o["arguments"] = props }
                if let req = t["inputSchema"]?["required"] { o["required"] = req }
                return .object(o)
            }
            return ["instructions": mcp.instructions.map { .string($0) } ?? .null, "tools": .array(list)]
        }
    }

    public func callReadTool(_ tool: String, arguments: JSONValue) async throws -> String {
        let result = try await withToken { mcp, token -> JSONValue in
            guard let def = try await self.tools(mcp, token).first(where: { $0["name"]?.stringValue == tool }) else {
                throw EKXError.noTool(tool)
            }
            guard Self.isReadTool(tool, annotations: def["annotations"]) else { throw EKXError.notReadTool(tool) }
            if tool == "execute_sparql" {
                let q = (arguments.objectValue ?? [:]).values.compactMap(\.stringValue)
                guard q.contains(where: Self.isReadQuery) else { throw EKXError.notReadQuery }
            }
            let props = def["inputSchema"]?["properties"]
            var out: [String: JSONValue] = [:]
            for (k, v) in arguments.objectValue ?? [:] { out[k] = Self.fit(v, props?[k]) }
            return try await mcp.callTool(tool, arguments: .object(out), token: token)
        }
        return MCPHTTPClient.text(of: result) ?? MCPHTTPClient.json(of: result)?.compactString() ?? result.compactString()
    }

    // MARK: Calls

    private static func fit(_ v: JSONValue, _ schema: JSONValue?) -> JSONValue {
        JiraClient.clamp(JiraClient.coerce(v, to: JiraClient.type(of: schema)), to: schema)
    }

    /// Each argument gives the names it may have in the tool's schema; the first one the schema knows is used. A tool
    /// with a single required argument gets the first value there, whatever its name is.
    private func call(_ tool: String, _ args: [([String], JSONValue)], quick: Bool = false) async throws -> JSONValue {
        try await withToken(quick: quick) { mcp, token in
            guard let def = try await self.tools(mcp, token).first(where: { $0["name"]?.stringValue == tool }) else {
                throw EKXError.noTool(tool)
            }
            let schema = def["inputSchema"]
            let props = schema?["properties"]
            let required = schema?["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
            var out: [String: JSONValue] = [:]
            for (i, (names, value)) in args.enumerated() {
                let name = names.first { props?[$0] != nil } ?? (i == 0 ? (required.count == 1 ? required[0] : names[0]) : nil)
                if let name { out[name] = Self.fit(value, props?[name]) }
            }
            return try await mcp.callTool(tool, arguments: .object(out), token: token)
        }
    }

    /// The server's tool definitions, read once per sign-in.
    private func tools(_ mcp: MCPHTTPClient, _ token: String) async throws -> [JSONValue] {
        if let toolDefs { return toolDefs }
        let list = try await mcp.request("tools/list", params: nil, token: token)["tools"]?.arrayValue ?? []
        toolDefs = list
        return list
    }
}
