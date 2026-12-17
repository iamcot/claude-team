import SwiftUI
import ClaudeTeamCore

/// Log lines as rows: short time, a coloured level badge, the message (wrapped, two lines until opened). JSON lines are
/// taken apart; a click on a row shows its other fields. Long lists show the first rows and "Show all".
struct LogLines: View {
    let lines: [String]
    @State private var showAll = false
    @State private var open: Set<Int> = []

    private static let firstRows = 6

    var body: some View {
        let entries = lines.map(LogLine.parse)
        let shown = showAll ? entries : Array(entries.prefix(Self.firstRows))
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(shown.enumerated()), id: \.offset) { n, e in
                LogRow(entry: e, expanded: open.contains(n))
                    .contentShape(Rectangle())
                    .onTapGesture { if open.contains(n) { open.remove(n) } else { open.insert(n) } }
            }
            if entries.count > Self.firstRows {
                Button(showAll ? "Show less" : "Show all \(entries.count) lines") { showAll.toggle() }
                    .buttonStyle(.link)
                    .scaledFont(size: 11)
                    .padding(.top, 3)
            }
        }
    }
}

private struct LogRow: View {
    let entry: LogLine
    let expanded: Bool

    private var color: Color {
        switch entry.severity {
        case .error: return .red
        case .warning: return .orange
        case .info: return .blue
        case .debug, .none: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let t = entry.shortTime {
                    Text(t)
                        .scaledFont(size: 10, design: .monospaced)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(entry.time ?? "")
                }
                if let l = entry.level {
                    Text(l.uppercased())
                        .scaledFont(size: 9, weight: .bold, design: .monospaced)
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.15)))
                }
                Text(entry.message.isEmpty ? entry.raw : entry.message)
                    .scaledFont(size: 11, design: .monospaced)
                    .lineLimit(expanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                if !entry.fields.isEmpty {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .scaledFont(size: 8, weight: .semibold)
                        .foregroundStyle(.secondary)
                        .help(expanded ? "Hide fields" : "Show \(entry.fields.count) more fields")
                }
            }
            if expanded && !entry.fields.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(entry.fields.enumerated()), id: \.offset) { _, f in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(f.key)
                                .scaledFont(size: 10, design: .monospaced)
                                .foregroundStyle(.secondary)
                                .frame(width: 140, alignment: .leading)
                                .lineLimit(1)
                                .help(f.key)
                            Text(f.value)
                                .scaledFont(size: 10, design: .monospaced)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.leading, 12)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 4).fill(entry.severity == .error ? Color.red.opacity(0.07) : Color.clear))
    }
}

/// A few lines of code with syntax colours, line numbers (when the start line is known) and the line that matters
/// marked. Long lines scroll sideways instead of wrapping.
struct CodeLines: View {
    let lines: [String]
    let file: String?
    let startLine: Int?
    let mark: Int?

    private static func color(_ k: CodeTokens.Kind) -> Color? {
        switch k {
        case .plain: return nil
        case .keyword: return Color(nsColor: .systemPink)
        case .string: return Color(nsColor: .systemRed)
        case .comment: return Color(nsColor: .systemGray)
        case .number: return Color(nsColor: .systemOrange)
        case .type: return Color(nsColor: .systemTeal)
        }
    }

    private func highlighted() -> [AttributedString] {
        let hash = CodeTokens.hashComments(file: file)
        var inBlock = false
        return lines.map { line in
            var out = AttributedString()
            for t in CodeTokens.tokens(line, hashComments: hash, inBlock: &inBlock) {
                var piece = AttributedString(t.text)
                if let c = Self.color(t.kind) { piece.foregroundColor = c }
                out += piece
            }
            return out
        }
    }

    var body: some View {
        let rows = highlighted()
        let width = String((startLine ?? 0) + lines.count).count
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { n, text in
                    let number = startLine.map { $0 + n }
                    let marked = number != nil && number == mark
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let number {
                            Text(String(number).leftPad(width))
                                .scaledFont(size: 10, design: .monospaced)
                                .foregroundStyle(.secondary)
                        }
                        Text(text)
                            .scaledFont(size: 11, design: .monospaced)
                            .fixedSize(horizontal: true, vertical: false)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(marked ? Color.yellow.opacity(0.18) : Color.clear)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
    }
}

private extension String {
    func leftPad(_ n: Int) -> String { count >= n ? self : String(repeating: " ", count: n - count) + self }
}
