import AppKit
import Foundation
import ClaudeTeamCore

/// State of the Jira page: sign-in, the assigned-issue list, errors. Talks to `JiraClient` (read-only).
@MainActor
final class JiraStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case signingIn
        case loading
        case failed(String)
    }

    static let showResolvedKey = "claudeteam.jira.showResolved"

    @Published private(set) var phase: Phase = .idle
    /// A token is stored (it may still turn out expired on the next call).
    @Published private(set) var signedIn = false
    @Published private(set) var issues: [JiraIssue] = []
    @Published private(set) var total: Int?
    /// Tool output that could not be read as issues (shown as text).
    @Published private(set) var rawText: String?
    @Published private(set) var loadedAt: Date?
    @Published var showResolved = UserDefaults.standard.bool(forKey: JiraStore.showResolvedKey) {
        didSet {
            UserDefaults.standard.set(showResolved, forKey: Self.showResolvedKey)
            if signedIn { refresh() }
        }
    }

    let client = JiraClient()
    private var task: Task<Void, Never>?

    var serverHost: String { client.server.host ?? client.server.absoluteString }

    init() {
        Task { [weak self] in
            guard let self else { return }
            let has = await self.client.hasToken
            self.signedIn = has
        }
    }

    func loadIfNeeded() {
        guard loadedAt == nil, phase == .idle else { return }
        Task {
            let has = await client.hasToken
            signedIn = has
            if has { refresh() }
        }
    }

    func refresh() {
        task?.cancel()
        phase = .loading
        let jql = showResolved ? JiraClient.allAssignedJQL : JiraClient.assignedJQL
        task = Task { [client] in
            do {
                let r = try await client.search(jql: jql, limit: 100)
                guard !Task.isCancelled else { return }
                issues = r.issues
                total = r.total
                rawText = r.rawText
                loadedAt = Date()
                signedIn = true
                phase = .idle
            } catch is CancellationError {
            } catch JiraError.notSignedIn {
                signedIn = false
                issues = []
                phase = .idle
            } catch {
                guard !Task.isCancelled else { return }
                DiagLog.shared.log("jira: load failed: \(error)")
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func signIn() {
        task?.cancel()
        phase = .signingIn
        task = Task { [client] in
            do {
                try await client.signIn { url in
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
                signedIn = true
                NSApp.activate(ignoringOtherApps: true)
                refresh()
            } catch OAuthError.cancelled {
                phase = .idle
            } catch is CancellationError {
                phase = .idle
            } catch {
                DiagLog.shared.log("jira: sign-in failed: \(error)")
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
    }

    func signOut() {
        task?.cancel()
        Task {
            await client.signOut()
            signedIn = false
            issues = []
            total = nil
            rawText = nil
            loadedAt = nil
            phase = .idle
        }
    }
}
