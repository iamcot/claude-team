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
