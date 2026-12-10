import Foundation

/// Cost of each turn from `total_cost_usd`, which is a running total, not a per-turn figure: in one stream-json
/// process each `result` carries the total so far, and a resumed process starts from the session's saved total
/// (claude ≥ 2.1.277) or from zero (older versions). `usage` (tokens) is per turn.
public struct CostMeter: Equatable, Sendable {
    /// Running total of the session as last seen.
    public private(set) var last: Double

    public init(last: Double = 0) { self.last = last }

    /// A new process: a fresh session starts from zero, a resumed one may continue from `last`.
    public mutating func processStarted(resumed: Bool) {
        if !resumed { last = 0 }
    }

    /// Cost of the turn that reported `total`. A total below the last one means the counter restarted.
    public mutating func turnCost(total: Double?) -> Double {
        guard let total else { return 0 }
        defer { last = total }
        return total >= last ? total - last : total
    }
}

/// One finished turn of a session, ready to store.
public struct UsageSample: Equatable, Sendable {
    public var sessionId: String?
    public var costUSD: Double
    /// `total_cost_usd` as reported (to continue the meter after an app restart).
    public var cumulativeUSD: Double?
    public var tokens: TokenUsage
}

/// Sum of stored turns.
public struct UsageTotals: Equatable, Sendable {
    public var costUSD: Double = 0
    public var tokens = TokenUsage()
    public var turns = 0

    public init(costUSD: Double = 0, tokens: TokenUsage = TokenUsage(), turns: Int = 0) {
        self.costUSD = costUSD
        self.tokens = tokens
        self.turns = turns
    }

    public static func + (a: UsageTotals, b: UsageTotals) -> UsageTotals {
        UsageTotals(costUSD: a.costUSD + b.costUSD, tokens: a.tokens + b.tokens, turns: a.turns + b.turns)
    }

    /// "$1.23" (three decimals under a dollar).
    public var costText: String { UsageTotals.format(costUSD) }

    public static func format(_ usd: Double) -> String {
        String(format: usd < 1 ? "$%.3f" : "$%.2f", usd)
    }

    /// "12.3k tokens" (input incl. cache + output).
    public var tokenText: String { TokenUsage.format(tokens.totalInput + tokens.outputTokens) + " tokens" }

    /// Cost when there is one; tokens when the turns report none (Codex threads give tokens, not dollars).
    public var costOrTokensText: String { costUSD == 0 && tokens.totalInput + tokens.outputTokens > 0 ? tokenText : costText }
}

extension TokenUsage {
    /// 950 → "950", 12_345 → "12.3k", 2_500_000 → "2.5M".
    public static func format(_ n: Int) -> String {
        switch n {
        case ..<1_000: return "\(n)"
        case ..<1_000_000: return String(format: "%.1fk", Double(n) / 1_000)
        default: return String(format: "%.1fM", Double(n) / 1_000_000)
        }
    }
}

/// Low cache hit warning: from the 3rd turn of a process, a turn that reads under half its input from the cache,
/// when the previous turn was recent (an idle gap over the cache lifetime is a normal miss).
public enum CacheCheck {
    public static let minTurns = 3
    public static let threshold = 0.5
    public static let maxGap: TimeInterval = 5 * 60

    public static func isLow(turnsThisProcess: Int, last: TokenUsage?, gap: TimeInterval?) -> Bool {
        guard turnsThisProcess >= minTurns, let last, let ratio = last.cacheHitRatio,
              last.totalInput >= 2_000 else { return false }
        if let gap, gap > maxGap { return false }
        return ratio < threshold
    }

    public static let hint = "Less than half of the input came from the prompt cache. Common causes: the model was "
        + "changed, the proxy strips cache_control, or the system prompt changes between turns."
}

/// Table `usage`: one row per finished turn of an orchestrator or a thread.
public final class UsageStore {
    private let db: Database
    public init(db: Database) { self.db = db }

    public func record(projectId: String, threadId: String, _ s: UsageSample, at: Date = Date()) throws {
        try db.execute("""
            INSERT INTO usage (project_id, thread_id, session_id, at, cost_usd, cumulative_usd,
                               input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(projectId), .text(threadId), .optText(s.sessionId), .optDate(at), .double(s.costUSD),
                  s.cumulativeUSD.map { .double($0) } ?? .null,
                  .int(Int64(s.tokens.inputTokens)), .int(Int64(s.tokens.outputTokens)),
                  .int(Int64(s.tokens.cacheReadInputTokens)), .int(Int64(s.tokens.cacheCreationInputTokens))])
    }

    private static func sums(_ groupColumn: String = "") -> String { """
        SELECT \(groupColumn) COUNT(*) AS turns, COALESCE(SUM(cost_usd), 0) AS cost,
               COALESCE(SUM(input_tokens), 0) AS inp, COALESCE(SUM(output_tokens), 0) AS outp,
               COALESCE(SUM(cache_read_tokens), 0) AS cr, COALESCE(SUM(cache_creation_tokens), 0) AS cc
        FROM usage
        """ }

    private static func totals(_ r: Row) -> UsageTotals {
        UsageTotals(costUSD: r.double("cost") ?? 0,
                    tokens: TokenUsage(inputTokens: Int(r.int("inp") ?? 0), outputTokens: Int(r.int("outp") ?? 0),
                                       cacheReadInputTokens: Int(r.int("cr") ?? 0),
                                       cacheCreationInputTokens: Int(r.int("cc") ?? 0)),
                    turns: Int(r.int("turns") ?? 0))
    }

    public func totals(projectId: String) throws -> UsageTotals {
        let sql = Self.sums() + " WHERE project_id = ?"
        return try db.query(sql, [.text(projectId)]).first.map(Self.totals) ?? UsageTotals()
    }

    /// Per thread id (the orchestrator has its own id) of one project.
    public func byThread(projectId: String) throws -> [String: UsageTotals] {
        let sql = Self.sums("thread_id,") + " WHERE project_id = ? GROUP BY thread_id"
        var out: [String: UsageTotals] = [:]
        for r in try db.query(sql, [.text(projectId)]) {
            if let id = r.string("thread_id") { out[id] = Self.totals(r) }
        }
        return out
    }

    public func byProject() throws -> [String: UsageTotals] {
        let sql = Self.sums("project_id,") + " GROUP BY project_id"
        var out: [String: UsageTotals] = [:]
        for r in try db.query(sql) {
            if let id = r.string("project_id") { out[id] = Self.totals(r) }
        }
        return out
    }

    /// Last reported running total of a session (to continue its meter after an app restart).
    public func lastCumulative(sessionId: String) throws -> Double? {
        try db.query("SELECT cumulative_usd FROM usage WHERE session_id = ? AND cumulative_usd IS NOT NULL ORDER BY id DESC LIMIT 1",
                     [.text(sessionId)]).first?.double("cumulative_usd")
    }
}
