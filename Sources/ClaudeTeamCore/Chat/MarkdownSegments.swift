import Foundation

/// Tách tin assistant thành đoạn chữ và khối code (```), để UI hiện code bằng font đơn cách.
public struct MarkdownSegment: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable { case text, code }
    public var id: Int
    public var kind: Kind
    public var content: String
    public var language: String?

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

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flush(.code); inCode = false; lang = nil
                } else {
                    flush(.text); inCode = true
                    let l = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    lang = l.isEmpty ? nil : l
                }
                continue
            }
            buf.append(line)
        }
        // Khối code chưa đóng (đang stream) vẫn hiện như code.
        flush(inCode ? .code : .text)
        return out
    }
}
