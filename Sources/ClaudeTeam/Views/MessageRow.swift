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

/// A Markdown table: bold header, lines between rows, inline Markdown in cells (`code`, **bold**, links).
/// Wide tables scroll sideways; the menu copies the table as Markdown.
struct MarkdownTable: View {
    let rows: [[String]]
    let source: String

    private static func cell(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                if let header = rows.first {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, h in
                            Text(Self.cell(h)).scaledFont(size: 12, weight: .semibold)
                        }
                    }
                    Divider()
                }
                ForEach(Array(rows.dropFirst().enumerated()), id: \.offset) { n, row in
                    if n > 0 { Divider().opacity(0.5) }
                    GridRow(alignment: .top) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, c in
                            Text(Self.cell(c))
                                .scaledFont(size: 12)
                                .frame(maxWidth: 360, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .textSelection(.enabled)
            .padding(8)
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.07)))
        .contextMenu {
            Button("Copy Table") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(source, forType: .string)
            }
        }
    }
}
