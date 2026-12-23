import AppKit
import Combine
import Foundation
import ClaudeTeamCore

/// State of the EKX window: the connection of the user's Claude Code to EKX, search, recent searches. Read-only.
@MainActor
final class EKXStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case failed(String)
    }

    /// Ask: a conversation with Claude over EKX. Search: the plain result list.
    enum Mode: String { case ask, search }

    static let historyKey = "claudeteam.ekx.history"

    @Published var mode: Mode = .ask
    /// nil until the first check is done.
    @Published private(set) var status: EKXCLI.Status?
    @Published private(set) var checking = false
    @Published private(set) var signingIn = false
    @Published private(set) var signInError: String?
    /// The sign-in page, for when no browser opened. In memory only: it holds one-time values.
    @Published private(set) var signInPage: URL?

    @Published private(set) var phase: Phase = .idle
    @Published var query = ""
    @Published private(set) var items: [EKXItem] = []
    @Published private(set) var canLoadMore = false
    /// Server answer that could not be read as a list.
    @Published private(set) var unreadable: String?
    /// The search the list belongs to; nil before the first one.
    @Published private(set) var searched: String?
    @Published var selected: EKXItem?
    /// Newest first, kept on this Mac.
    @Published private(set) var history = UserDefaults.standard.stringArray(forKey: EKXStore.historyKey) ?? []

    /// Set by the app: path of `claude` (nil = not found).
    var claudePath: () -> String? = { nil }
    /// EKX was signed in again: running conversations have to start over to get its tools.
    var onSignedIn: () -> Void = {}

    private var lastRaw: String?
    private var nextOffset = 0
    private var task: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?

    var hasRaw: Bool { lastRaw != nil }

    /// Folder EKX sessions and commands run in: empty, so no project files or notes come along.
    static func folder() -> String {
        let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claudeteam/ekx", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return f.path
    }

    private var cli: EKXCLI? { claudePath().map { EKXCLI(claudePath: $0, folder: Self.folder()) } }
    private static let noClaude = "The claude command was not found. Set its path in Settings."

    // MARK: Connection

    /// Window opened.
    func start() {
        guard !signingIn else { return }
        Task { await check() }
    }

    @discardableResult
    func check() async -> EKXCLI.Status {
        guard let cli else { status = .failed(Self.noClaude); return .failed(Self.noClaude) }
        checking = true
        let s = await cli.status()
        checking = false
        if case .failed(let why) = s { DiagLog.shared.log("ekx: status failed: \(why)") }
        status = s
        return s
    }

    /// A session found EKX without its sign-in.
    func lost(_ e: EKXError) {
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
                if s == .connected { onSignedIn() } else { signInError = "The sign-in ended, but EKX is still not connected. Try again." }
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                guard !Task.isCancelled else { return }
                endSignIn()
                DiagLog.shared.log("ekx: sign-in failed")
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
            do { try await cli.signOut() } catch { DiagLog.shared.log("ekx: sign-out failed: \(error.localizedDescription)") }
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
                let page = try await EKXSearch.run(config, query: q, offset: offset)
                guard !Task.isCancelled else { return }
                let known = Set(more ? items.map(\.uri) : [])
                let fresh = page.items.filter { !known.contains($0.uri) }
                items = more ? items + fresh : fresh
                nextOffset = offset + page.received
                // The server sends no total: a full page can have a next one.
                canLoadMore = !fresh.isEmpty && page.received >= EKXSearch.pageSize
                unreadable = page.unreadable && items.isEmpty ? page.raw : nil
                lastRaw = page.raw
                searched = q
                phase = .idle
            } catch {
                guard !Task.isCancelled else { return }
                if let e = error as? EKXError { lost(e) }
                DiagLog.shared.log("ekx: search failed: \(error.localizedDescription)")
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
