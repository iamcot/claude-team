import Foundation
import CryptoKit

/// OAuth 2.1 for a remote MCP server (MCP authorization spec): discovery through `.well-known` metadata,
/// Dynamic Client Registration, authorization code + PKCE (S256) in the user's browser with a loopback
/// redirect, refresh tokens. Read-only use of the server is up to the caller; this file only handles tokens.
public enum OAuthError: Error, LocalizedError, Equatable {
    case discoveryFailed(String)
    case registrationFailed(String)
    case authorizationDenied(String)
    case stateMismatch
    case tokenFailed(String)
    case refreshRejected(String)
    case loopback(String)
    case cancelled
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .discoveryFailed(let s): return "Could not find the sign-in endpoints of the server: \(s)"
        case .registrationFailed(let s): return "Could not register ClaudeTeam with the sign-in server: \(s)"
        case .authorizationDenied(let s): return "Sign-in was not completed: \(s)"
        case .stateMismatch: return "Sign-in answer did not match the request (state mismatch). Try again."
        case .tokenFailed(let s): return "Could not get a token: \(s)"
        case .refreshRejected(let s): return "Your sign-in expired: \(s)"
        case .loopback(let s): return "Could not receive the browser sign-in: \(s)"
        case .cancelled: return "Sign-in cancelled."
        case .timedOut: return "Sign-in timed out. Try again."
        }
    }
}

public struct OAuthServerMetadata: Codable, Equatable, Sendable {
    public var issuer: String?
    public var authorizationEndpoint: String
    public var tokenEndpoint: String
    public var registrationEndpoint: String?
    public var scopesSupported: [String]?
    /// How the token endpoint accepts client credentials (`none`, `client_secret_post`…).
    public var tokenAuthMethods: [String]?

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case registrationEndpoint = "registration_endpoint"
        case scopesSupported = "scopes_supported"
        case tokenAuthMethods = "token_endpoint_auth_methods_supported"
    }
}

public struct OAuthClientRegistration: Codable, Equatable, Sendable {
    public var clientId: String
    public var clientSecret: String?
    /// `client_secret_basic`, `client_secret_post` or `none`.
    public var authMethod: String
    public var redirectURI: String
    public var port: UInt16
}

public struct OAuthTokens: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var scope: String?

    /// Refresh a minute early so a request does not race the expiry.
    public func isExpired(now: Date = Date()) -> Bool {
        guard let e = expiresAt else { return false }
        return now.addingTimeInterval(60) >= e
    }
}

/// Everything kept between launches for one MCP server.
public struct OAuthState: Codable, Equatable, Sendable {
    public var serverURL: String
    /// RFC 8707 resource indicator sent with authorize/token requests (the protected resource's id).
    public var resource: String?
    public var scope: String?
    public var metadata: OAuthServerMetadata
    public var registration: OAuthClientRegistration?
    public var tokens: OAuthTokens?
    /// Address that answered MCP calls, when it is not `serverURL` itself (EKX: found at sign-in).
    public var endpoint: String?
}

