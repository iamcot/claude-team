import SwiftUI
import ClaudeTeamCore

/// Right-panel Jira tab: sign in to the company Jira MCP server, then list the issues assigned to the user.
/// Read-only: the app never calls Jira's write tools.
struct JiraPanel: View {
    @ObservedObject var store: JiraStore
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            if store.signedIn {
                header
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Assigned to me").scaledFont(size: 13, weight: .semibold)
            if !store.issues.isEmpty {
                Text(countText).scaledFont(size: 11).foregroundStyle(.secondary)
            }
            Spacer()
            TextField("Filter", text: $filter)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 160)
            Toggle("Resolved", isOn: $store.showResolved)
                .toggleStyle(.checkbox)
                .help("Also show resolved issues")
            Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(store.phase == .loading)
                .help("Reload")
            Menu {
                Button("Sign Out of Jira") { store.signOut() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var countText: String {
        if let t = store.total, t > store.issues.count { return "\(store.issues.count) of \(t)" }
        return "\(store.issues.count)"
    }

    @ViewBuilder
    private var content: some View {
        switch store.phase {
        case .signingIn:
            MessageScreen(icon: "person.badge.key", title: "Waiting for the browser…",
                          detail: "Sign in to Jira in the browser window that opened and click Allow. This page updates when you are done.") {
                Button("Cancel") { store.cancel() }
            }
        case .failed(let msg):
            MessageScreen(icon: "exclamationmark.triangle", title: "Jira is not available", detail: msg) {
                HStack {
                    if store.signedIn { Button("Try Again") { store.refresh() }.buttonStyle(.borderedProminent) }
                    Button(store.signedIn ? "Sign In Again" : "Sign In") { store.signIn() }
                }
            }
        case .loading where store.issues.isEmpty:
            ProgressView("Loading your issues…").frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            if !store.signedIn {
                MessageScreen(icon: "checklist", title: "Jira",
                              detail: "Sign in to see the Jira issues assigned to you. Your browser opens the company Jira sign-in; you need the company network or VPN. ClaudeTeam only reads issues, it never changes them.") {
                    Button("Sign In to Jira") { store.signIn() }
                        .buttonStyle(.borderedProminent)
                    Text(store.serverHost).scaledFont(size: 10).foregroundStyle(.tertiary)
                }
            } else if let raw = store.rawText, store.issues.isEmpty {
                ScrollView {
                    Text(raw)
                        .scaledFont(size: 11, design: .monospaced)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            } else if store.issues.isEmpty {
                MessageScreen(icon: "checkmark.circle", title: store.loadedAt == nil ? "Not loaded yet" : "Nothing assigned to you",
                              detail: store.showResolved ? "No issues are assigned to you." : "No open issues are assigned to you.") {
                    Button("Reload") { store.refresh() }
                }
            } else {
                list
            }
        }
    }

    private var shown: [JiraIssue] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.issues }
        return store.issues.filter {
            $0.key.lowercased().contains(q) || $0.summary.lowercased().contains(q) || ($0.status ?? "").lowercased().contains(q)
        }
    }

    /// Grouped by project key, in the server's order (most recently updated first).
    private struct Group: Identifiable {
        let id: String
        var issues: [JiraIssue]
    }

    private var groups: [Group] {
        var out: [Group] = []
        for i in shown {
            if let k = out.firstIndex(where: { $0.id == i.project }) { out[k].issues.append(i) }
            else { out.append(Group(id: i.project, issues: [i])) }
        }
        return out
    }

    private var list: some View {
        List {
            ForEach(groups) { g in
                Section("\(g.id) (\(g.issues.count))") {
                    ForEach(g.issues) { JiraIssueRow(issue: $0) }
                }
            }
        }
        .listStyle(.inset)
        .overlay(alignment: .top) {
            if store.phase == .loading { ProgressView().controlSize(.small).padding(6) }
        }
    }
}

struct JiraIssueRow: View {
    let issue: JiraIssue

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(issue.key)
                .scaledFont(size: 11, weight: .semibold, design: .monospaced)
                .foregroundStyle(.secondary)
                .frame(minWidth: 70, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(issue.summary.isEmpty ? "(no summary)" : issue.summary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let s = issue.status { StatusPill(text: s, color: statusColor) }
                    if let t = issue.type { Text(t) }
                    if let p = issue.priority { Text("· \(p)") }
                    if let d = issue.due { Text("· due \(d)") }
                    if let u = issue.updated { Text("· updated \(Self.relative.localizedString(for: u, relativeTo: Date()))") }
                }
                .scaledFont(size: 10)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { open() }
        .contextMenu {
            Button("Open in Browser") { open() }.disabled(issue.url == nil)
            Button("Copy Key") { copy(issue.key) }
            if let u = issue.url { Button("Copy Link") { copy(u.absoluteString) } }
        }
        .help(issue.url.map { "Double-click to open \($0.absoluteString)" } ?? issue.key)
    }

    private var statusColor: Color {
        switch issue.statusCategory ?? "" {
        case "done", "complete", "green": return .green
        case "indeterminate", "in progress", "in_progress", "yellow": return .blue
        default: return .gray
        }
    }

    private func open() {
        if let u = issue.url { NSWorkspace.shared.open(u) }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

private struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .scaledFont(size: 9, weight: .semibold)
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}
