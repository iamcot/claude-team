import AppKit
import Combine
import Foundation
import ClaudeTeamCore

/// State of the wiki window: the connection of the user's Claude Code to the wiki, search, recent searches. Read-only.
@MainActor
final class WikiStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case failed(String)
    }

    /// Ask: a conversation with Claude over the wiki. Search: the plain result list.
    enum Mode: String { case ask, search }

    static var historyKey: String { key("history") }

    /// Settings of the wiki are kept per server name.
    static func key(_ what: String) -> String { "claudeteam.\(WikiConfig.current.name).\(what)" }

    @Published private(set) var server = WikiConfig.current

    @Published var mode: Mode = .ask
    /// nil until the first check is done.
    @Published private(set) var status: WikiCLI.Status?
    @Published private(set) var checking = false
    @Published private(set) var signingIn = false
    @Published private(set) var signInError: String?
    /// The sign-in page, for when no browser opened. In memory only: it holds one-time values.
    @Published private(set) var signInPage: URL?

    @Published private(set) var phase: Phase = .idle
    @Published var query = ""
    @Published private(set) var items: [WikiItem] = []
    @Published private(set) var canLoadMore = false
    /// Server answer that could not be read as a list.
    @Published private(set) var unreadable: String?
    /// The search the list belongs to; nil before the first one.
    @Published private(set) var searched: String?
    @Published var selected: WikiItem?
    /// Newest first, kept on this Mac.
    @Published private(set) var history = UserDefaults.standard.stringArray(forKey: WikiStore.historyKey) ?? []

    /// Set by the app: path of `claude` (nil = not found).
    var claudePath: () -> String? = { nil }
    /// The wiki was signed in again: running conversations have to start over to get its tools.
    var onSignedIn: () -> Void = {}
    /// Another wiki was set in Settings.
    var onServerChange: () -> Void = {}

    private var lastRaw: String?
    private var nextOffset = 0
    private var task: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?

    var hasRaw: Bool { lastRaw != nil }

    /// Folder wiki sessions and commands run in: empty, so no project files or notes come along.
    static func folder() -> String {
        let name = WikiConfig.current.name
        let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claudeteam/\(name.isEmpty ? "wiki" : name)", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return f.path
    }

    private var cli: WikiCLI? { claudePath().map { WikiCLI(claudePath: $0, folder: Self.folder()) } }
    private static let noClaude = "The claude command was not found. Set its path in Settings."

    // MARK: Connection

    /// Settings ▸ Wiki ▸ Save.
    func setServer(name: String, url: String) {
        let new = WikiConfig(name: name, url: url)
        guard new != server else { return start() }
        let other = new.name != server.name
        stop()
        endSignIn()
        signInError = nil
        new.save()
        server = new
        if other {
            clearResults()
            phase = .idle
            query = ""
            history = UserDefaults.standard.stringArray(forKey: Self.historyKey) ?? []
            onServerChange()
        }
        status = nil
        start()
    }

    /// Claude Code already knows the server: its address does not have to be typed.
    private func learn(_ url: String) {
        guard server.url.isEmpty else { return }
        server.url = url
        server.save()
    }

    /// Window opened.
    func start() {
        guard !signingIn else { return }
        Task { await check() }
    }

    @discardableResult
    func check() async -> WikiCLI.Status {
        guard let cli else { status = .failed(Self.noClaude); return .failed(Self.noClaude) }
        checking = true
        let asked = server
        let (s, found) = await cli.status()
        checking = false
        // Changed in Settings meanwhile: that check gives the answer.
        guard asked.name == server.name else { return status ?? s }
        if let found { learn(found) }
        if case .failed(let why) = s { DiagLog.shared.log("wiki: status failed: \(why)") }
        status = s
        return s
    }

    /// A session found the wiki without its sign-in.
    func lost(_ e: WikiError) {
        switch e {
        case .needsSignIn: status = .needsSignIn
        case .notSetUp: status = .notSetUp
        case .server: break
        }
    }

    /// `again`: forget the present sign-in first (when it is stuck).
    func signIn(again: Bool = false) {
        guard let cli else { status = .failed(Self.noClaude); return }
        let add = status == .notSetUp
        signInTask?.cancel()
        signingIn = true
        signInError = nil
        signInPage = nil
        signInTask = Task {
            do {
                if add { try await cli.setUp() }
                if again { try? await cli.signOut() }
                try await cli.signIn { [weak self] url in
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        if self?.signingIn == true { self?.signInPage = url }
                    } }
                }
                guard !Task.isCancelled else { return }
                let s = await check()
                guard !Task.isCancelled else { return }
                endSignIn()
                if s == .connected { onSignedIn() } else { signInError = "The sign-in ended, but the wiki is still not connected. Try again." }
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                guard !Task.isCancelled else { return }
                endSignIn()
                DiagLog.shared.log("wiki: sign-in failed")
                signInError = error.localizedDescription
                await check()
            }
        }
    }

    private func endSignIn() {
        signingIn = false
        signInPage = nil
    }

    func cancelSignIn() {
        signInTask?.cancel()
        endSignIn()
        start()
    }

    func signOut() {
        guard let cli else { return }
        Task {
            do { try await cli.signOut() } catch { DiagLog.shared.log("wiki: sign-out failed: \(error.localizedDescription)") }
            clearResults()
            await check()
        }
    }

    func stop() {
        signInTask?.cancel()
        task?.cancel()
    }

    // MARK: Search

    private func clearResults() {
        items = []
        searched = nil
        selected = nil
        unreadable = nil
        lastRaw = nil
        canLoadMore = false
    }

    func pick(_ term: String) {
        query = term
        search()
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        selected = nil
        remember(q)
        load(q, more: false)
    }

    func loadMore() {
        guard let q = searched, phase != .loading else { return }
        load(q, more: true)
    }

    func cancelSearch() {
        task?.cancel()
        phase = .idle
    }

    private func load(_ q: String, more: Bool) {
        task?.cancel()
        guard let claude = claudePath() else { phase = .failed(Self.noClaude); return }
        phase = .loading
        let offset = more ? nextOffset : 0
        let config = SessionFactory.wikiSearch(claudePath: claude, folder: Self.folder())
        task = Task {
            do {
                let page = try await WikiSearch.run(config, query: q, offset: offset)
                guard !Task.isCancelled else { return }
                let known = Set(more ? items.map(\.uri) : [])
                let fresh = page.items.filter { !known.contains($0.uri) }
                items = more ? items + fresh : fresh
                nextOffset = offset + page.received
                // The server sends no total: a full page can have a next one.
                canLoadMore = !fresh.isEmpty && page.received >= WikiSearch.pageSize
                unreadable = page.unreadable && items.isEmpty ? page.raw : nil
                lastRaw = page.raw
                searched = q
                phase = .idle
            } catch {
                guard !Task.isCancelled else { return }
                if let e = error as? WikiError { lost(e) }
                DiagLog.shared.log("wiki: search failed: \(error.localizedDescription)")
                phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Recent searches

    private func remember(_ q: String) {
        history.removeAll { $0.lowercased() == q.lowercased() }
        history = Array(([q] + history).prefix(30))
        UserDefaults.standard.set(history, forKey: Self.historyKey)
    }

    func forget(_ q: String) {
        history.removeAll { $0 == q }
        UserDefaults.standard.set(history, forKey: Self.historyKey)
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    // MARK: Copy

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func copyRaw() {
        if let lastRaw { copy(lastRaw) }
    }
}
