import Combine
import Foundation
import ClaudeTeamCore

/// Conversations of the wiki window: each one is its own `claude` session with only the reading tools of the wiki.
@MainActor
final class WikiChatStore: ObservableObject {
    static var listKey: String { WikiStore.key("conversations") }
    static var modelKey: String { WikiStore.key("model") }

    @Published private(set) var conversations: [WikiConversation]
    @Published private(set) var session: ChatSession?
    @Published private(set) var currentId: String?
    /// Entries behind the latest answer, by conversation.
    @Published private(set) var sources: [String: WikiSources] = [:]

    /// Set by the app: path of `claude` (nil = not found).
    var claudePath: () -> String? = { nil }
    /// A session started without the wiki (signed out, not set up).
    var onMissing: (WikiError) -> Void = { _ in }

    /// The open conversation, and others that still work on an answer.
    private var live: [String: ChatSession] = [:]
    /// `wiki_read` calls waiting for the answer of a conversation.
    private var waiting: [String: (Result<String, AppSocketError>) -> Void] = [:]

    init() { conversations = Self.load() }

    private static func load() -> [WikiConversation] {
        let list = UserDefaults.standard.data(forKey: listKey).flatMap { try? JSONDecoder().decode([WikiConversation].self, from: $0) } ?? []
        // Ids of earlier versions had another prefix.
        return list.map { c in
            guard !ThreadIdentity.isWiki(c.id) else { return c }
            var c = c
            c.id = ThreadIdentity.wikiPrefix + (c.id.split(separator: ":").last.map(String.init) ?? c.id)
            return c
        }
    }

    /// Another wiki was set in Settings: its own conversations, none of the old one's processes.
    func reload() {
        for id in Array(waiting.keys) { answer(id, .failure(AppSocketError("The wiki was changed in Settings."))) }
        stop()
        live = [:]
        sources = [:]
        session = nil
        currentId = nil
        conversations = Self.load()
    }

    /// Shows the last conversation, or an empty one.
    func openIfNeeded() {
        guard session == nil else { return }
        open(conversations.first ?? WikiConversation())
    }

    func startNew() { open(WikiConversation()) }

    func open(_ c: WikiConversation) {
        guard c.id != currentId, let s = live[c.id] ?? make(c) else { return }
        let old = currentId
        session = s
        currentId = c.id
        if let old { retire(old) }
    }

    /// Asks a question for another session (`wiki_read`) and waits for the answer. `show` opens the conversation.
    func ask(_ question: String, conversation: String?, show: Bool) async -> Result<String, AppSocketError> {
        let c: WikiConversation
        if let conversation {
            guard let found = conversations.first(where: { $0.id == conversation }) else {
                return .failure(AppSocketError("No wiki conversation with this id. Leave conversation out to start a new one."))
            }
            c = found
        } else {
            c = WikiConversation()
        }
        guard let s = live[c.id] ?? make(c) else { return .failure(AppSocketError("Claude Code was not found.")) }
        guard !s.isBusy, waiting[c.id] == nil else {
            return .failure(AppSocketError("This wiki conversation is still answering. Wait, or start a new one."))
        }
        if show { open(c) }
        return await withCheckedContinuation { cont in
            // Before the app socket's own limit (600 s).
            let limit = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 570_000_000_000)
                guard !Task.isCancelled else { return }
                self?.answer(c.id, .failure(AppSocketError("The wiki assistant is still working on this. The answer will be in the wiki window (conversation \(c.id)).")))
            }
            waiting[c.id] = {
                limit.cancel()
                cont.resume(returning: $0)
            }
            s.send(question)
            // No process: the chat already shows why.
            if s.items.last?.kind == .error { answer(c.id, .failure(AppSocketError(s.items.last?.text ?? "Could not start claude."))) }
        }
    }

    private func answer(_ id: String, _ r: Result<String, AppSocketError>) {
        waiting.removeValue(forKey: id)?(r)
    }

    private func make(_ c: WikiConversation) -> ChatSession? {
        guard let claude = claudePath() else { return nil }
        var current = c
        let folder = WikiStore.folder()
        let model = UserDefaults.standard.string(forKey: Self.modelKey) ?? ModelChoice.defaultAlias
        let transcript = c.sessionId.flatMap { TranscriptLoader.find(sessionId: $0) }.flatMap { try? Data(contentsOf: $0) }
        let s = ChatSession(threadId: c.id, sessionId: c.sessionId, model: model, rolePrompt: nil,
                            history: transcript.map { TranscriptLoader.parse(data: $0) } ?? []) { model in
            SessionFactory.wiki(claudePath: claude, conversationId: c.id, folder: folder, model: model)
        }
        sources[c.id] = transcript.map { WikiSources(transcript: $0) } ?? WikiSources()
        s.onEvent = { [weak self] ev in
            if case .systemInit(let info) = ev, let e = WikiError.missing(in: info) { self?.onMissing(e) }
            guard let self, var now = self.sources[c.id] else { return }
            now.apply(ev)
            if now != self.sources[c.id] { self.sources[c.id] = now }
        }
        s.onSessionId = { [weak self] sid in
            current.sessionId = sid
            self?.save(current)
        }
        s.onModelChange = { UserDefaults.standard.set($0, forKey: Self.modelKey) }
        s.onDeliver = { [weak self, weak s] in
            if current.title.isEmpty, let first = s?.items.first(where: { $0.kind == .user })?.text {
                current.title = WikiConversation.title(from: first)
            }
            current.updated = Date()
            self?.save(current)
        }
        s.onResult = { [weak self] r, text in
            self?.answer(c.id, r.isSuccess ? .success(text + "\n\n(Wiki conversation: \(c.id))")
                                           : .failure(AppSocketError("The wiki assistant did not finish the answer (\(r.subtype)). \(r.text)")))
            // The state changes to idle right after this.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.retire(c.id) } }
        }
        s.onTurnAborted = { [weak self] in
            self?.answer(c.id, .failure(AppSocketError("The wiki answer was stopped.")))
        }
        live[c.id] = s
        return s
    }

    /// A conversation nobody looks at and that is not answering needs no process. Its next question resumes it.
    private func retire(_ id: String) {
        guard id != currentId, let s = live[id], !s.isBusy, waiting[id] == nil else { return }
        s.stop()
        live[id] = nil
        sources[id] = nil
    }

    /// Removes it from the list (Claude Code keeps its own transcript file).
    func remove(_ id: String) {
        live.removeValue(forKey: id)?.stop()
        sources[id] = nil
        answer(id, .failure(AppSocketError("The user removed this conversation.")))
        conversations.removeAll { $0.id == id }
        persist()
        if id == currentId {
            session = nil
            currentId = nil
            openIfNeeded()
        }
    }

    /// Window closed, or the wiki was signed in again: an idle process has nothing left to do. The next question resumes it.
    func stopIdle() {
        for s in live.values where !s.isBusy { s.stop() }
    }

    func stop() { live.values.forEach { $0.stop() } }

    private func save(_ c: WikiConversation) {
        conversations = WikiConversation.saving(c, in: conversations)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(conversations) { UserDefaults.standard.set(data, forKey: Self.listKey) }
    }
}
