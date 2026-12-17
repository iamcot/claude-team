import Foundation

/// One log line taken apart for display: time, level, message, other fields. JSON lines (also after a text prefix)
/// and "2026-12-15T08:38:42Z ERROR …" text lines are understood; anything else is kept as the message.
public struct LogLine: Equatable, Sendable {
    public var time: String?
    public var level: String?
    public var message: String
    public var fields: [(key: String, value: String)]
    public var raw: String

    public static func == (a: LogLine, b: LogLine) -> Bool {
        a.time == b.time && a.level == b.level && a.message == b.message && a.raw == b.raw
            && a.fields.map(\.key) == b.fields.map(\.key) && a.fields.map(\.value) == b.fields.map(\.value)
    }

    public enum Severity: Sendable { case error, warning, info, debug, none }

    public var severity: Severity {
        switch level?.lowercased() {
        case "error", "err", "fatal", "critical", "crit", "severe": return .error
        case "warn", "warning": return .warning
        case "info", "notice", "log": return .info
        case "debug", "trace", "verbose": return .debug
        default: return .none
        }
    }

    /// Short time for the row: "08:38:42.123" from an ISO time; the full value stays in `time`.
    public var shortTime: String? {
        guard var t = time else { return nil }
        if let r = t.range(of: "T") ?? t.range(of: " ") { t = String(t[r.upperBound...]) }
        if t.hasSuffix("Z") { t.removeLast() }
        if let plus = t.firstIndex(where: { $0 == "+" }) { t = String(t[..<plus]) }
        return String(t.prefix(12))
    }

    static let timeKeys = ["@timestamp", "timestamp", "time", "ts", "date", "datetime", "written_at"]
    static let levelKeys = ["level", "severity", "log.level", "lvl", "loglevel", "levelname", "msg_level"]
    static let messageKeys = ["msg", "message", "log", "text", "event"]

    public static func parse(_ raw: String) -> LogLine {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if let brace = line.firstIndex(of: "{"), line.hasSuffix("}"),
           let obj = try? JSONSerialization.jsonObject(with: Data(line[brace...].utf8)) as? [String: Any] {
            var flat: [(String, String)] = []
            flatten(obj, prefix: "", into: &flat)
            var time: String?, level: String?, message: String?
            var rest: [(key: String, value: String)] = []
            for (k, v) in flat {
                let lk = k.lowercased()
                if time == nil, timeKeys.contains(lk) { time = v; continue }
                if level == nil, levelKeys.contains(lk) { level = levelName(v); continue }
                if message == nil, messageKeys.contains(lk) { message = v; continue }
                rest.append((k, v))
            }
            let prefix = String(line[..<brace]).trimmingCharacters(in: .whitespaces)
            var out = parseText(prefix)
            out.time = time ?? out.time
            out.level = level ?? out.level
            out.message = message ?? (prefix.isEmpty ? "" : out.message)
            if out.message.isEmpty, let first = rest.first { out.message = "\(first.key)=\(first.value)" }
            out.fields = rest
            out.raw = raw
            return out
        }
        var out = parseText(line)
        out.raw = raw
        return out
    }

    /// Pino-style numeric levels.
    static func levelName(_ v: String) -> String {
        switch Int(v) {
        case .some(let n) where n >= 50: return "error"
        case .some(let n) where n >= 40: return "warn"
        case .some(let n) where n >= 30: return "info"
        case .some: return "debug"
        case .none: return v
        }
    }

    static let timeRegex = try! NSRegularExpression(
        pattern: #"^\[?(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?)\]?\s*"#)
    static let levelRegex = try! NSRegularExpression(
        pattern: #"^\[?(FATAL|ERROR|ERR|WARN|WARNING|INFO|DEBUG|TRACE)\]?:?\s+"#, options: [.caseInsensitive])

    static func parseText(_ line: String) -> LogLine {
        var rest = line
        var time: String?, level: String?
        let ns = rest as NSString
        if let m = timeRegex.firstMatch(in: rest, range: NSRange(location: 0, length: ns.length)) {
            time = ns.substring(with: m.range(at: 1))
            rest = ns.substring(from: m.range.location + m.range.length)
        }
        let ns2 = rest as NSString
        if let m = levelRegex.firstMatch(in: rest, range: NSRange(location: 0, length: ns2.length)) {
            level = ns2.substring(with: m.range(at: 1)).lowercased()
            rest = ns2.substring(from: m.range.location + m.range.length)
        }
        return LogLine(time: time, level: level, message: rest, fields: [], raw: line)
    }

    static func flatten(_ obj: [String: Any], prefix: String, into out: inout [(String, String)]) {
        for k in obj.keys.sorted() {
            let key = prefix.isEmpty ? k : prefix + "." + k
            switch obj[k] {
            case let d as [String: Any]: flatten(d, prefix: key, into: &out)
            case let s as String: out.append((key, s))
            case let n as NSNumber: out.append((key, n.stringValue))
            case is NSNull: out.append((key, "null"))
            case let v?:
                let data = (try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys])) ?? Data()
                out.append((key, String(decoding: data, as: UTF8.self)))
            case nil: break
            }
        }
    }
}

