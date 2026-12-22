import AppKit
import SwiftUI
import WebKit
import ClaudeTeamCore

/// Where Monaco's AMD build (`vs/`) is: inside the .app (Contents/Resources/Monaco/vs, copied by the build scripts),
/// or `Resources/Monaco/vs` of the source tree when running from `.build`.
enum MonacoAssets {
    static var directory: URL? {
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("Monaco/vs")) }
        // Development: walk up from the executable to the package root.
        var dir = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<6 {
            guard let d = dir else { break }
            candidates.append(d.appendingPathComponent("Resources/Monaco/vs"))
            dir = d.deletingLastPathComponent()
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("loader.js").path) }
    }
}

/// Serves ctmonaco://app/index.html (the page) and ctmonaco://app/vs/… (Monaco files). No network.
final class MonacoSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "ctmonaco"
    let vsDir: URL

    init(vsDir: URL) { self.vsDir = vsDir }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let path = url.path
        let data: Data?
        if path == "/" || path == "/index.html" {
            data = Data(MonacoPage.html.utf8)
        } else if path.hasPrefix("/vs/") {
            let rel = String(path.dropFirst(4))
            let file = vsDir.appendingPathComponent(rel).standardizedFileURL
            data = file.path.hasPrefix(vsDir.standardizedFileURL.path + "/") ? try? Data(contentsOf: file) : nil
        } else {
            data = nil
        }
        guard let data else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": Self.mime(path), "Content-Length": "\(data.count)"])!
        task.didReceive(resp)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    static func mime(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json"
        case "ttf": return "font/ttf"
        case "svg": return "image/svg+xml"
        default: return "application/octet-stream"
        }
    }
}

/// Settings of the code page, in UserDefaults (the sidebar reads `treeKey` with @AppStorage too).
enum CodePagePrefs {
    static let themeKey = "claudeteam.codeTheme"
    static let sideBySideKey = "claudeteam.codeDiffSideBySide"
    static let treeKey = "claudeteam.changesAsTree"
    static let themes: Set<String> = ["dracula", "system"]

    /// Query string for the page: theme (Dracula unless set), diff layout (one column unless set), changes view.
    static var query: String {
        let d = UserDefaults.standard
        let theme = d.string(forKey: themeKey).flatMap { themes.contains($0) ? $0 : nil } ?? "dracula"
        let tree = d.object(forKey: treeKey) as? Bool ?? true
        return "theme=\(theme)&sbs=\(d.bool(forKey: sideBySideKey) ? 1 : 0)&changes=\(tree ? "tree" : "list")"
    }
}

/// JS → Swift requests (`CodeBridge`), answered off the main thread (git can be slow).
final class CodeBridgeHandler: NSObject, WKScriptMessageHandlerWithReply {
    let bridge: CodeBridge

    init(bridge: CodeBridge) { self.bridge = bridge }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let op = body["op"] as? String else {
            return replyHandler(nil, "bad request")
        }
        let argsData = (try? JSONSerialization.data(withJSONObject: body["args"] ?? [:])) ?? Data("{}".utf8)
        let args = JSONValue.parse(argsData) ?? .object([:])
        let bridge = self.bridge
        // Breadcrumb "Copy Path": the pasteboard is the app's, not Core's.
        if op == "copy", let path = args["path"]?.stringValue {
            let text = args["absolute"]?.boolValue == true
                ? bridge.workspace.root.appendingPathComponent(path).path : path
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            return replyHandler(JSONValue.string(text).compactString(), nil)
        }
        // Documents and images get a tab of their own; false: the page opens the file itself.
        if op == "preview", let path = args["path"]?.stringValue {
            guard FilePreview.handles(path), let url = try? bridge.workspace.resolve(path),
                  FileManager.default.fileExists(atPath: url.path) else { return replyHandler("false", nil) }
            MainActor.assumeIsolated { AppModel.current?.showFile(url) }
            return replyHandler("true", nil)
        }
        // Page settings (theme, diff layout, tree or list) kept in UserDefaults so every panel opens the same way;
        // changesAsTree is shared with the sidebar's Changes section.
        if op == "pref", let key = args["key"]?.stringValue {
            let d = UserDefaults.standard
            switch (key, args["value"]) {
            case ("codeTheme", .some(.string(let v))) where CodePagePrefs.themes.contains(v): d.set(v, forKey: CodePagePrefs.themeKey)
            case ("diffSideBySide", .some(.bool(let v))): d.set(v, forKey: CodePagePrefs.sideBySideKey)
            case ("changesAsTree", .some(.bool(let v))): d.set(v, forKey: CodePagePrefs.treeKey)
            default: return replyHandler(nil, "unknown setting")
            }
            return replyHandler("true", nil)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = bridge.handle(op: op, args: args)
            DispatchQueue.main.async {
                switch result {
                case .success(let v): replyHandler(v.compactString(), nil)
                case .failure(let f): replyHandler(nil, f.description)
                }
            }
        }
    }
}

