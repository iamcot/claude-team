import Foundation

/// Reads a Codex session's rollout (read-only) to show a thread's history after the app reopens:
/// `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-<time>-<thread id>.jsonl` (CODEX_HOME defaults to `~/.codex`).
/// Only the `event_msg` lines `user_message` / `agent_message` are used (what the user and the model said; tool calls
/// are not replayed). Best effort: an unknown or compressed format gives an empty history, never an error.
public enum CodexTranscriptLoader {
    public static var defaultSessionsRoot: URL {
        if let home = ProcessInfo.processInfo.environment["CODEX_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: (home as NSString).expandingTildeInPath).appendingPathComponent("sessions")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
    }

    public static func find(threadId: String, sessionsRoot: URL = defaultSessionsRoot) -> URL? {
        guard !threadId.isEmpty,
              let e = FileManager.default.enumerator(at: sessionsRoot, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles]) else { return nil }
        let suffix = "\(threadId).jsonl"
        for case let url as URL in e where url.lastPathComponent.hasSuffix(suffix) { return url }
        return nil
    }

    public static func load(threadId: String, sessionsRoot: URL = defaultSessionsRoot) -> [TranscriptEntry] {
        guard let url = find(threadId: threadId, sessionsRoot: sessionsRoot),
              let data = try? Data(contentsOf: url) else { return [] }
        return parse(data: data)
    }

    public static func parse(data: Data) -> [TranscriptEntry] {
        var entries: [TranscriptEntry] = []
        for lineData in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(lineData))) as? [String: Any],
                  obj["type"] as? String == "event_msg",
                  let payload = obj["payload"] as? [String: Any],
                  let message = payload["message"] as? String
            else { continue }
            let ts = (obj["timestamp"] as? String).flatMap(TranscriptLoader.parseDate)
            switch payload["type"] as? String {
            case "user_message":
                if let e = TranscriptLoader.userEntry(text: TranscriptLoader.stripNow(message), timestamp: ts) {
                    entries.append(e)
                }
            case "agent_message":
                let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if var last = entries.last, last.role == .assistant {
                    last.text += "\n\n" + text
                    entries[entries.count - 1] = last
                } else {
                    entries.append(TranscriptEntry(role: .assistant, text: text, timestamp: ts))
                }
            default:
                continue
            }
        }
        return entries
    }

    /// History of a thread, whichever engine ran it.
    public static func history(engine: ThreadEngine, sessionId: String) -> [TranscriptEntry] {
        engine == .codex ? load(threadId: sessionId) : TranscriptLoader.load(sessionId: sessionId)
    }
}
