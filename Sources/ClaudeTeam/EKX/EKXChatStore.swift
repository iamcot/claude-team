import Combine
import Foundation
import ClaudeTeamCore

/// Conversations of the EKX window: each one is its own `claude` session that can only call `ekx_read`.
@MainActor
final class EKXChatStore: ObservableObject {
    static let listKey = "claudeteam.ekx.conversations"
    static let modelKey = "claudeteam.ekx.model"

    @Published private(set) var conversations: [EKXConversation]
    @Published private(set) var session: ChatSession?
    @Published private(set) var currentId: String?
    /// Set by the app: what a session needs to start (nil = claude was not found or the app is not ready).
    var context: () -> LaunchContext? = { nil }

    init() {
        let data = UserDefaults.standard.data(forKey: Self.listKey)
        conversations = data.flatMap { try? JSONDecoder().decode([EKXConversation].self, from: $0) } ?? []
    }

    /// Shows the last conversation, or an empty one.
    func openIfNeeded() {
        guard session == nil else { return }
        open(conversations.first ?? EKXConversation())
    }

    func startNew() { open(EKXConversation()) }

    func open(_ c: EKXConversation) {
        guard c.id != currentId, let ctx = context() else { return }
        session?.stop()
        var current = c
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claudeteam/ekx", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let model = UserDefaults.standard.string(forKey: Self.modelKey) ?? ModelChoice.defaultAlias
        let s = ChatSession(threadId: c.id, sessionId: c.sessionId, model: model, rolePrompt: Prompts.wikiRole,
                            history: c.sessionId.map { TranscriptLoader.load(sessionId: $0) } ?? []) { model in
            SessionFactory.wiki(ctx, conversationId: c.id, folder: folder.path, model: model)
        }
        s.onSessionId = { [weak self] sid in
            current.sessionId = sid
            self?.save(current)
        }
        s.onModelChange = { UserDefaults.standard.set($0, forKey: Self.modelKey) }
        s.onDeliver = { [weak self, weak s] in
            if current.title.isEmpty, let first = s?.items.first(where: { $0.kind == .user })?.text {
                current.title = EKXConversation.title(from: first)
            }
            current.updated = Date()
            self?.save(current)
        }
        session = s
        currentId = c.id
    }

    /// Removes it from the list (Claude Code keeps its own transcript file).
    func remove(_ id: String) {
        if id == currentId {
            session?.stop()
            session = nil
            currentId = nil
        }
        conversations.removeAll { $0.id == id }
        persist()
        openIfNeeded()
    }

    /// Window closed: an idle process has nothing left to do. The next question resumes it.
    func stopIfIdle() {
        if let s = session, !s.isBusy { s.stop() }
    }

    func stop() { session?.stop() }

    private func save(_ c: EKXConversation) {
        conversations = EKXConversation.saving(c, in: conversations)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(conversations) { UserDefaults.standard.set(data, forKey: Self.listKey) }
    }
}
