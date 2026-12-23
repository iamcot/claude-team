import AppKit
import Foundation
import ClaudeTeamCore

/// State of the EKX window: sign-in, search, suggestions, recent searches. Read-only.
@MainActor
final class EKXStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case signingIn
        case loading
        case failed(String)
    }

    /// Ask: a conversation with Claude over EKX. Search: the plain result list.
    enum Mode: String { case ask, search }

    enum Health { case unknown, ok, down }

    static let historyKey = "claudeteam.ekx.history"
    static let knownTypes = ["Instance", "Derivative Instance"]
    private static let pageSize = 20

    @Published var mode: Mode = .ask
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var signedIn = false
    /// The Keychain was read (until then the window shows neither the sign-in screen nor the search).
    @Published private(set) var ready = false
    @Published private(set) var health: Health = .unknown

    @Published var query = ""
    @Published private(set) var suggestions: [String] = []
    @Published private(set) var items: [EKXItem] = []
    @Published private(set) var canLoadMore = false
    /// Server answer that could not be read as a list.
    @Published private(set) var unreadable: String?
    /// The search the list belongs to; nil before the first one.
    @Published private(set) var searched: String?
    @Published var selected: EKXItem?
    /// Subject type to keep, nil = all. Sent to the server, so paging stays right.
    @Published private(set) var type: String?
    /// Newest first. The MCP server has no history of its own, so this is kept on this Mac.
    @Published private(set) var history = UserDefaults.standard.stringArray(forKey: EKXStore.historyKey) ?? []

    let client = EKXClient()
    private var lastRaw: String?
    private var nextStart = 0
    private var task: Task<Void, Never>?
    private var suggestTask: Task<Void, Never>?
    /// Text set by the app (a picked suggestion, a search from Claude): no suggestions for it.
    private var quietQuery: String?

    var serverHost: String { client.server.host ?? client.server.absoluteString }
    var hasRaw: Bool { lastRaw != nil }

    /// Window opened: read the saved sign-in and check the server.
    func start() {
        Task {
            signedIn = await client.hasToken
            ready = true
            if signedIn { checkHealth() }
        }
    }

    // MARK: Sign-in

    func signIn() {
        task?.cancel()
        phase = .signingIn
        task = Task { [client] in
            do {
                try await client.signIn { url in
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
                guard !Task.isCancelled else { return }
                signedIn = true
                phase = .idle
                NSApp.activate(ignoringOtherApps: true)
                checkHealth()
                if !query.isEmpty { search() }
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? OAuthError) == .cancelled { phase = .idle; return }
                DiagLog.shared.log("ekx: sign-in failed: \(error.localizedDescription)")
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelSignIn() {
        task?.cancel()
        phase = .idle
    }

    func signOut() {
        task?.cancel()
        suggestTask?.cancel()
        Task {
            await client.signOut()
            signedIn = false
            phase = .idle
            health = .unknown
            clearResults()
        }
    }

    private func clearResults() {
        items = []
        suggestions = []
        searched = nil
        selected = nil
        unreadable = nil
        lastRaw = nil
        canLoadMore = false
    }

    func checkHealth() {
        Task {
            do {
                health = try await client.health() ? .ok : .down
            } catch EKXError.notSignedIn {
                signedIn = false
                health = .unknown
            } catch {
                health = .down
            }
        }
    }

    // MARK: Search

    /// The user typed: ask for suggestions once they pause.
    func typed() {
        suggestTask?.cancel()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != quietQuery, term.count >= 2 else { suggestions = []; return }
        quietQuery = nil
        suggestTask = Task { [client] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            // Suggestions are a help only: an error shows none.
            let found = (try? await client.suggest(term)) ?? []
            guard !Task.isCancelled else { return }
            suggestions = found.filter { $0.lowercased() != term.lowercased() }
        }
    }

    func pick(_ term: String) {
        quietQuery = term
        query = term
        search()
    }

    /// A search Claude ran for the user (`ekx_read` with show), with its filter when the window knows it.
    func show(query q: String, filter: String?) {
        mode = .search
        type = filter.flatMap { f in Self.knownTypes.first { f == "type:\"\($0)\"" } }
        pick(q)
    }

    func setType(_ t: String?) {
        guard t != type else { return }
        type = t
        if searched != nil { search() }
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        suggestTask?.cancel()
        suggestions = []
        selected = nil
        remember(q)
        load(q, more: false)
    }

    func loadMore() {
        guard let q = searched, phase != .loading else { return }
        load(q, more: true)
    }

    private func load(_ q: String, more: Bool) {
        task?.cancel()
        phase = .loading
        let start = more ? nextStart : 0
        task = Task { [client, type] in
            do {
                let page = try await client.search(q, type: type, start: start, hits: Self.pageSize)
                guard !Task.isCancelled else { return }
                let known = Set(more ? items.map(\.uri) : [])
                let fresh = page.items.filter { !known.contains($0.uri) }
                items = more ? items + fresh : fresh
                nextStart = start + page.items.count
                // The server sends no total. It may cap `hits`, so a page of 10 can still have a next one.
                canLoadMore = !fresh.isEmpty && page.items.count >= 10
                unreadable = page.unreadable && items.isEmpty ? page.raw : nil
                lastRaw = page.raw
                searched = q
                phase = .idle
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? EKXError) == .notSignedIn {
                    signedIn = false
                    phase = .idle
                } else {
                    DiagLog.shared.log("ekx: search failed: \(error.localizedDescription)")
                    phase = .failed(error.localizedDescription)
                }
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

    /// Instructions, tools and resources of the server (no tokens in it).
    func copyServerInfo() {
        Task {
            do { copy(try await client.serverInfo()) } catch { phase = .failed(error.localizedDescription) }
        }
    }
}
