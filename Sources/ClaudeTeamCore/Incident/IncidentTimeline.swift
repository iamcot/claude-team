import Foundation

/// When each step of an incident ran, for the timeline view: from the step's `started_at` / `ended_at`, else the
/// times of its log lines, else its `time`. Times without a date take the day of the other steps.
public enum IncidentTimeline {
    public struct Bar: Equatable, Sendable {
        public var order: Int
        public var start: Date
        public var end: Date

        public var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    private static let fullRegex = try! NSRegularExpression(
        pattern: #"(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:[.,](\d+))?\s*(Z|[+-]\d{2}:?\d{2})?"#)
    private static let clockRegex = try! NSRegularExpression(
        pattern: #"\b(\d{1,2}):(\d{2})(?::(\d{2})(?:[.,](\d+))?)?\b"#)

    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private static func group(_ s: String, _ m: NSTextCheckingResult, _ k: Int) -> String? {
        guard let r = Range(m.range(at: k), in: s) else { return nil }
        return String(s[r])
    }

    private static func fraction(_ digits: String?) -> Double {
        guard let d = digits, !d.isEmpty, let v = Double("0." + d) else { return 0 }
        return v
    }

    /// A date and time ("2026-12-15T08:38:42.123Z", "2026-12-15 08:38:42,120", epoch seconds or milliseconds).
    /// No zone means UTC, as log searches show it.
    public static func fullDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty, t.allSatisfy(\.isNumber), let n = Double(t) {
            if t.count == 13 { return Date(timeIntervalSince1970: n / 1000) }
            if t.count == 10 { return Date(timeIntervalSince1970: n) }
            return nil
        }
        guard let m = fullRegex.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        var c = DateComponents()
        c.year = group(t, m, 1).flatMap { Int($0) }
        c.month = group(t, m, 2).flatMap { Int($0) }
        c.day = group(t, m, 3).flatMap { Int($0) }
        c.hour = group(t, m, 4).flatMap { Int($0) }
        c.minute = group(t, m, 5).flatMap { Int($0) }
        c.second = group(t, m, 6).flatMap { Int($0) }
        guard let base = utc.date(from: c) else { return nil }
        var offset: TimeInterval = 0
        if let z = group(t, m, 8), z != "Z" {
            let sign: Double = z.hasPrefix("-") ? -1 : 1
            let digits = z.dropFirst().replacingOccurrences(of: ":", with: "")
            if digits.count == 4, let h = Double(digits.prefix(2)), let mm = Double(digits.suffix(2)) {
                offset = sign * (h * 3600 + mm * 60)
            }
        }
        return base.addingTimeInterval(fraction(group(t, m, 7)) - offset)
    }

    /// A full date, or a clock time ("10:41:03", "10:41") on `day` (start of a UTC day; nil = 1970-01-01).
    public static func date(_ s: String?, day: Date?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        if let d = fullDate(s) { return d }
        guard let m = clockRegex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let h = group(s, m, 1).flatMap({ Double($0) }), let mi = group(s, m, 2).flatMap({ Double($0) }),
              h < 24 else { return nil }
        let sec = group(s, m, 3).flatMap { Double($0) } ?? 0
        let base = day ?? Date(timeIntervalSince1970: 0)
        return base.addingTimeInterval(h * 3600 + mi * 60 + sec + fraction(group(s, m, 4)))
    }

    /// Times of a step's log lines (formatted lines and raw documents).
    static func logTimes(_ s: IncidentStep) -> [String] {
        s.attachments.filter { $0.kind == "log" || $0.kind == "search" }.flatMap { a in
            (a.lines + (a.raw ?? [])).compactMap { LogLine.parse($0).time }
        }
    }

    /// One bar per step that has a time, in path order.
    public static func bars(_ steps: [IncidentStep]) -> [Bar] {
        let all = steps.flatMap { [$0.startedAt, $0.endedAt, $0.time].compactMap { $0 } + logTimes($0) }
        let day = all.lazy.compactMap(fullDate).first.map { utc.startOfDay(for: $0) }
        return steps.sorted { $0.order < $1.order }.compactMap { s in
            let logs = logTimes(s).compactMap { date($0, day: day) }
            guard let start = date(s.startedAt, day: day) ?? logs.min() ?? date(s.time, day: day) else { return nil }
            let end = max(start, date(s.endedAt, day: day) ?? logs.max() ?? start)
            return Bar(order: s.order, start: start, end: end)
        }
    }

    /// "84 ms", "1.2 s", "12m 3s", "2h 5m", "3d 2h".
    public static func format(_ t: TimeInterval) -> String {
        let t = max(0, t)
        if t < 1 { return "\(Int((t * 1000).rounded())) ms" }
        if t < 60 { return String(format: "%.1f s", t) }
        let s = Int(t.rounded())
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        if s < 86400 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        return "\(s / 86400)d \((s % 86400) / 3600)h"
    }
}
