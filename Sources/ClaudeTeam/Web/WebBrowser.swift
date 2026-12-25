import SwiftUI
import WebKit
import AppKit

/// One browser tab: a WKWebView plus the bits the toolbar shows.
@MainActor
final class WebTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let web: WKWebView
    @Published var title = "New tab"
    @Published var urlText = ""
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var loading = false
    var onChange: (() -> Void)?
    var onNewTab: ((URLRequest) -> Void)?
    private var obs: [NSKeyValueObservation] = []

    init(url: String) {
        let config = WKWebViewConfiguration()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")   // needed for the inspector to open
        config.websiteDataStore = .default()      // cookies and logins stay between launches
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        // No password autofill: mark every form and field autocomplete="off" (also for pages built later).
        let js = """
        (function(){function f(r){r.querySelectorAll('form,input,textarea').forEach(function(e){e.setAttribute('autocomplete','off')})}
        f(document);new MutationObserver(function(){f(document)}).observe(document,{childList:true,subtree:true})})();
        """
        config.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        // Keeps the last console messages and JS errors for the `browser` MCP tool (action console).
        let logJS = """
        (function(){if(window.__ct)return;var L=window.__ct=[];function add(t,a){try{L.push({type:t,text:Array.prototype.map.call(a,function(x){try{return typeof x==='string'?x:JSON.stringify(x)}catch(e){return String(x)}}).join(' ')});if(L.length>200)L.shift()}catch(e){}}
        ['log','info','warn','error','debug'].forEach(function(k){var o=console[k];console[k]=function(){add(k,arguments);return o.apply(console,arguments)}});
        window.addEventListener('error',function(e){add('error',[e.message+' ('+(e.filename||'')+':'+(e.lineno||0)+')'])});
        window.addEventListener('unhandledrejection',function(e){add('error',['Unhandled rejection: '+(e.reason&&e.reason.message||e.reason)])})})();
        """
        config.userContentController.addUserScript(WKUserScript(source: logJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.isInspectable = true                  // right-click → Inspect Element (console, network, styles)
        web.allowsBackForwardNavigationGestures = true
        web.navigationDelegate = self
        web.uiDelegate = self
        urlText = url
        obs = [
            web.observe(\.title) { [weak self] w, _ in MainActor.assumeIsolated { self?.title = (w.title?.isEmpty == false ? w.title! : self?.urlText ?? "") } },
            web.observe(\.url) { [weak self] w, _ in MainActor.assumeIsolated {
                if let u = w.url?.absoluteString { self?.urlText = u; self?.onChange?() } } },
            web.observe(\.canGoBack) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoBack = w.canGoBack } },
            web.observe(\.canGoForward) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoForward = w.canGoForward } },
            web.observe(\.isLoading) { [weak self] w, _ in MainActor.assumeIsolated { self?.loading = w.isLoading } },
        ]
        if !url.isEmpty { go(url) }
    }

    /// Accepts "localhost:3000", "example.com", a full URL, or a search phrase.
    static func resolve(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if t.contains("://") || t.hasPrefix("file:") || t.hasPrefix("about:") { return URL(string: t) }
        let looksLikeHost = !t.contains(" ") && (t.contains(".") || t.hasPrefix("localhost") || t.contains(":"))
        if looksLikeHost {
            let local = t.hasPrefix("localhost") || t.hasPrefix("127.") || t.hasPrefix("0.0.0.0") || t.hasPrefix("192.168.")
            return URL(string: (local ? "http://" : "https://") + t)
        }
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: t)]
        return c.url
    }

    func go(_ text: String) {
        guard let u = Self.resolve(text) else { return }
        web.load(URLRequest(url: u))
    }

    func reload() { _ = web.reload() }

    /// Tells the page its window size changed (see `WebHostView`), now and again once it has settled.
    func fireResize() {
        let js = "window.dispatchEvent(new Event('resize'))"
        for delay in [0.05, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.web.evaluateJavaScript(js, completionHandler: nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView.bounds.height > 50 { fireResize() }
    }
    func stopOrReload() {
        if loading { web.stopLoading() } else { _ = web.reload() }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        onNewTab?(navigationAction.request)    // target=_blank and window.open open a new tab
        return nil
    }

    /// Basic / digest sign-in: ask for a user and password. Kept for this app run only; "Clear" below removes it.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let m = challenge.protectionSpace.authenticationMethod
        guard m == NSURLAuthenticationMethodHTTPBasic || m == NSURLAuthenticationMethodHTTPDigest else {
            completionHandler(.performDefaultHandling, nil); return
        }
        let a = NSAlert()
        a.messageText = "Sign in to \(challenge.protectionSpace.host)"
        a.informativeText = challenge.protectionSpace.realm ?? ""
        let user = NSTextField(frame: NSRect(x: 0, y: 30, width: 240, height: 24)); user.placeholderString = "User"
        let pass = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24)); pass.placeholderString = "Password"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 56)); box.addSubview(user); box.addSubview(pass)
        a.accessoryView = box
        a.addButton(withTitle: "Sign in"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = user
        if a.runModal() == .alertFirstButtonReturn {
            completionHandler(.useCredential, URLCredential(user: user.stringValue, password: pass.stringValue, persistence: .forSession))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// Forget saved sign-ins (basic auth) and, if `all`, also cookies, cache and local storage.
    static func clearData(all: Bool, then done: @escaping @MainActor @Sendable () -> Void) {
        let storage = URLCredentialStorage.shared
        for (space, creds) in storage.allCredentials { for (_, c) in creds { storage.remove(c, for: space) } }
        let types = all ? WKWebsiteDataStore.allWebsiteDataTypes()
                        : [WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache]
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast, completionHandler: done)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK"); a.runModal(); completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }
}

/// All browser tabs. Tabs live here (not in the window), so closing the window does not lose the page.
/// Open URLs are remembered between launches.
@MainActor
final class WebBrowserStore: ObservableObject {
    private static let urlsKey = "claudeteam.web.urls"
    private static let selectedKey = "claudeteam.web.selected"
    @Published var tabs: [WebTab] = []
    @Published var selected: UUID?

    var current: WebTab? { tabs.first { $0.id == selected } ?? tabs.first }

    init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.urlsKey) ?? []
        for u in saved { add(u, select: false) }
        if tabs.isEmpty { add("", select: false) }
        let i = UserDefaults.standard.integer(forKey: Self.selectedKey)
        selected = tabs[min(max(i, 0), tabs.count - 1)].id
    }

    @discardableResult
    func add(_ url: String, select: Bool = true) -> WebTab {
        let t = WebTab(url: url)
        t.onChange = { [weak self] in self?.persist() }
        t.onNewTab = { [weak self] req in self?.add(req.url?.absoluteString ?? "") }
        tabs.append(t)
        if select { selected = t.id }
        persist()
        return t
    }

    func close(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: i)
        if tabs.isEmpty { add("") }
        else if selected == id { selected = tabs[min(i, tabs.count - 1)].id }
        persist()
    }

    func persist() {
        UserDefaults.standard.set(tabs.map(\.urlText).filter { !$0.isEmpty }, forKey: Self.urlsKey)
        UserDefaults.standard.set(tabs.firstIndex { $0.id == selected } ?? 0, forKey: Self.selectedKey)
    }
}

