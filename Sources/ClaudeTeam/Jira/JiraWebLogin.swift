import AppKit
import WebKit
import ClaudeTeamCore

extension Notification.Name {
    /// The Jira web session changed (signed in or out): avatars load again.
    static let jiraWebSession = Notification.Name("claudeteam.jiraWebSession")
}

/// Window with Jira's web site for the company SSO sign-in. Once Jira's session cookie is there, the cookies are
/// saved (`JiraWebSession`) and the window closes. Only used for pictures (avatars); data still comes from MCP.
@MainActor
final class JiraWebLogin: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private static var current: JiraWebLogin?

    private let base: URL
    private let window: NSWindow
    private let web: WKWebView
    private let done: (Bool) -> Void
    private var finished = false

    static func open(base: URL, done: @escaping (Bool) -> Void) {
        if let c = current { c.window.makeKeyAndOrderFront(nil); return }
        let login = JiraWebLogin(base: base, done: done)
        current = login
        login.window.center()
        login.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        login.web.load(URLRequest(url: base.appendingPathComponent("secure/Dashboard.jspa")))
    }

    private init(base: URL, done: @escaping (Bool) -> Void) {
        self.base = base
        self.done = done
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: WKWebViewConfiguration())
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Sign in to Jira"
        window.contentView = web
        window.isReleasedWhenClosed = false
        window.delegate = self
        web.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        check()
    }

    /// Signed in when the page is back on Jira (not a login or SSO page) and Jira's session cookie is set.
    private func check() {
        guard !finished, let url = web.url, url.host == base.host,
              !url.path.lowercased().contains("login") else { return }
        let host = base.host ?? ""
        web.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            MainActor.assumeIsolated {
                guard !self.finished else { return }
                JiraWebSession.store(cookies, host: host)
                guard JiraWebSession.hasSession(for: self.base) else { return }
                self.finished = true
                DiagLog.shared.log("jira web: signed in")
                self.window.close()
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        done(finished)
        if finished { NotificationCenter.default.post(name: .jiraWebSession, object: nil) }
        Self.current = nil
    }
}
