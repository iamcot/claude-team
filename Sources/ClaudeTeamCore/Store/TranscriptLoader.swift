import Foundation

public enum TranscriptRole: String, Equatable {
    case user, assistant
    /// Tin `[thread-report id=… title=… status=…]` do app gửi vào orchestrator.
    case threadReport
    /// Tin `[handoff]…[/handoff]` mở phiên mới.
    case handoff
}

public struct TranscriptToolUse: Equatable {
    public var id: String?
    public var name: String
    /// Input gốc dạng JSON text gọn (để UI tóm tắt tham số).
    public var inputJSON: String
}

public struct TranscriptEntry: Equatable {
    public var role: TranscriptRole
    public var text: String
    public var toolUses: [TranscriptToolUse]
    public var timestamp: Date?
    /// Chỉ dùng cho `threadReport`: các thuộc tính trong tiêu đề (id, title, status…).
    public var attributes: [String: String]

    public init(role: TranscriptRole, text: String, toolUses: [TranscriptToolUse] = [],
                timestamp: Date? = nil, attributes: [String: String] = [:]) {
        self.role = role; self.text = text; self.toolUses = toolUses
        self.timestamp = timestamp; self.attributes = attributes
    }
}

/// Đọc transcript JSONL của Claude Code (chỉ đọc) ở `~/.claude/projects/<cwd-mã-hoá>/<sessionId>.jsonl`.
public enum TranscriptLoader {

