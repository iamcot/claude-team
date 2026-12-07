import SwiftUI
import ClaudeTeamCore

struct RootView: View {
    @ObservedObject var app: AppModel

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            detail
        }
    }

    private var sidebar: some View {
        List {
            if let p = app.project {
                Section("Project") {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(p.name, systemImage: "folder")
                            .font(.system(size: 13, weight: .semibold))
                        Text(p.folder)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    .padding(.vertical, 2)
                }
                Section("Thread") {
                    Text("No child threads yet (coming in M2)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem {
                Button { app.chooseFolder() } label: { Label("Open project folder", systemImage: "folder.badge.plus") }
                    .help("Open another project folder")
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let err = app.setupError {
            MessageScreen(icon: "exclamationmark.triangle", title: "Could not start", detail: err) {
                Button("Choose a folder again") { app.chooseFolder() }
            }
        } else if app.project == nil {
            MessageScreen(icon: "folder.badge.plus", title: "Welcome to ClaudeTeam",
                          detail: "Choose a project folder (repository) to start chatting with its orchestrator.") {
                Button("Choose Folder…") { app.chooseFolder() }
                    .buttonStyle(.borderedProminent)
            }
        } else if app.claudePath == nil {
            MessageScreen(icon: "questionmark.folder", title: "claude not found",
                          detail: "Looked in ~/.local/bin, ~/.claude/local, /opt/homebrew/bin and /usr/local/bin. Install Claude Code or choose the claude executable.") {
                HStack {
                    Button("Choose claude…") { app.chooseClaudeBinary() }
                        .buttonStyle(.borderedProminent)
                    Button("Search Again") { app.locateClaude(); if let p = app.project { app.open(p) } }
                }
            }
        } else if let s = app.session, let p = app.project {
            ChatView(session: s, title: p.name, subtitle: "Orchestrator") { id, choice in
                app.decide(id, choice)
            }
            .id(s.threadId)
        }
    }
}

struct MessageScreen<Actions: View>: View {
    let icon: String
    let title: String
    let detail: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 36)).foregroundStyle(.secondary)
            Text(title).font(.title2)
            Text(detail)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
                .textSelection(.enabled)
            actions()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
