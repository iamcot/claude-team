import AppKit
import SwiftUI
import ClaudeTeamCore

struct MessageRow: View {
    let item: ChatItem
    /// Last item of the chat: its tool calls stay open; earlier groups fold into one line.
    var isLast: Bool = false
    let onDecide: (String, PermissionChoice) -> Void
    var onOpenThread: ((String) -> Void)? = nil

    var body: some View {
        switch item.kind {
        case .user:
            HStack {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 6) {
                    if !item.attachments.isEmpty { SentAttachments(paths: item.attachments) }
                    if !item.text.isEmpty {
                        SelectableText(text: item.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.16)))
                    }
                }
                .layoutPriority(1)
            }
        case .assistant:
            AssistantMessage(item: item, isLast: isLast)
        case .permission:
            if let ask = item.permission {
                PermissionCard(ask: ask, outcome: item.permissionOutcome, onDecide: onDecide)
            }
        case .threadReport:
            // Gray bubble on the left, not full width: easy to tell apart from the user's (right, accent) bubbles.
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Report from \(item.attributes["title"] ?? "thread")", systemImage: "doc.text")
                        .scaledFont(size: 12, weight: .semibold)
                        .foregroundStyle(.secondary)
                    if !item.text.isEmpty {
                        MarkdownBody(text: item.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let id = item.attributes["id"], let open = onOpenThread {
                        Button("Open thread") { open(id) }
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12)))
                .layoutPriority(1)
                Spacer(minLength: 60)
            }
        case .handoff:
            NoticeBox(icon: "arrow.triangle.2.circlepath", title: "Session handoff", text: item.text, tint: .purple)
        case .info:
            Text(item.text)
                .scaledFont(size: 10)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        case .error:
            NoticeBox(icon: "exclamationmark.triangle.fill", title: "Error", text: item.text, tint: .orange)
        }
    }
}

struct AssistantMessage: View {
    let item: ChatItem
    var isLast: Bool = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarkdownBody(text: item.text)
            if !item.toolCalls.isEmpty {
                ToolCallsView(calls: item.toolCalls, active: isLast)
                    .padding(.top, item.text.isEmpty ? 0 : 4)
            }
            if !item.streaming {
                // Files the turn hands over: images as thumbnails (click opens them), other files as chips
                // (click shows them in Finder).
                let files = Attachments.shared(text: item.text, toolCalls: item.toolCalls) { p in
                    var dir: ObjCBool = false
                    return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && !dir.boolValue
                }
                if !files.isEmpty { SentAttachments(paths: files, alignment: .leading) }
            }
            if item.streaming && item.text.isEmpty && item.toolCalls.isEmpty {
                ProgressView().controlSize(.small)
            }
            if !item.text.isEmpty && !item.streaming {
                CopyButton(text: item.text).opacity(hovering ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hovering = $0 }
    }
}

struct ToolCallsView: View {
    let calls: [ToolCallItem]
    /// True while this is the newest group; once something newer appears it folds to one summary line.
    var active: Bool = true
    @State private var expanded: Bool? = nil
    private var isExpanded: Bool { expanded ?? active }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                expanded = !isExpanded
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    Text(calls.count == 1 ? "1 tool call" : "\(calls.count) tool calls")
                }
                .scaledFont(size: 10)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            if isExpanded {
                ForEach(Array(calls.enumerated()), id: \.offset) { _, c in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        statusIcon(c.status)
                        Text(ToolSummary.displayName(c.name))
                            .scaledFont(size: 11, weight: .semibold, design: .monospaced)
                        Text(c.summary)
                            .scaledFont(size: 11, design: .monospaced)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
    }

    @ViewBuilder
    private func statusIcon(_ s: ToolCallItem.Status) -> some View {
        switch s {
        case .running: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark.circle").foregroundStyle(.green).scaledFont(size: 10)
        case .error: Image(systemName: "xmark.circle").foregroundStyle(.red).scaledFont(size: 10)
        }
    }
}

struct PermissionCard: View {
    let ask: PermissionAsk
    let outcome: PermissionOutcome?
    let onDecide: (String, PermissionChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                Text("Claude wants to use \(ask.toolName)")
                    .scaledFont(size: 12, weight: .semibold)
                Spacer()
            }
            if !ask.summary.isEmpty {
                SelectableText(text: ask.summary, font: .monospacedSystemFont(ofSize: 11, weight: .regular), fillWidth: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let outcome {
                Text(outcome.label).scaledFont(size: 10).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Button("Allow") { onDecide(ask.id, .allowOnce) }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                    Button("Always allow \(ToolRule.label(ask.rules))") { onDecide(ask.id, .allowAlways) }
                        .buttonStyle(.bordered)
                    Button("Deny") { onDecide(ask.id, .deny) }
                        .buttonStyle(.bordered)
                        .tint(.red)
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.yellow.opacity(outcome == nil ? 0.2 : 0.08)))
    }
}

struct NoticeBox: View {
    let icon: String
    let title: String
    let text: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(tint)
            if !text.isEmpty {
                SelectableText(text: text, markdown: true, fillWidth: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.1)))
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .scaledFont(size: 11)
                .foregroundStyle(copied ? Color.green : Color.secondary)
        }
        .buttonStyle(.plain)
        .help("Copy message")
    }
}

