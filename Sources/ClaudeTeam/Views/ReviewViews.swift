import SwiftUI
import ClaudeTeamCore

/// One line under a thread in the list: "Review: Correct ✓ · Perf 1✗ · Sec ✓", red when a problem is proven.
struct ReviewBadge: View {
    let review: ThreadReview

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).scaledFont(size: 9)
            Text(text).lineLimit(1)
        }
        .scaledFont(size: 10, design: .monospaced)
        .foregroundStyle(color)
        .help("Checked by \(review.reviewerLabel)")
    }

    private var text: String {
        switch review.status {
        case .running: return "\(review.kind.runningLabel) (\(review.reviewerLabel))"
        case .failed: return "\(review.kind.title) did not finish"
        case .done: return review.badge
        }
    }

    private var icon: String {
        switch review.status {
        case .running: return review.kind == .review ? "eye" : "testtube.2"
        case .failed: return "exclamationmark.triangle"
        case .done: return review.broken.isEmpty ? "checkmark.seal" : "xmark.octagon"
        }
    }

    private var color: Color {
        switch review.status {
        case .running: return .secondary
        case .failed: return .orange
        case .done: return review.broken.isEmpty ? .secondary : .red
        }
    }
}

/// Under a thread's header: the review badge, and (expanded) every check by lens with its evidence and proof.
struct ReviewStrip: View {
    let review: ThreadReview
    @ObservedObject var manager: ThreadManager
    @ObservedObject var app: AppModel
    @State private var expanded = false
    @State private var sent = false

    /// A review shows its checks by lens; the other kinds list them all.
    private var groups: [ReviewLens] {
        let base = review.kind == .review ? review.lenses : []
        return base + ReviewLens.allCases.filter { l in !base.contains(l) && review.checks.contains { $0.lens == l } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").scaledFont(size: 9)
                        ReviewBadge(review: review)
                        if review.kind == .review && review.round > 1 {
                            Text("round \(review.round)").scaledFont(size: 10).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if review.status == .done && !review.broken.isEmpty {
                    Button(sent ? "Sent" : "Send Problems to Thread") {
                        sent = manager.sendReviewToWriter(review.kind, review.targetId)
                    }
                    .controlSize(.small)
                    .disabled(sent)
                    .help(review.kind == .mutation
                          ? "Ask this thread to add tests that catch these mutants."
                          : "Ask this thread to add each proof as a test, see it fail, then fix the code.")
                }
                Button { app.selectedThreadId = review.reviewerId } label: { Image(systemName: "eye") }
                    .buttonStyle(.plain)
                    .help("Open the thread that ran this check")
            }
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if review.checks.isEmpty {
                            Text(review.status == .running ? "Still running." : "Nothing was recorded.")
                                .scaledFont(size: 11).foregroundStyle(.secondary)
                        }
                        ForEach(groups, id: \.self) { lens in
                            let checks = review.checks(lens)
                            if !checks.isEmpty {
                                VStack(alignment: .leading, spacing: 5) {
                                    if review.kind == .review {
                                        Text(lens.title.uppercased()).scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
                                    }
                                    ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                                        ReviewCheckRow(check: c) { file, line in app.openCodeAt(file: file, line: line) }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .onChange(of: review.round) { _, _ in sent = false }
        .onChange(of: review.reviewerId) { _, _ in sent = false }
    }
}

/// One check: verdict icon, the claim, evidence, the file:line to open, and the proof (a test or a count) folded.
struct ReviewCheckRow: View {
    let check: ReviewCheck
    let open: (String, Int?) -> Void
    @State private var showProof = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: check.verdict.icon).scaledFont(size: 11).foregroundStyle(check.verdict.color)
                .help(check.verdict.label)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.claim).scaledFont(size: 12).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let e = check.evidence {
                    Text(e).scaledFont(size: 11).foregroundStyle(.secondary).lineLimit(3).help(e).textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    if let f = check.file {
                        Button((f as NSString).lastPathComponent + (check.line.map { ":\($0)" } ?? "")) { open(f, check.line) }
                            .buttonStyle(.link)
                            .scaledFont(size: 10, design: .monospaced)
                            .help(f)
                    }
                    if check.proof != nil {
                        Button(showProof ? "Hide proof" : "Show proof") { showProof.toggle() }
                            .buttonStyle(.link)
                            .scaledFont(size: 10)
                    }
                }
                if showProof, let p = check.proof {
                    Text(p)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
