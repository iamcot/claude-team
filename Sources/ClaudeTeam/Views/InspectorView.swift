import SwiftUI
import ClaudeTeamCore

/// Right column: Threads (child threads, opened inline in M2/M3) and Context (project facts, usage, rules).
struct InspectorView: View {
    @ObservedObject var app: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    tabButton(.threads, "Threads", "list.bullet.rectangle")
                    tabButton(.context, "Context", "book")
                    ForEach(app.openFiles, id: \.self) { url in
                        HStack(spacing: 4) {
                            tabButton(.file(url), url.lastPathComponent, "doc.text")
                            Button { app.closeFile(url) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Close tab")
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            Divider()
            switch app.inspectorTab {
            case .threads: ThreadsTab()
            case .context: ContextTab(app: app)
            case .file(let url): FileViewer(url: url, projectFolder: app.project?.folder).id(url)
            }
        }
    }

    private func tabButton(_ tab: InspectorTab, _ title: String, _ icon: String) -> some View {
        let selected = app.inspectorTab == tab
        return Button { app.inspectorTab = tab } label: {
            Label(title, systemImage: icon)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.secondary.opacity(0.15) : Color.clear))
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? .primary : .secondary)
    }
}

struct ThreadsTab: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text("No threads yet")
                .font(.headline)
            Text("The orchestrator will start a child thread for each task. Threads appear here, and open in this panel so you can steer them. (Coming in M2.)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ContextTab: View {
    @ObservedObject var app: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let p = app.project {
                    factSection("Project") {
                        factRow("Folder", p.folder)
                        factRow("Default model", p.model ?? "claude default")
                    }
                }
                if let s = app.session {
                    SessionFacts(session: s)
                }
                factSection("Always allowed") {
                    if app.rules.isEmpty {
                        Text("Nothing yet. Choose “Always allow” on a permission card to add a rule.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(app.rules, id: \.self) { r in
                        HStack {
                            Text(r.label).font(.system(size: 12, design: .monospaced))
                            Spacer()
                            Button { app.removeRule(r) } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("Remove this rule")
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SessionFacts: View {
    @ObservedObject var session: ChatSession

    var body: some View {
        factSection("Orchestrator session") {
            factRow("Session", session.sessionId ?? "not started")
            factRow("Model", session.runningModel ?? session.model ?? "claude default")
            factRow("Total cost", String(format: "$%.3f", session.totalCostUSD))
            if let r = session.usage.cacheHitRatio {
                factRow("Cache hit (all turns)", "\(Int((r * 100).rounded()))%")
            }
            factRow("Input tokens", "\(session.usage.totalInput)")
        }
    }
}

@ViewBuilder
func factSection<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
        content()
    }
}

func factRow(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
        Text(label).foregroundStyle(.secondary)
        Spacer(minLength: 12)
        Text(value)
            .multilineTextAlignment(.trailing)
            .lineLimit(2)
            .truncationMode(.middle)
            .textSelection(.enabled)
    }
    .font(.system(size: 12))
}
