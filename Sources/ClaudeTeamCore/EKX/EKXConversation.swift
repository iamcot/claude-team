import Foundation

/// One conversation of the EKX window. Only what the list shows is kept; the messages are in Claude Code's transcript.
public struct EKXConversation: Codable, Identifiable, Equatable, Sendable {
    /// Also the `CLAUDETEAM_THREAD_ID` of its session.
    public var id: String
    public var sessionId: String?
    public var title: String
    public var updated: Date

    public init(id: String = ThreadIdentity.wikiPrefix + UUID().uuidString.lowercased(), sessionId: String? = nil,
                title: String = "", updated: Date = Date()) {
        self.id = id; self.sessionId = sessionId; self.title = title; self.updated = updated
    }

    /// Title from the first question: one line, at most 60 characters.
    public static func title(from question: String) -> String {
        let line = question.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 60 ? String(line.prefix(59)) + "…" : line
    }

    /// `list` with `c` on top, at most `max` long. Conversations nobody wrote in are not kept.
    public static func saving(_ c: EKXConversation, in list: [EKXConversation], max: Int = 50) -> [EKXConversation] {
        let rest = list.filter { $0.id != c.id }
        return c.title.isEmpty ? rest : Array(([c] + rest).prefix(max))
    }
}
