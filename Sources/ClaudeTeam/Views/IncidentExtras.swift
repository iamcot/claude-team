import SwiftUI
import ClaudeTeamCore

/// The steps on one time axis: a bar per step from its first to its last log line, so the slow hop and the long
/// silence stand out. A step with no trace (`not_found`) is a dashed bar from the step before it to the end: how long
/// nothing came. Steps from another team are dashed: their clock may not match ours.
struct TimelineMap: View {
    let steps: [IncidentStep]
    let bars: [IncidentTimeline.Bar]
    let selected: Int?
    let width: CGFloat
    let select: (Int) -> Void

    private static let labelWidth: CGFloat = 96
    private static let valueWidth: CGFloat = 70

    private static let clockFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    private var start: Date { bars.map(\.start).min() ?? Date() }
    private var end: Date { bars.map(\.end).max() ?? start }
    private var span: TimeInterval { max(end.timeIntervalSince(start), 0.001) }
    private var track: CGFloat { max(60, width - Self.labelWidth - Self.valueWidth - 20) }

    private func bar(_ order: Int) -> IncidentTimeline.Bar? { bars.first { $0.order == order } }

    /// Where the step before this one ended (the latest end among earlier steps).
    private func previousEnd(_ order: Int) -> Date? {
        bars.filter { $0.order < order }.map(\.end).max()
    }

    private func x(_ d: Date) -> CGFloat {
        min(track - 4, max(0, CGFloat(d.timeIntervalSince(start) / span) * track))
    }

    private func value(_ s: IncidentStep) -> String {
        if let b = bar(s.order) { return IncidentTimeline.format(b.duration) }
        if s.status == .notFound, let from = previousEnd(s.order) { return "none · " + IncidentTimeline.format(end.timeIntervalSince(from)) }
        return "no time"
    }

    private func help(_ s: IncidentStep) -> String {
        var parts = ["\(s.order). \(s.title) (\(s.status.label))"]
        if let b = bar(s.order) {
            parts.append("starts +\(IncidentTimeline.format(b.start.timeIntervalSince(start))), takes \(IncidentTimeline.format(b.duration))")
        } else if s.status == .notFound, let from = previousEnd(s.order) {
            parts.append("no trace for \(IncidentTimeline.format(end.timeIntervalSince(from))) after the step before it")
        }
        if let t = s.team { parts.append("times from \(t): their clock may differ") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Color.clear.frame(width: Self.labelWidth, height: 1)
                HStack {
                    Text(Self.clockFormat.string(from: start) + " UTC")
                    Spacer(minLength: 4)
                    Text("+" + IncidentTimeline.format(span))
                }
                .scaledFont(size: 9, design: .monospaced)
                .foregroundStyle(.secondary)
                .frame(width: track)
            }
            ForEach(steps.sorted { $0.order < $1.order }, id: \.order) { s in
                row(s)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ s: IncidentStep) -> some View {
        let on = s.order == selected
        let color = s.status.color
        return HStack(spacing: 8) {
            Text("\(s.order). \(s.label ?? s.title)")
                .scaledFont(size: 10, weight: on ? .semibold : .regular)
                .foregroundStyle(on ? .primary : .secondary)
                .lineLimit(1)
                .frame(width: Self.labelWidth, alignment: .leading)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.07))
                if let b = bar(s.order) {
                    let from = x(b.start)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color.opacity(on ? 0.8 : 0.5))
                        .overlay(RoundedRectangle(cornerRadius: 3)
                            .stroke(color, style: StrokeStyle(lineWidth: on ? 1.5 : 1, dash: s.isExternal ? [3, 2] : [])))
                        .frame(width: max(4, min(track - from, CGFloat(b.duration / span) * track)), height: 12)
                        .offset(x: from)
                } else if s.status == .notFound, let prev = previousEnd(s.order) {
                    let from = x(prev)
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(color, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .frame(width: max(4, track - from), height: 12)
                        .offset(x: from)
                }
            }
            .frame(width: track, height: 14, alignment: .leading)
            Text(value(s))
                .scaledFont(size: 10, design: .monospaced)
                .foregroundStyle(s.status == .notFound || s.status == .failed ? color : Color.secondary)
                .lineLimit(1)
                .frame(width: Self.valueWidth, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture { select(s.order) }
        .accessibilityAddTraits(.isButton)
        .help(help(s))
    }
}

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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("DID WE CHECK?").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
            ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: c.verdict.icon).scaledFont(size: 11).foregroundStyle(c.verdict.color)
                        .help(c.verdict.label)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.claim).scaledFont(size: 12).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        if let e = c.evidence {
                            Text(e).scaledFont(size: 11).foregroundStyle(.secondary).lineLimit(2).help(e).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