/// Monaco code panel for a folder (project or a thread's worktree): file tree, tabs, edit/save, diff with git.
struct MonacoView: NSViewRepresentable {
    let root: String
    /// Project folder the worktree forked from (diff base); nil for the project itself (diff against HEAD).
    let diffAgainst: String?
    let vsDir: URL
    /// Show the page's own file tree (thread worktrees); the project's files are already in the app sidebar.
    var showTree = true
    var openRequest: CodeOpenRequest? = nil
    /// Identifies this panel for ⌘W (`AppModel.closeTabNotification`).
    var target: CodeTarget? = nil

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        weak var web: WKWebView?
        var target: CodeTarget?
        private var observer: NSObjectProtocol?

        func listen() {
            observer = NotificationCenter.default.addObserver(forName: AppModel.closeTabNotification, object: nil,
                                                              queue: .main) { [weak self] note in
                guard let self, let t = self.target, note.object as? CodeTarget == t else { return }
                MainActor.assumeIsolated { self.closeActive() }
            }
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        /// Close the active editor tab; when no tab is open, close the Code tab itself.
        @MainActor func closeActive() {
            guard loaded, let web, let t = target else {
                if let t = target { AppModel.current?.closeCode(t) }
                return
            }
            web.evaluateJavaScript("window.closeActiveTab()") { result, _ in
                if (result as? Bool) != true {
                    MainActor.assumeIsolated { AppModel.current?.closeCode(t) }
                }
            }
        }
        var loaded = false
        var lastToken: UUID?
        var pending: (String, Bool, Int?)?

        func open(_ path: String, diff: Bool, line: Int? = nil) {
            guard loaded, let web else { pending = (path, diff, line); return }
            let arg = JSONValue.string(path).compactString()
            web.evaluateJavaScript("window.openPath(\(arg), \(diff), \(line.map(String.init) ?? "null"))", completionHandler: nil)
        }

        /// The page never navigates away: links in a Markdown preview open in the browser (http, https, mailto);
        /// anything else is cancelled (relative links are handled in the page).
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == MonacoSchemeHandler.scheme && navigationAction.navigationType != .linkActivated {
                return decisionHandler(.allow)
            }
            if ["http", "https", "mailto"].contains(scheme) { NSWorkspace.shared.open(url) }
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            if let next = pending { pending = nil; open(next.0, diff: next.1, line: next.2) }
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            completionHandler(alert.runModal() == .alertFirstButtonReturn)
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            let alert = NSAlert()
            alert.messageText = message
            alert.runModal()
            completionHandler()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(MonacoSchemeHandler(vsDir: vsDir), forURLScheme: MonacoSchemeHandler.scheme)
        config.userContentController.addScriptMessageHandler(
            CodeBridgeHandler(bridge: CodeBridge(root: root, diffAgainst: diffAgainst)), contentWorld: .page, name: "bridge")
        let web = WKWebView(frame: .zero, configuration: config)
        web.uiDelegate = context.coordinator
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        context.coordinator.target = target
        context.coordinator.listen()
        web.setValue(false, forKey: "drawsBackground")
        web.load(URLRequest(url: URL(string: "\(MonacoSchemeHandler.scheme)://app/index.html?tree=\(showTree ? 1 : 0)&\(CodePagePrefs.query)")!))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        guard let req = openRequest, req.token != context.coordinator.lastToken else { return }
        context.coordinator.lastToken = req.token
        context.coordinator.open(req.path, diff: req.diff, line: req.line)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeAllScriptMessageHandlers()
    }
}

/// Tab content: Monaco when its files are installed, otherwise how to install them.
struct CodePanel: View {
    let target: CodeTarget
    var openRequest: CodeOpenRequest? = nil

    var body: some View {
        if let vs = MonacoAssets.directory {
            MonacoView(root: target.root, diffAgainst: target.diffAgainst, vsDir: vs,
                       showTree: target.diffAgainst != nil, openRequest: openRequest, target: target)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").scaledFont(size: 28).foregroundStyle(.secondary)
                Text("Code editor not installed").scaledFont(size: 13, weight: .semibold)
                Text("Run scripts/fetch_monaco.sh in the ClaudeTeam folder, then rebuild with scripts/build-app.sh.")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
