import Foundation

/// Cookies of the Jira web site (SSO sign-in in the app's web view), only for avatars and other web-only
/// pictures. Kept in `~/.claudeteam/jira/web-cookies.json` (0600) and loaded into `HTTPCookieStorage.shared`
/// at launch, because session cookies are not kept by the system between launches.
public enum JiraWebSession {
    public static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claudeteam/jira/web-cookies.json")
    }

    /// Signed in to Jira's web site: Jira's `atlassian.xsrf.token` ends with `|lin` (logged in; `|lout` when
    /// anonymous, which also has a JSESSIONID), or a remember-me cookie is set.
    public static func hasSession(for url: URL) -> Bool {
        signedIn(HTTPCookieStorage.shared.cookies(for: url) ?? [])
    }

    public static func signedIn(_ cookies: [HTTPCookie]) -> Bool {
        if let x = cookies.first(where: { $0.name == "atlassian.xsrf.token" }) { return x.value.hasSuffix("|lin") }
        return cookies.contains { $0.name.lowercased().contains("seraph.rememberme") }
    }

    /// Saves the cookies of `host` (and its parent domains) and puts them in the shared storage.
    public static func store(_ cookies: [HTTPCookie], host: String) {
        let mine = cookies.filter { c in
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return host == d || host.hasSuffix("." + d)
        }
        for c in mine { HTTPCookieStorage.shared.setCookie(c) }
        let list: [[String: String]] = mine.map { c in
            var p: [String: String] = [:]
            for (k, v) in c.properties ?? [:] {
                if let d = v as? Date { p[k.rawValue] = String(d.timeIntervalSince1970) } else { p[k.rawValue] = "\(v)" }
            }
            return p
        }
        let dir = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    /// Loads the saved cookies into the shared storage (at launch).
    public static func restore() {
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([[String: String]].self, from: data) else { return }
        for p in list {
            var props: [HTTPCookiePropertyKey: Any] = [:]
            for (k, v) in p {
                let key = HTTPCookiePropertyKey(k)
                if key == .expires, let t = Double(v) { props[key] = Date(timeIntervalSince1970: t) } else { props[key] = v }
            }
            if let c = HTTPCookie(properties: props) { HTTPCookieStorage.shared.setCookie(c) }
        }
    }

    public static func clear(host: String) {
        for c in HTTPCookieStorage.shared.cookies ?? [] where host == c.domain || host.hasSuffix(c.domain) {
            HTTPCookieStorage.shared.deleteCookie(c)
        }
        try? FileManager.default.removeItem(at: file)
    }
}
