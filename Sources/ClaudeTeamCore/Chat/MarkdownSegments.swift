import Foundation

/// Tách tin nhắn markdown thành các đoạn văn, khối code (```) và bảng (| a | b | + dòng |---|) để hiển thị riêng.
public struct MarkdownSegment: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable { case text, code, table }
    public var id: Int
    public var kind: Kind
    public var content: String
    public var language: String?
    /// Bảng: dòng đầu là tiêu đề, các dòng sau là dữ liệu (mỗi dòng cùng số ô với tiêu đề).
    public var rows: [[String]] = []

    public static func split(_ text: String) -> [MarkdownSegment] {
        var out: [MarkdownSegment] = []
        var buf: [Substring] = []
        var inCode = false
        var lang: String?

        func flush(_ kind: Kind) {
            let content = buf.joined(separator: "\n")
            buf.removeAll()
            if kind == .text && content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            out.append(MarkdownSegment(id: out.count, kind: kind,
                                       content: kind == .text ? content.trimmingCharacters(in: .newlines) : content,
                                       language: kind == .code ? lang : nil))
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flush(.code); inCode = false; lang = nil
                } else {
                    flush(.text); inCode = true
                    let l = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    lang = l.isEmpty ? nil : l
                }
                i += 1
                continue
            }
            // Bảng: một dòng có "|" ngay trên dòng phân cách |---|:--:|.
            if !inCode, trimmed.contains("|"), i + 1 < lines.count, isSeparator(lines[i + 1]) {
                let header = cells(trimmed)
                var rows = [header]
                var raw = [line, lines[i + 1]]
                var j = i + 2
                while j < lines.count {
                    let t = lines[j].trimmingCharacters(in: .whitespaces)
                    guard t.contains("|"), !t.isEmpty else { break }
                    var r = cells(t)
                    if r.count < header.count { r += Array(repeating: "", count: header.count - r.count) }
                    rows.append(Array(r.prefix(header.count)))
                    raw.append(lines[j])
                    j += 1
                }
                flush(.text)
                out.append(MarkdownSegment(id: out.count, kind: .table, content: raw.joined(separator: "\n"), rows: rows))
                i = j
                continue
            }
            buf.append(line)
            i += 1
        }
        // Khối code chưa đóng (đang stream) vẫn hiện như code.
        flush(inCode ? .code : .text)
        return out
    }

    /// |---|:---:|---: (có hoặc không có | ở hai đầu, ít nhất một cột).
    static func isSeparator(_ line: Substring) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-") else { return false }
        let parts = cells(t)
        return !parts.isEmpty && parts.allSatisfy { p in
            !p.isEmpty && p.allSatisfy { $0 == "-" || $0 == ":" } && p.contains("-")
        }
    }

    /// Ô của một dòng bảng; bỏ | ở hai đầu, giữ \| trong ô.
    static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        var out: [String] = []
        var cur = ""
        var prev: Character = " "
        for c in t {
            if c == "|" && prev != "\\" {
                out.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""
            } else if c == "|" {
                cur.removeLast(); cur.append(c)
            } else {
                cur.append(c)
            }
            prev = c
        }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out
    }
}