/// Stores `OAuthState` in `~/.claudeteam/jira/auth.json` (folder 0700, file 0600).
/// Not the Keychain: the app is signed ad hoc, so every rebuild would make macOS ask again for the item.
public final class OAuthStateFile: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()

    public init(url: URL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".claudeteam/jira/auth.json")) {
        self.url = url
    }

    public func load() -> OAuthState? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(OAuthState.self, from: data)
    }

    public func save(_ state: OAuthState?) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        guard let state else { try? fm.removeItem(at: url); return }
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(state) else { return }
        // The folder is 0700, so the short moment before chmod does not expose the file.
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public enum PKCE {
    public static func verifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        return base64url(Data(bytes))
    }

    public static func challenge(_ verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum Form {
    private static let allowed: CharacterSet = {
        var s = CharacterSet.alphanumerics
        s.insert(charactersIn: "-._~")
        return s
    }()

    static func encode(_ pairs: [(String, String?)]) -> Data {
        let s = pairs.compactMap { k, v -> String? in
            guard let v else { return nil }
            return k.addingPercentEncoding(withAllowedCharacters: allowed)! + "=" + v.addingPercentEncoding(withAllowedCharacters: allowed)!
        }.joined(separator: "&")
        return Data(s.utf8)
    }
}

/// Network side of OAuth. `session` is injectable for tests.
public struct OAuthClient: Sendable {
    public let session: URLSession
    public var clientName = "ClaudeTeam"

    public init(session: URLSession = .shared) { self.session = session }

    // MARK: Discovery

    /// Parses `WWW-Authenticate: Bearer resource_metadata="…", scope="…"`.
    public static func bearerParams(_ header: String) -> [String: String] {
        var out: [String: String] = [:]
        guard let r = header.range(of: "bearer", options: [.caseInsensitive, .anchored]) else { return out }
        let rest = header[r.upperBound...]
        let pattern = #"([A-Za-z_]+)\s*=\s*(?:"([^"]*)"|([^\s,]+))"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return out }
        let s = String(rest)
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let k = Range(m.range(at: 1), in: s) else { continue }
            let v = Range(m.range(at: 2), in: s) ?? Range(m.range(at: 3), in: s)
            if let v { out[String(s[k]).lowercased()] = String(s[v]) }
        }
        return out
    }

    /// `https://host/a/b` + `oauth-authorization-server` → `https://host/.well-known/oauth-authorization-server/a/b`.
    static func wellKnown(_ base: URL, _ name: String) -> URL? {
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let path = c.path == "/" ? "" : c.path
        c.path = "/.well-known/\(name)\(path)"
        c.query = nil
        return c.url
    }

    static func origin(_ url: URL) -> URL? {
        var c = URLComponents()
        c.scheme = url.scheme
        c.host = url.host
        c.port = url.port
        return c.url
    }

    private func getJSON(_ url: URL) async -> JSONValue? {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return JSONValue.parse(data)
    }

    private func decodeMetadata(_ v: JSONValue) -> OAuthServerMetadata? {
        guard let data = try? JSONEncoder().encode(v) else { return nil }
        return try? JSONDecoder().decode(OAuthServerMetadata.self, from: data)
    }

    /// Finds the authorization server for an MCP server, following the MCP spec order:
    /// protected-resource metadata (from the 401 header or `.well-known`), then the authorization server's
    /// metadata (RFC 8414 / OpenID), then the server's own `.well-known/oauth-authorization-server`
    /// (older MCP servers), then the default `/authorize`, `/token`, `/register` paths.
    public func discover(serverURL: URL, wwwAuthenticate: String?) async throws -> OAuthState {
        let params = wwwAuthenticate.map(Self.bearerParams) ?? [:]
        var resource: String? = serverURL.absoluteString
        var scope = params["scope"]
        var authServers: [URL] = []

        var prmURLs: [URL] = []
        if let s = params["resource_metadata"], let u = URL(string: s) { prmURLs.append(u) }
        if let u = Self.wellKnown(serverURL, "oauth-protected-resource") { prmURLs.append(u) }
        if let o = Self.origin(serverURL), let u = Self.wellKnown(o, "oauth-protected-resource") { prmURLs.append(u) }
        for u in prmURLs {
            guard let prm = await getJSON(u) else { continue }
            if let r = prm["resource"]?.stringValue { resource = r }
            authServers = (prm["authorization_servers"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap { URL(string: $0) } }
            if scope == nil, let s = prm["scopes_supported"]?.arrayValue?.compactMap(\.stringValue), !s.isEmpty {
                scope = s.joined(separator: " ")
            }
            break
        }

        var candidates: [URL] = []
        for a in authServers {
            if let u = Self.wellKnown(a, "oauth-authorization-server") { candidates.append(u) }
            if let u = Self.wellKnown(a, "openid-configuration") { candidates.append(u) }
            candidates.append(a.appendingPathComponent(".well-known/openid-configuration"))
        }
        if let o = Self.origin(serverURL), let u = Self.wellKnown(o, "oauth-authorization-server") { candidates.append(u) }
        if let u = Self.wellKnown(serverURL, "oauth-authorization-server") { candidates.append(u) }

        for u in candidates {
            if let v = await getJSON(u), let m = decodeMetadata(v) {
                return OAuthState(serverURL: serverURL.absoluteString, resource: resource, scope: scope,
                                  metadata: m, registration: nil, tokens: nil)
            }
        }
        guard let o = (authServers.first ?? Self.origin(serverURL)) else {
            throw OAuthError.discoveryFailed("no metadata for \(serverURL.absoluteString)")
        }
        DiagLog.shared.log("oauth: no metadata found, using default endpoints of \(o.absoluteString)")
        let m = OAuthServerMetadata(issuer: o.absoluteString,
                                    authorizationEndpoint: o.appendingPathComponent("authorize").absoluteString,
                                    tokenEndpoint: o.appendingPathComponent("token").absoluteString,
                                    registrationEndpoint: o.appendingPathComponent("register").absoluteString,
                                    scopesSupported: nil)
        return OAuthState(serverURL: serverURL.absoluteString, resource: resource, scope: scope,
                          metadata: m, registration: nil, tokens: nil)
    }

    // MARK: Registration (RFC 7591)

    public func register(metadata: OAuthServerMetadata, redirectURI: String, port: UInt16, scope: String?,
                         authMethod: String = "none") async throws -> OAuthClientRegistration {
        guard let s = metadata.registrationEndpoint, let url = URL(string: s) else {
            throw OAuthError.registrationFailed("the server does not offer dynamic client registration")
        }
        var body: [String: JSONValue] = [
            "client_name": .string(clientName),
            "redirect_uris": [.string(redirectURI)],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": .string(authMethod),
            "application_type": "native",
        ]
        if let scope { body["scope"] = .string(scope) }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONEncoder().encode(JSONValue.object(body))
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code), let v = JSONValue.parse(data), let id = v["client_id"]?.stringValue else {
            throw OAuthError.registrationFailed("HTTP \(code) \(Self.snippet(data))")
        }
        let secret = v["client_secret"]?.stringValue
        let method = v["token_endpoint_auth_method"]?.stringValue ?? (secret == nil ? "none" : "client_secret_basic")
        return OAuthClientRegistration(clientId: id, clientSecret: secret, authMethod: method,
                                       redirectURI: redirectURI, port: port)
    }

    // MARK: Authorization

    public func authorizationURL(state: OAuthState, registration: OAuthClientRegistration,
                                 challenge: String, csrf: String) -> URL? {
        guard var c = URLComponents(string: state.metadata.authorizationEndpoint) else { return nil }
        var items = c.queryItems ?? []
        items += [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: registration.clientId),
            URLQueryItem(name: "redirect_uri", value: registration.redirectURI),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: csrf),
        ]
        if let s = state.scope { items.append(URLQueryItem(name: "scope", value: s)) }
        if let r = state.resource { items.append(URLQueryItem(name: "resource", value: r)) }
        c.queryItems = items
        // `+` in a query value is read as a space by many servers.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }

    public func exchange(code: String, verifier: String, state: OAuthState,
                         registration: OAuthClientRegistration) async throws -> OAuthTokens {
        try await tokenRequest(state: state, registration: registration, params: [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", registration.redirectURI),
            ("code_verifier", verifier),
            ("resource", state.resource),
        ], refresh: false, oldRefresh: nil)
    }

    public func refresh(state: OAuthState, registration: OAuthClientRegistration, refreshToken: String) async throws -> OAuthTokens {
        try await tokenRequest(state: state, registration: registration, params: [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("resource", state.resource),
        ], refresh: true, oldRefresh: refreshToken)
    }

    private func tokenRequest(state: OAuthState, registration: OAuthClientRegistration,
                              params: [(String, String?)], refresh: Bool, oldRefresh: String?) async throws -> OAuthTokens {
        guard let url = URL(string: state.metadata.tokenEndpoint) else { throw OAuthError.tokenFailed("bad token endpoint") }
        var params = params
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if registration.authMethod == "client_secret_basic", let secret = registration.clientSecret {
            let raw = "\(registration.clientId):\(secret)"
            req.setValue("Basic " + Data(raw.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        } else {
            params.append(("client_id", registration.clientId))
            if let secret = registration.clientSecret { params.append(("client_secret", secret)) }
        }
        req.httpBody = Form.encode(params)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let v = JSONValue.parse(data)
        guard (200..<300).contains(code), let access = v?["access_token"]?.stringValue else {
            let err = v?["error_description"]?.stringValue ?? v?["error"]?.stringValue ?? Self.snippet(data)
            if refresh && (400..<500).contains(code) { throw OAuthError.refreshRejected(err) }
            throw OAuthError.tokenFailed("HTTP \(code) \(err)")
        }
        let expires = v?["expires_in"]?.doubleValue ?? (v?["expires_in"]?.stringValue).flatMap(Double.init)
        return OAuthTokens(accessToken: access,
                           refreshToken: v?["refresh_token"]?.stringValue ?? oldRefresh,
                           expiresAt: expires.map { Date().addingTimeInterval($0) },
                           scope: v?["scope"]?.stringValue)
    }

    static func snippet(_ data: Data) -> String {
        String(String(decoding: data.prefix(300), as: UTF8.self).replacingOccurrences(of: "\n", with: " "))
    }
}