/// Holds the WKWebView and tells the page when its size changed. A page that was loaded while the view was still
/// 0 pt high (tabs restored at launch, or a window that was resized) otherwise keeps its first layout: tables that
/// size themselves to the window (some UI frameworks) then show only 3 rows. A `resize` event makes them measure again.
private final class WebHostView: NSView {
    weak var tab: WebTab?
    private var last: NSSize = .zero
    override func layout() {
        super.layout()
        guard bounds.size != last, bounds.width > 50, bounds.height > 50 else { return }
        last = bounds.size
        tab?.fireResize()
    }
}

private struct WebViewHost: NSViewRepresentable {
    let tab: WebTab
    func makeNSView(context: Context) -> NSView {
        let v = WebHostView(); v.tab = tab; embed(tab.web, in: v); return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        if tab.web.superview !== v {
            v.subviews.forEach { $0.removeFromSuperview() }
            embed(tab.web, in: v)
        }
    }
    private func embed(_ w: WKWebView, in v: NSView) {
        w.removeFromSuperview()
        w.frame = v.bounds
        w.autoresizingMask = [.width, .height]
        v.addSubview(w)
    }
}

/// The web window: tabs, back / forward / reload, address bar, and the Web Inspector (right-click → Inspect Element,
/// or the wrench button).
struct WebPanel: View {
    @ObservedObject var store: WebBrowserStore

