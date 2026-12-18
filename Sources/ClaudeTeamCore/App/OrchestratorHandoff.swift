import Foundation

/// Hands the orchestrator over to a fresh claude session when its context gets large (`ChatSession.contextTokens`
/// above `threshold`; not the turn's `result.usage`, which adds up every tool call of the turn) (no handoff on a new day: user decision 2026-12-08). Steps, on the user's message:
/// 1. hold the message, ask the old session for a summary ending with `[SUMMARY_DONE]`;
/// 2. save the summary to `daily/YYYY-MM-DD.md`, start a new session;
/// 3. send `[handoff]` (summary + open threads) to it, then the user's message.
@MainActor
public final class OrchestratorHandoff {
    public static let marker = "[SUMMARY_DONE]"
    public static let summaryRequest = """
    [from app] This orchestrator session is being handed over to a fresh session (the conversation is \
    long). Before that, write a summary for your successor, in English: the user's goals and preferences you learned, \
    decisions made, work in progress and what each open thread is doing, and what the user asked last. \
    Save durable facts with memory_write first if they are not saved yet. Do not start new work. \
    End your reply with \(marker) on its own line.
    """

    public var threshold = 150_000
    public var now: () -> Date = Date.init
    public var timeZone: TimeZone = .current

    private let session: ChatSession
    private let memory: ProjectMemory
    private let role: () -> String
    private let openThreads: () -> String
    /// The user's message held while the old session writes its summary.
    private var held: String?

    public var isHandingOff: Bool { held != nil }

    public init(session: ChatSession, memory: ProjectMemory, role: @escaping () -> String, openThreads: @escaping () -> String) {
        self.session = session
        self.memory = memory
        self.role = role
        self.openThreads = openThreads
    }

    /// Wire into the session (`interceptSend`, `onResult`).
    public func attach() {
        session.interceptSend = { [weak self] text in self?.intercept(text) ?? false }
        let previous = session.onResult
        session.onResult = { [weak self] r, text in
            previous?(r, text)
            self?.turnFinished(r, text)
        }
    }

    /// Whether the next user message should first hand the session over.
    public func isDue() -> Bool {
        guard session.sessionId != nil else { return false }
        if let context = session.contextTokens, context > threshold { return true }
        return false
    }

    private func intercept(_ text: String) -> Bool {
        if held != nil {
            // Already handing over: the newer message goes after the first one.
            held = held! + "\n\n" + text
            return true
        }
        guard !session.isBusy, isDue() else { return false }
        held = text
        session.sendQuiet(Self.summaryRequest, notice: "Starting a fresh orchestrator session: asking for a summary first…")
        return true
    }

    /// "New Conversation": the same handover right now, without waiting for the context to grow. False when there
    /// is nothing to hand over (no conversation yet), the session is busy or a handover is already running.
    @discardableResult
    public func startNow() -> Bool {
        guard held == nil, !session.isBusy, session.sessionId != nil else { return false }
        held = ""
        session.sendQuiet(Self.summaryRequest, notice: "Starting a new conversation: asking for a summary first…")
        return true
    }

    private func turnFinished(_ r: ResultEvent, _ text: String) {
        guard let message = held else { return }
        held = nil
        guard r.isSuccess else {
            // Could not summarise: keep the old session and send the user's message to it.
            if !message.isEmpty { session.sendAfterTurn(message) }
            return
        }
        var summary = text
        if let range = summary.range(of: Self.marker, options: .backwards) { summary = String(summary[..<range.lowerBound]) }
        summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try? memory.appendDaily(summary, at: now(), timeZone: timeZone)

        session.rolePrompt = role()
        session.startFresh()
        let threads = openThreads()
        let body = "Summary of the previous orchestrator session (\(ProjectMemory.day(now(), timeZone: timeZone))):\n"
            + summary + "\n\nOpen threads:\n" + (threads.isEmpty ? "none" : threads)
        session.deliverHandoff("[handoff]\n" + body + "\n[/handoff]", display: body)
        if !message.isEmpty { session.sendAfterTurn(message) }
    }
}