    public static var defaultProjectsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    }

    /// Tên thư mục Claude Code đặt cho một cwd: mọi ký tự không phải chữ/số ASCII thành `-`.
    /// (Cwd dài quá 200 ký tự thì Claude Code cắt + thêm hash; vì vậy `find` tìm theo sessionId, không dựa vào hàm này.)
    public static func encodeCwd(_ cwd: String) -> String {
        String(cwd.unicodeScalars.map { s in
            let isAlnum = (s.value >= 48 && s.value <= 57) || (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122)
            return isAlnum ? Character(s) : "-"
        })
    }

    /// Tìm `<root>/*/<sessionId>.jsonl`. Nếu có nhiều file trùng, lấy file mới sửa nhất.
    public static func find(sessionId: String, projectsRoot: URL = defaultProjectsRoot) -> URL? {
        // Chặn session id lạ kiểu "../x".
        guard !sessionId.isEmpty, !sessionId.contains("/"), !sessionId.contains("..") else { return nil }
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: projectsRoot, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return nil
        }
        var best: (url: URL, mtime: Date)?
        for d in dirs {
            let f = d.appendingPathComponent("\(sessionId).jsonl")
            guard fm.fileExists(atPath: f.path) else { continue }
            let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if best == nil || m > best!.mtime { best = (f, m) }
        }
        return best?.url
    }

    /// Tìm rồi đọc transcript; không thấy thì trả mảng rỗng.
    public static func load(sessionId: String, projectsRoot: URL = defaultProjectsRoot) -> [TranscriptEntry] {
        guard let url = find(sessionId: sessionId, projectsRoot: projectsRoot) else { return [] }
        return load(url: url)
    }

    public static func load(url: URL) -> [TranscriptEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return parse(data: data)
    }

    public static func parse(data: Data) -> [TranscriptEntry] {
        var entries: [TranscriptEntry] = []
        // Dòng JSONL có thể rất dài; tách theo byte 0x0A.
        for lineData in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(lineData))) as? [String: Any],
                  let type = obj["type"] as? String,
                  (obj["isMeta"] as? Bool) != true,
                  let message = obj["message"] as? [String: Any]
            else { continue } // dòng hỏng hoặc dòng nội bộ: bỏ qua
            let ts = (obj["timestamp"] as? String).flatMap(parseDate)

            switch type {
            case "user":
                guard let text = plainUserText(message["content"]) else { continue }
                if let e = userEntry(text: stripNow(text), timestamp: ts) { entries.append(e) }
            case "assistant":
                let (text, tools) = assistantParts(message["content"])
                if text.isEmpty && tools.isEmpty { continue }
                // Mỗi dòng assistant thường chỉ một block: gộp các dòng liền kề.
                // Text after tool calls starts a new entry so the UI keeps "text, tools, text, tools" in order.
                if var last = entries.last, last.role == .assistant, text.isEmpty || last.toolUses.isEmpty {
                    if !text.isEmpty { last.text += (last.text.isEmpty ? "" : "\n") + text }
                    last.toolUses += tools
                    entries[entries.count - 1] = last
                } else {
                    entries.append(TranscriptEntry(role: .assistant, text: text, toolUses: tools, timestamp: ts))
                }
            default:
                continue
            }
        }
        return entries
    }

    // MARK: - Nội bộ

    static func userEntry(text: String, timestamp: Date?) -> TranscriptEntry? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Internal messages Claude Code writes as "user" (background task results, slash commands, reminders).
        for tag in internalUserPrefixes where trimmed.hasPrefix(tag) { return nil }

        if trimmed.hasPrefix("[thread-report") {
            guard let close = trimmed.firstIndex(of: "]") else {
                return TranscriptEntry(role: .user, text: trimmed, timestamp: timestamp)
            }
            let header = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: "[thread-report".count)..<close])
            let body = String(trimmed[trimmed.index(after: close)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return TranscriptEntry(role: .threadReport, text: body, timestamp: timestamp,
                                   attributes: parseAttributes(header))
        }
        if trimmed.hasPrefix("[handoff]") {
            var body = String(trimmed.dropFirst("[handoff]".count))
            if let r = body.range(of: "[/handoff]", options: .backwards) { body = String(body[..<r.lowerBound]) }
            return TranscriptEntry(role: .handoff, text: body.trimmingCharacters(in: .whitespacesAndNewlines),
                                   timestamp: timestamp)
        }
        return TranscriptEntry(role: .user, text: WikiSkill.display(trimmed), timestamp: timestamp)
    }

    /// Text của tin người dùng; `nil` nếu là tool_result hoặc không có text.
    static let internalUserPrefixes = [
        "<task-notification", "<local-command", "<command-name", "<command-message", "<system-reminder",
        "<bash-input", "<bash-stdout", "<bash-stderr", "Caveat: The messages below",
    ]

    private static func plainUserText(_ content: Any?) -> String? {
        if let s = content as? String { return s }
        guard let blocks = content as? [[String: Any]] else { return nil }
        let texts = blocks.compactMap { b -> String? in
            (b["type"] as? String) == "text" ? b["text"] as? String : nil
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    private static func assistantParts(_ content: Any?) -> (String, [TranscriptToolUse]) {
        if let s = content as? String { return (s, []) }
        guard let blocks = content as? [[String: Any]] else { return ("", []) }
        var texts: [String] = []
        var tools: [TranscriptToolUse] = []
        for b in blocks {
            switch b["type"] as? String {
            case "text":
                if let t = b["text"] as? String, !t.isEmpty { texts.append(t) }
            case "tool_use":
                let input = b["input"] ?? [String: Any]()
                var json = "{}"
                if JSONSerialization.isValidJSONObject(input),
                   let d = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
                   let s = String(data: d, encoding: .utf8) { json = s }
                tools.append(TranscriptToolUse(id: b["id"] as? String, name: (b["name"] as? String) ?? "tool", inputJSON: json))
            default: break
            }
        }
        return (texts.joined(separator: "\n"), tools)
    }

    /// Bỏ dòng `[now …]` đầu tin người dùng.
    static func stripNow(_ text: String) -> String {
        guard text.hasPrefix("[now ") else { return text }
        guard let close = text.firstIndex(of: "]") else { return text }
        var rest = text[text.index(after: close)...]
        if rest.first == "\r" { rest = rest.dropFirst() }
        if rest.first == "\n" { rest = rest.dropFirst() }
        return String(rest)
    }

    /// `id=abc title="Sửa bug A" status=review_ready` → từng cặp. Giá trị có thể trong dấu nháy kép.
    private static func parseAttributes(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            var key = ""
            while i < chars.count, chars[i] != "=", !chars[i].isWhitespace { key.append(chars[i]); i += 1 }
            guard i < chars.count, chars[i] == "=" else { continue }
            i += 1
            var val = ""
            if i < chars.count, chars[i] == "\"" {
                i += 1
                while i < chars.count, chars[i] != "\"" { val.append(chars[i]); i += 1 }
                i += 1
            } else {
                while i < chars.count, !chars[i].isWhitespace { val.append(chars[i]); i += 1 }
            }
            if !key.isEmpty { out[key] = val }
        }
        return out
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
