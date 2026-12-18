import AppKit
import SwiftUI
import ClaudeTeamCore

/// The failed request's logs lined up with those of a good request: − only the good one logged it, + only the failed
/// one, ~ the same line with other values. Runs of equal lines fold; the first place they part is marked.
struct LogCompareBox: View {
    let compare: IncidentLogCompare
    @State private var showAll = false

    private enum Item: Hashable {
        case row(Int)
        case gap(from: Int, count: Int)
    }

    /// Rows to show: every row that differs, one equal row around it, the rest folded into "n same lines".
    private func items(_ rows: [LogDiff.Row]) -> [Item] {
        if showAll || rows.count <= 8 { return rows.indices.map { .row($0) } }
        let differs = rows.map { $0.kind != .same }
        var keep = differs
        for (k, d) in differs.enumerated() where d {
            if k > 0 { keep[k - 1] = true }
            if k + 1 < rows.count { keep[k + 1] = true }
        }
        var out: [Item] = []
        var k = 0
        while k < rows.count {
            if keep[k] {
                out.append(.row(k))
                k += 1
            } else {
                var e = k
                while e < rows.count, !keep[e] { e += 1 }
                out.append(.gap(from: k, count: e - k))
                k = e
            }
        }
        return out
    }

    private static func mark(_ kind: LogDiff.Kind) -> (String, Color) {
        switch kind {
        case .same: return (" ", .secondary)
        case .changed: return ("~", .orange)
        case .onlyGood: return ("−", .green)
        case .onlyBad: return ("+", .red)
        }
    }

    var body: some View {
        let result = LogDiff.align(good: compare.good, bad: compare.bad)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.left.arrow.right").scaledFont(size: 10).foregroundStyle(.secondary)
                Text("Compared with a good request").scaledFont(size: 10, weight: .semibold).foregroundStyle(.secondary)
                Spacer(minLength: 4)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("− only in " + (compare.goodLabel ?? "the good request")).foregroundStyle(.green)
                Text("+ only in " + (compare.badLabel ?? "this request")).foregroundStyle(.red)
            }
            .scaledFont(size: 10, design: .monospaced)
            .fixedSize(horizontal: false, vertical: true)
            if let n = compare.note {
                Text(n).scaledFont(size: 12, weight: .medium).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if result.split == nil {
                Text("The two requests logged the same lines.").scaledFont(size: 11).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                ForEach(items(result.rows), id: \.self) { item in
                    switch item {
                    case .row(let k):
                        row(result.rows[k], isSplit: k == result.split)
                    case .gap(_, let count):
                        Text("⋯ \(count) same \(count == 1 ? "line" : "lines")")
                            .scaledFont(size: 10)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 16)
                            .contentShape(Rectangle())
                            .onTapGesture { showAll = true }
                            .help("Show every line")
                    }
                }
            }
            if result.rows.count > 8 {
                Button(showAll ? "Fold equal lines" : "Show all \(result.rows.count) lines") { showAll.toggle() }
                    .buttonStyle(.link)
                    .scaledFont(size: 11)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }

    private func row(_ r: LogDiff.Row, isSplit: Bool) -> some View {
        let (sign, color) = Self.mark(r.kind)
        let text = LogDiff.message(r.bad ?? r.good ?? "")
        return VStack(alignment: .leading, spacing: 2) {
            if isSplit {
                Text("THEY PART HERE")
                    .scaledFont(size: 9, weight: .bold)
                    .foregroundStyle(.red)
                    .padding(.leading, 16)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(sign).scaledFont(size: 11, weight: .bold, design: .monospaced).foregroundStyle(color).frame(width: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(text)
                        .scaledFont(size: 11, design: .monospaced)
                        .foregroundStyle(r.kind == .same ? .secondary : .primary)
                        .lineLimit(isSplit ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if r.kind == .changed, let g = r.good {
                        Text("good: " + LogDiff.message(g))
                            .scaledFont(size: 10, design: .monospaced)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 3).fill(isSplit ? Color.red.opacity(0.12) : (r.kind == .same ? Color.clear : color.opacity(0.07))))
        .help((r.good.map { "Good: \($0)\n" } ?? "") + (r.bad.map { "Failed: \($0)" } ?? ""))
    }
}

extension IncidentCheckVerdict {
    var color: Color {
        switch self {
        case .holds: return .green
        case .broken: return .red
        case .open: return .orange
        }
    }

    var icon: String {
        switch self {
        case .holds: return "checkmark.circle.fill"
        case .broken: return "xmark.octagon.fill"
        case .open: return "circle.dashed"
        }
    }
}

/// What was done to try to break the root cause (Challenge It), one line each.
struct ChecksList: View {
    let checks: [IncidentCheck]

    private func text(_ c: IncidentCheck) -> String {
        c.claim + (c.evidence.map { "\n" + $0 } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("DID WE CHECK?").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
                Spacer()
                Button("Copy All") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(checks.map(text).joined(separator: "\n\n"), forType: .string)
                }
                .buttonStyle(.link)
                .scaledFont(size: 11)
            }
            ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: c.verdict.icon).scaledFont(size: 11).foregroundStyle(c.verdict.color)
                        .help(c.verdict.label)
                    // The whole text, selectable (a clamped text cannot be selected and copied).
                    VStack(alignment: .leading, spacing: 2) {
                        SelectableText(text: c.claim, font: .systemFont(ofSize: 12), markdown: true, fillWidth: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let e = c.evidence {
                            SelectableText(text: e, font: .systemFont(ofSize: 11), markdown: true, fillWidth: true, color: .secondaryLabelColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contextMenu {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text(c), forType: .string)
                    }
                }
            }
        }
    }
}
