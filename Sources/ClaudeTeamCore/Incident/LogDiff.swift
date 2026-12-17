import Foundation

/// Lines up the logs of a failed request with those of a good request of the same kind (`IncidentLogCompare`) and
/// finds where they part. Lines are matched by their shape (the log statement: ids, times, numbers and values taken
/// out), so the same statement with other ids is one row; the first line only one side has is usually the branch the
/// failed request took.
public enum LogDiff {
    public enum Kind: Equatable, Sendable {
        /// Same statement, same values (ids and times aside).
        case same
        /// Same statement, other values (e.g. status 400 instead of 201).
        case changed
        /// Only the good request logged this.
        case onlyGood
        /// Only the failed request logged this.
        case onlyBad
    }

    public struct Row: Equatable, Sendable {
        public var kind: Kind
        public var good: String?
        public var bad: String?

        public init(kind: Kind, good: String?, bad: String?) { self.kind = kind; self.good = good; self.bad = bad }
    }

    public struct Result: Equatable, Sendable {
        public var rows: [Row]
        /// Index in `rows` where the requests part: the first line only one side has, else the first changed line.
        public var split: Int?
    }

    private static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }

    /// Ids and times: never meaningful between two requests.
    private static let idPatterns: [(NSRegularExpression, String)] = [
        (regex(#"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#), "<id>"),
        (regex(#"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?"#), "<t>"),
        (regex(#"\b\d{2}:\d{2}:\d{2}(?:[.,]\d+)?\b"#), "<t>"),
        // Long tokens with a digit: hashes, keys, trace ids.
        (regex(#"\b(?=[A-Za-z0-9_\-]*\d)[A-Za-z0-9_\-]{12,}\b"#), "<id>"),
    ]

    /// Values: what may differ between two runs of the same statement.
    private static let valuePatterns: [(NSRegularExpression, String)] = [
        (regex(#""[^"]*""#), "<v>"),
        (regex(#"'[^']*'"#), "<v>"),
        (regex(#"(=|:\s)\s*[^\s,;\)\]\}]+"#), "$1<v>"),
        (regex(#"\b\d+(?:\.\d+)?\b"#), "<n>"),
    ]

    private static func replace(_ s: String, _ patterns: [(NSRegularExpression, String)]) -> String {
        var out = s
        for (re, with) in patterns {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: with)
        }
        return out
    }

    /// The text shown for a line: its message (JSON lines taken apart), else the line.
    public static func message(_ line: String) -> String {
        let l = LogLine.parse(line)
        return l.message.isEmpty ? line.trimmingCharacters(in: .whitespaces) : l.message
    }

    /// Level and message without ids and times: equal means the same line.
    public static func stripped(_ line: String) -> String {
        let l = LogLine.parse(line)
        let m = l.message.isEmpty ? line : l.message
        return replace((l.level.map { $0.lowercased() + " " } ?? "") + m, idPatterns)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Shape of the line (values taken out too): equal means the same log statement.
    public static func template(_ line: String) -> String {
        replace(stripped(line), valuePatterns).lowercased()
    }

    /// Longest common run of statements, then each side's extra lines in place.
    public static func align(good: [String], bad: [String]) -> Result {
        let g = good.map(template), b = bad.map(template)
        let n = g.count, m = b.count
        // lcs[i][j]: common length of g[i...] and b[j...].
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lcs[i][j] = g[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
                }
            }
        }
        var rows: [Row] = []
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, g[i] == b[j] {
                let same = stripped(good[i]) == stripped(bad[j])
                rows.append(Row(kind: same ? .same : .changed, good: good[i], bad: bad[j]))
                i += 1; j += 1
            } else if j >= m || (i < n && lcs[i + 1][j] >= lcs[i][j + 1]) {
                rows.append(Row(kind: .onlyGood, good: good[i], bad: nil))
                i += 1
            } else {
                rows.append(Row(kind: .onlyBad, good: nil, bad: bad[j]))
                j += 1
            }
        }
        let split = rows.firstIndex { $0.kind == .onlyGood || $0.kind == .onlyBad }
            ?? rows.firstIndex { $0.kind == .changed }
        return Result(rows: rows, split: split)
    }
}