    var body: some View {
        VStack(spacing: 0) {
            tabStrip
            if let tab = store.current { WebToolbar(tab: tab, store: store).id(tab.id) }
            Divider()
            if let tab = store.current {
                WebViewHost(tab: tab).id(tab.id)
            }
        }
    }

    private var tabStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(store.tabs) { t in WebTabChip(tab: t, store: store) }
                Button { store.add("") } label: { Image(systemName: "plus").frame(width: 24, height: 24) }
                    .buttonStyle(.plain).help("New tab")
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
        }
        .scrollIndicators(.hidden)
    }
}

private struct WebTabChip: View {
    @ObservedObject var tab: WebTab
    @ObservedObject var store: WebBrowserStore
    var body: some View {
        let on = store.selected == tab.id
        HStack(spacing: 6) {
            if tab.loading { ProgressView().controlSize(.mini) }
            Text(tab.title).font(.system(size: 11)).lineLimit(1).frame(maxWidth: 140, alignment: .leading)
            Button { store.close(tab.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(.plain).help("Close tab")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(on ? 0.14 : 0.05)))
        .contentShape(Rectangle())
        .onTapGesture { store.selected = tab.id; store.persist() }
    }
}

private struct WebToolbar: View {
    @ObservedObject var tab: WebTab
    @ObservedObject var store: WebBrowserStore
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button { tab.web.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!tab.canGoBack).help("Back")
            Button { tab.web.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!tab.canGoForward).help("Forward")
            Button { tab.stopOrReload() } label: { Image(systemName: tab.loading ? "xmark" : "arrow.clockwise") }
                .help(tab.loading ? "Stop" : "Reload")
                .keyboardShortcut("r", modifiers: .command)
            TextField("Search or enter address (localhost:3000)", text: $text)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { tab.go(text) }
            Button { openInspector() } label: { Image(systemName: "wrench.and.screwdriver") }
                .help("Open Web Inspector (console, network, elements)")
            Menu {
                Button("Zoom in") { tab.web.pageZoom = min(3, tab.web.pageZoom + 0.1) }.keyboardShortcut("=", modifiers: .command)
                Button("Zoom out") { tab.web.pageZoom = max(0.3, tab.web.pageZoom - 0.1) }.keyboardShortcut("-", modifiers: .command)
                Button("Actual size") { tab.web.pageZoom = 1 }.keyboardShortcut("0", modifiers: .command)
            } label: { Image(systemName: "plus.magnifyingglass") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Zoom (⌘+ ⌘- ⌘0). Zoom out to see more of a wide page.")
            Menu {
                Button("Forget basic-auth sign-ins") { WebTab.clearData(all: false) { tab.reload() } }
                Button("Clear cookies, cache and sign-ins") { WebTab.clearData(all: true) { tab.reload() } }
            } label: { Image(systemName: "trash") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Clear sign-ins and site data")
            Button {
                if let u = tab.web.url { NSWorkspace.shared.open(u) }
            } label: { Image(systemName: "safari") }.help("Open in your default browser")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .onAppear { text = tab.urlText }
        .onChange(of: tab.urlText) { _, v in if !focused { text = v } }
    }

    /// Shows the Web Inspector. WebKit has no public call for it, so this uses the same private hook Safari-based apps
    /// use; if it is missing, right-click the page and choose Inspect Element.
    private func openInspector() {
        let sel = NSSelectorFromString("_inspector")
        if tab.web.responds(to: sel), let insp = tab.web.perform(sel)?.takeUnretainedValue() as? NSObject {
            let show = NSSelectorFromString("show")
            if insp.responds(to: show) { _ = insp.perform(show); return }
        }
        let a = NSAlert()
        a.messageText = "Could not open the Web Inspector from here"
        a.informativeText = "Right-click the page and choose Inspect Element instead."
        a.runModal()
    }
}