/// Splits a line of code into coloured pieces (keywords, strings, comments, numbers, types). Not a parser: good
/// enough to read a few lines of TypeScript, Java, Swift, Kotlin, Go, Python or SQL.
public enum CodeTokens {
    public enum Kind: Sendable { case plain, keyword, string, comment, number, type }

    static let keywords: Set<String> = [
        "abstract", "and", "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "def", "default",
        "defer", "delete", "do", "elif", "else", "enum", "export", "extends", "false", "final", "finally", "for", "from",
        "func", "function", "go", "guard", "if", "implements", "import", "in", "instanceof", "interface", "is", "let",
        "new", "nil", "none", "not", "null", "or", "override", "package", "private", "protected", "public", "return",
        "self", "static", "struct", "super", "switch", "this", "throw", "throws", "true", "try", "typeof", "undefined",
        "val", "var", "void", "while", "with", "yield", "fun", "readonly",
    ]
    /// SQL words, only when written in capitals (lowercase `set`, `order`… are usually names in code).
    static let sqlKeywords: Set<String> = [
        "SELECT", "FROM", "WHERE", "UPDATE", "SET", "INSERT", "INTO", "VALUES", "DELETE", "JOIN", "LEFT", "INNER", "ON",
        "GROUP", "BY", "ORDER", "LIMIT", "AND", "OR", "NOT", "NULL", "IS", "IN", "AS", "COUNT", "DISTINCT", "HAVING",
    ]

    /// `inBlock`: inside a /* */ comment carried over from the previous line.
    public static func tokens(_ line: String, hashComments: Bool, inBlock: inout Bool) -> [(text: String, kind: Kind)] {
        var out: [(text: String, kind: Kind)] = []
        let c = Array(line)
        var i = 0
        var plain = ""
        func add(_ t: String, _ k: Kind) { out.append((text: t, kind: k)) }
        func flush() { if !plain.isEmpty { add(plain, .plain); plain = "" } }
        func peek(_ k: Int) -> Character? { i + k < c.count ? c[i + k] : nil }
        while i < c.count {
            if inBlock {
                var j = i
                while j < c.count, !(c[j] == "*" && j + 1 < c.count && c[j + 1] == "/") { j += 1 }
                let end = min(j + 2, c.count)
                add(String(c[i..<end]), .comment)
                if j < c.count { inBlock = false }
                i = end
                continue
            }
            let ch = c[i]
            if (ch == "/" && peek(1) == "/") || (hashComments && ch == "#") || (ch == "-" && peek(1) == "-" && !hashComments && peek(2) == " ") {
                flush(); add(String(c[i...]), .comment); break
            }
            if ch == "/" && peek(1) == "*" { flush(); inBlock = true; continue }
            if ch == "\"" || ch == "'" || ch == "`" {
                flush()
                var j = i + 1
                while j < c.count, c[j] != ch { j += c[j] == "\\" ? 2 : 1 }
                let end = min(j + 1, c.count)
                add(String(c[i..<end]), .string); i = end; continue
            }
            if ch.isNumber {
                flush()
                var j = i
                while j < c.count, c[j].isHexDigit || c[j] == "." || c[j] == "_" || c[j] == "x" { j += 1 }
                add(String(c[i..<j]), .number); i = j; continue
            }
            if ch.isLetter || ch == "_" || ch == "$" || ch == "@" {
                flush()
                var j = i
                while j < c.count, c[j].isLetter || c[j].isNumber || c[j] == "_" || c[j] == "$" || c[j] == "@" { j += 1 }
                let word = String(c[i..<j])
                let kind: Kind
                if keywords.contains(word) || sqlKeywords.contains(word) {
                    kind = .keyword
                } else if word.first?.isUppercase == true && word.count > 1 {
                    kind = .type
                } else {
                    kind = .plain
                }
                add(word, kind); i = j; continue
            }
            plain.append(ch); i += 1
        }
        flush()
        return out
    }

    public static func hashComments(file: String?) -> Bool {
        let ext = ((file ?? "") as NSString).pathExtension.lowercased()
        return ["py", "sh", "bash", "zsh", "rb", "yml", "yaml", "toml", "properties", "conf", "r"].contains(ext)
    }
}