/// Markdown of a message: paragraphs, code blocks and tables.
struct MarkdownBody: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(MarkdownSegment.split(text)) { seg in
                switch seg.kind {
                case .text:
                    SelectableText(text: seg.content, markdown: true, fillWidth: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code:
                    SelectableText(text: seg.content, font: .monospacedSystemFont(ofSize: 12, weight: .regular), fillWidth: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
                case .table:
                    MarkdownTable(rows: seg.rows, source: seg.content)
                }
            }
        }
    }
}

/// A Markdown table: bold header, lines between rows, inline Markdown in cells (`code`, **bold**, links). Columns share
/// the width (short columns keep their natural width, long ones wrap), every row is as tall as its tallest cell, and
/// the text can be selected and copied. The menu copies the table as Markdown.
struct MarkdownTable: View {
    let rows: [[String]]
    let source: String
    @Environment(\.textScale) private var scale

    private static let pad: CGFloat = 14

    /// Rough width of a cell's text on one line (Markdown marks removed).
    private static func natural(_ s: String, bold: Bool, scale: CGFloat) -> CGFloat {
        var t = s.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
        if let r = try? NSRegularExpression(pattern: #"\[([^\]]*)\]\([^)]*\)"#) {
            t = r.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "$1")
        }
        let font = NSFont.systemFont(ofSize: (12 * scale).rounded(), weight: bold ? .semibold : .regular)
        return ceil((t as NSString).size(withAttributes: [.font: font]).width * 1.06) + 4
    }

    /// The longest word: a column is never narrower than this (up to a limit).
    private static func minimum(_ s: String, scale: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: (12 * scale).rounded())
        let word = s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(ceil(word) + 4, 110)
    }

    var body: some View {
        let columns = rows.first?.count ?? 0
        let natural = (0..<columns).map { c in
            (rows.enumerated().map { Self.natural($1[c], bold: $0 == 0, scale: scale) }.max() ?? 0) + Self.pad
        }
        let minimum = (0..<columns).map { c in
            (rows.map { Self.minimum($0[c], scale: scale) }.max() ?? 0) + Self.pad
        }
        return TableLayout(natural: natural, minimum: minimum) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                    SelectableText(text: cell, font: .systemFont(ofSize: 12, weight: r == 0 ? .semibold : .regular), markdown: true, fillWidth: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, Self.pad)
                        .padding(.vertical, 4)
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                        .overlay(alignment: .bottom) {
                            if r < rows.count - 1 { Divider().opacity(r == 0 ? 1 : 0.4) }
                        }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.07)))
        .contextMenu {
            Button("Copy Table") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(source, forType: .string)
            }
        }
    }
}

/// Lays the cells of a table out row by row: `natural[c]` is the width column c would like, `minimum[c]` the least it
/// may get. When the columns do not fit, narrow ones keep their width and the wide ones share what is left.
struct TableLayout: Layout {
    let natural: [CGFloat]
    let minimum: [CGFloat]

    private var columns: Int { natural.count }

    /// Never adds up to more than `total` (as long as the table has room for a letter per column): a table wider than
    /// the chat column would widen the whole message list and cut every message off on both sides.
    private func widths(_ total: CGFloat) -> [CGFloat] {
        guard columns > 0 else { return [] }
        if natural.reduce(0, +) <= total { return natural }
        let least = (0..<columns).map { min(minimum[$0], natural[$0]) }
        let sum = least.reduce(0, +)
        // Many columns: even the longest words do not fit side by side, so all columns shrink and long words break.
        if sum >= total { return least.map { max(24, ($0 * total / sum).rounded(.down)) } }
        var result = least
        var open = Set(0..<columns)
        var left = total
        while !open.isEmpty {
            let share = left / CGFloat(open.count)
            // Columns that need less than an equal share keep their natural width; columns whose longest word needs
            // more get that word's width. The others share what is left.
            let small = open.filter { natural[$0] <= share }
            let fixed = small.isEmpty ? open.filter { least[$0] > share } : small
            if fixed.isEmpty {
                for c in open { result[c] = share }
                break
            }
            for c in fixed {
                result[c] = small.isEmpty ? least[c] : natural[c]
                left -= result[c]
                open.remove(c)
            }
        }
        return result
    }

    private func rowHeights(_ subviews: Subviews, _ widths: [CGFloat]) -> [CGFloat] {
        guard columns > 0 else { return [] }
        return stride(from: 0, to: subviews.count, by: columns).map { start in
            (0..<columns).compactMap { c in
                start + c < subviews.count
                    ? subviews[start + c].sizeThatFits(ProposedViewSize(width: widths[c], height: nil)).height : nil
            }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total: CGFloat = {
            guard let w = proposal.width, w.isFinite else { return natural.reduce(0, +) }
            return w
        }()
        let w = widths(total)
        return CGSize(width: w.reduce(0, +), height: rowHeights(subviews, w).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let w = widths(bounds.width)
        let heights = rowHeights(subviews, w)
        var y = bounds.minY
        for (r, h) in heights.enumerated() {
            var x = bounds.minX
            for c in 0..<columns where r * columns + c < subviews.count {
                subviews[r * columns + c].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                                proposal: ProposedViewSize(width: w[c], height: h))
                x += w[c]
            }
            y += h
        }
    }
}

/// Always exactly as wide as the space it is given, even when a row inside wants more: the wide row then runs off the
/// right edge by itself instead of widening the message list (which cut every message off on both sides).
struct FitWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(proposal)
        guard let w = proposal.width, w.isFinite else { return size }
        return CGSize(width: w, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: proposal.height))
    }
}
