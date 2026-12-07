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
                    Text("Chưa có thread con (có ở M2)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem {
                Button { app.chooseFolder() } label: { Label("Chọn folder project", systemImage: "folder.badge.plus") }
                    .help("Chọn folder project khác")
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let err = app.setupError {
            MessageScreen(icon: "exclamationmark.triangle", title: "Không khởi động được", detail: err) {
                Button("Thử chọn lại folder") { app.chooseFolder() }
            }
        } else if app.project == nil {
            MessageScreen(icon: "folder.badge.plus", title: "Chào mừng tới ClaudeTeam",
                          detail: "Chọn folder (repo) của project để bắt đầu chat với orchestrator.") {
                Button("Chọn folder…") { app.chooseFolder() }
                    .buttonStyle(.borderedProminent)
            }
        } else if app.claudePath == nil {
            MessageScreen(icon: "questionmark.folder", title: "Không thấy claude",
                          detail: "Đã tìm ở ~/.local/bin, ~/.claude/local, /opt/homebrew/bin, /usr/local/bin. Cài Claude Code hoặc chọn file chạy claude.") {
                HStack {
                    Button("Chọn file claude…") { app.chooseClaudeBinary() }
                        .buttonStyle(.borderedProminent)
                    Button("Dò lại") { app.locateClaude(); if let p = app.project { app.open(p) } }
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
