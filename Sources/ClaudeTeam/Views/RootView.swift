import SwiftUI
import ClaudeTeamCore

/// Shared sizes so the center header and the right panel's tab bar line up.
enum Chrome {
    static let headerHeight: CGFloat = 44
    static let contentBackground = Color(nsColor: .textBackgroundColor)
}

/// Three columns like Claude's project page on the web: projects | project chat | Threads / Context.
struct RootView: View {
    @ObservedObject var app: AppModel

    var body: some View {
        NavigationSplitView {
            ProjectSidebar(app: app)
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            SplitDetail(app: app) {
                center
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Chrome.contentBackground)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { app.showInspector.toggle() } label: { Label("Threads", systemImage: "sidebar.right") }
                    .help(app.showInspector ? "Hide the right panel" : "Show the right panel")
            }
        }
    }

    @ViewBuilder
    private var center: some View {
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
                    Button("Search Again") { app.locateClaude(); app.reopen() }
                }
            }
        } else if let s = app.session, let p = app.project {
            VStack(spacing: 0) {
                ProjectHeader(app: app, project: p)
                Divider()
                ChatView(session: s, placeholder: "Ask a question or start a task…",
                         onDecide: { id, choice in app.decide(id, choice) },
                         onOpenThread: { app.openThread($0) })
            }
            .id(s.threadId)
        }
    }
}

/// Center chat + right panel. The panel is 340 wide by default and takes half the width while a thread
/// is open (like Claude's project page); the divider can be dragged.
struct SplitDetail<Center: View>: View {
    @ObservedObject var app: AppModel
    @ViewBuilder var center: () -> Center
    @State private var listWidth: CGFloat = 340
    @State private var threadFraction: CGFloat = 0.5
    @State private var dragStart: CGFloat?

    private var threadOpen: Bool { app.inspectorTab == .threads && app.selectedThreadId != nil }

    var body: some View {
        GeometryReader { geo in
            let total = geo.size.width
            let maxPanel = max(280, total - 400)
            let panel = min(maxPanel, max(280, threadOpen ? total * threadFraction : listWidth))
            HStack(spacing: 0) {
                center()
                if app.showInspector {
                    Divider()
                        .overlay(
                            Color.clear.frame(width: 8).contentShape(Rectangle())
                                .onHover { inside in
                                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                                }
                                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { v in
                                        let start = dragStart ?? panel
                                        if dragStart == nil { dragStart = panel }
                                        let w = min(maxPanel, max(280, start - v.translation.width))
                                        if threadOpen { threadFraction = w / max(total, 1) } else { listWidth = w }
                                    }
                                    .onEnded { _ in dragStart = nil })
                        )
                    InspectorView(app: app)
                        .frame(width: panel)
                        .transition(.move(edge: .trailing))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: threadOpen)
            .animation(.easeInOut(duration: 0.2), value: app.showInspector)
        }
    }
}

struct ProjectHeader: View {
    @ObservedObject var app: AppModel
    let project: Project

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.stack")
                .foregroundStyle(.secondary)
            Menu {
                Button("Reveal in Finder") { app.revealInFinder() }
                Button("Open in VS Code") { app.openInVSCode() }
                Divider()
                Button("Open Another Folder…") { app.chooseFolder() }
            } label: {
                Text(project.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Text("Orchestrator")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(height: Chrome.headerHeight)
    }
}

struct ProjectSidebar: View {
    @ObservedObject var app: AppModel
    @AppStorage("claudeteam.filesExpanded") private var filesExpanded = true

    var body: some View {
        List {
            Section("Projects") {
                ForEach(app.projectList) { p in
                    Button {
                        app.open(p)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "square.stack")
                            Text(p.name).lineLimit(1)
                            Spacer()
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                        .background(RoundedRectangle(cornerRadius: 6)
                            .fill(app.project?.id == p.id ? Color.secondary.opacity(0.18) : Color.clear))
                    }
                    .buttonStyle(.plain)
                    .help(p.folder)
                }
                Button { app.chooseFolder() } label: {
                    Label("New project…", systemImage: "plus")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.plain)
            }
            if let p = app.project {
                Section(isExpanded: $filesExpanded) {
                    FileTreeView(root: URL(fileURLWithPath: p.folder, isDirectory: true)) { url in
                        app.openFile(url)
                    }
                    .id(p.id)
                } header: {
                    Text("Files")
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 6) {
                Circle().fill(app.claudePath == nil ? Color.red : Color.green).frame(width: 7, height: 7)
                Text(app.claudePath ?? "claude not found")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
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
