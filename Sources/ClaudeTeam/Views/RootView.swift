import SwiftUI
import ClaudeTeamCore

/// Shared sizes so the center header and the right panel's tab bar line up.
enum Chrome {
    /// Same height as a standard window toolbar, so the header sits level with the window buttons.
    static let headerHeight: CGFloat = 40
    /// Room for the window buttons when the sidebar is hidden.
    static let windowButtonsWidth: CGFloat = 78
    static let contentBackground = Color(nsColor: .textBackgroundColor)
}

/// Three columns like Claude's project page on the web: projects | project chat | Threads / Context.
struct RootView: View {
    @ObservedObject var app: AppModel
    @AppStorage(AppModel.glassCanvasKey) private var glassCanvas = false
    @AppStorage(Glass.toneKey) private var glassTone = "dark"

    var body: some View {
        NavigationSplitView(columnVisibility: $app.columnVisibility) {
            ProjectSidebar(app: app)
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            VStack(spacing: 0) {
                if glassCanvas, app.setupError == nil, app.claudePath != nil,
                   let p = app.project, let s = app.session, let m = app.threadManager {
                    CanvasView(app: app, manager: m, session: s, project: p)
                } else {
                    SplitDetail(app: app) {
                        center
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Chrome.contentBackground)
                    }
                }
                if app.showTerminal && app.project != nil {
                    TerminalPanel(app: app, store: app.terminals)
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            .toolbar(removing: .sidebarToggle)
        }
        .preferredColorScheme(glassCanvas ? (Glass.isLight(glassTone) ? .light : .dark) : nil)
        .sheet(item: $app.settingsProject) { p in ProjectSettingsView(app: app, project: p) }
        .overlay {
            if app.showQuickOpen, let p = app.project {
                QuickOpen(app: app, root: p.folder).id(p.id)
            }
        }
        .overlay {
            if let v = app.imageViewer {
                ImageViewer(app: app, state: v).ignoresSafeArea()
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

/// Center chat + right panel. The panel always takes half the width (thread list or an open thread),
/// with no resizing or animation, so switching views does not make the layout jump.
struct SplitDetail<Center: View>: View {
    @ObservedObject var app: AppModel
    @ViewBuilder var center: () -> Center

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                if app.showInspector && app.threadExpanded {
                    // Expanded panel: it takes the whole area; the orchestrator keeps running behind it.
                    InspectorView(app: app)
                } else {
                    center()
                    if app.showInspector {
                        Divider()
                        InspectorView(app: app)
                            .frame(width: max(280, (geo.size.width / 2).rounded()))
                    }
                }
            }
        }
    }
}

struct ProjectHeader: View {
    @ObservedObject var app: AppModel
    let project: Project

    private var sidebarHidden: Bool { app.columnVisibility == .detailOnly }

    var body: some View {
        HStack(spacing: 6) {
            // One of the only two column toggles (the other is at the far right).
            Button { app.columnVisibility = sidebarHidden ? .all : .detailOnly } label: { Image(systemName: "sidebar.left") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(sidebarHidden ? "Show the sidebar" : "Hide the sidebar")
                .padding(.trailing, 6)
            Image(systemName: "square.stack")
                .foregroundStyle(.secondary)
            Menu {
                Button("Reveal in Finder") { app.revealInFinder() }
                Button("Project Settings…") { app.settingsProject = project }
                Button("Open Code Editor") { app.openProjectCode() }
                Button("Open in VS Code") { app.openInVSCode() }
                Divider()
                Button("Open Another Folder…") { app.chooseFolder() }
            } label: {
                Text(project.name).scaledFont(size: 15, weight: .semibold).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Text("Orchestrator")
                .scaledFont(size: 10)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Spacer()
            if let s = app.session {
                OrchestratorCacheBadge(session: s)
                NewConversationButton(app: app, session: s)
            }
            Button { UserDefaults.standard.set(true, forKey: AppModel.glassCanvasKey) } label: { Image(systemName: "square.grid.3x3.square") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Switch to the glass canvas view")
            Button { app.openEKX() } label: { Image(systemName: "books.vertical") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Search the company wiki (EKX)")
            Button { app.toggleTerminal() } label: { Image(systemName: "terminal") }
                .buttonStyle(.plain)
                .foregroundStyle(app.showTerminal ? Color.accentColor : .secondary)
                .help(app.showTerminal ? "Hide the terminal (⌃`)" : "Show the terminal (⌃`)")
            let total = app.projectUsage
            if total.turns > 0 {
                UsageLabel(totals: total, prefix: "Project total ")
                    .help("Whole project so far: orchestrator + all threads. " + UsageLabel.tooltip(total))
            }
            // With the right panel shown, its toggle lives at the end of the panel's tab bar instead.
            if !app.showInspector {
                Button { app.showInspector = true } label: { Image(systemName: "sidebar.right") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Show the right panel")
            }
        }
        .padding(.leading, sidebarHidden ? Chrome.windowButtonsWidth : 14)
        .padding(.trailing, 14)
        .frame(height: Chrome.headerHeight)
        .titleBarArea()
    }
}

struct ProjectSidebar: View {
    @ObservedObject var app: AppModel
    @AppStorage("claudeteam.filesExpanded") private var filesExpanded = true
    @AppStorage("claudeteam.changesExpanded") private var changesExpanded = true
    @AppStorage("claudeteam.changesAsTree") private var changesAsTree = true
    @State private var collapsedChangeFolders: Set<String> = []
    @StateObject private var fileActions = FileTreeActions()

    static func changeColor(_ status: String) -> Color {
        switch status {
        case "M": return .orange
        case "D": return .red
        case "R": return .blue
        default: return .green
        }
    }

    /// Folder or file line of the Changes tree (like VS Code's Source Control "View as Tree").
    @ViewBuilder private func changeTreeRow(_ row: ChangeTree.Row) -> some View {
        switch row.node {
        case .file(let c):
            changeFileRow(c, depth: row.depth, showFolder: false)
        case .folder(let name, let path, _):
            let open = !collapsedChangeFolders.contains(path)
            Button {
                if open { collapsedChangeFolders.insert(path) } else { collapsedChangeFolders.remove(path) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .scaledFont(size: 8, weight: .semibold)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 10)
                        .foregroundStyle(.secondary)
                    Image(systemName: open ? "folder" : "folder.fill")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                    Text(name).lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 0)
                    if !open {
                        Text("\(row.node.fileCount)")
                            .scaledFont(size: 9, design: .monospaced)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, CGFloat(row.depth) * 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowButtonStyle())
            .help(path)
            .contextMenu { stageMenu(row.node.filePaths) }
        }
    }

    /// Right-click menu of a folder and of the Changes header; only files show the + button.
    @ViewBuilder private func stageMenu(_ paths: [String]) -> some View {
        Button("Stage All") { app.setStaged(paths, true) }
            .disabled(paths.allSatisfy(app.projectStaged.contains))
        Button("Unstage All") { app.setStaged(paths, false) }
            .disabled(!paths.contains(where: app.projectStaged.contains))
    }

    /// A changed file: status letter, name, its folder (list view) and lines added and removed.
    private func changeFileRow(_ c: CodeWorkspace.Change, depth: Int, showFolder: Bool) -> some View {
        let dir = (c.path as NSString).deletingLastPathComponent
        return HStack(spacing: 2) {
        Button { app.openChange(c) } label: {
            HStack(spacing: 6) {
                Text(c.status)
                    .scaledFont(size: 11, weight: .semibold, design: .monospaced)
                    .foregroundStyle(Self.changeColor(c.status))
                    .frame(width: 12)
                Text((c.path as NSString).lastPathComponent)
                    .lineLimit(1)
                    .strikethrough(c.status == "D")
                    .layoutPriority(1)
                if showFolder && !dir.isEmpty {
                    Text(dir)
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 0)
                ChangeCounts(change: c)
            }
            .padding(.leading, depth > 0 ? CGFloat(depth) * 12 + 14 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowButtonStyle())
        .help(c.path)
        StageButton(app: app, paths: [c.path], what: (c.path as NSString).lastPathComponent)
        }
    }

    var body: some View {
        List {
            Section("Projects") {
                ForEach(app.projectList) { p in
                    ProjectRow(app: app, project: p)
                }
                Button { app.chooseFolder() } label: {
                    Label("New project…", systemImage: "plus")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.plain)
            }
            Section("Jira") {
                JiraSidebarRow(app: app, store: app.jira, mode: .mine)
                JiraSidebarRow(app: app, store: app.jira, mode: .board)
            }
            if let m = app.incidentManager {
                IncidentsSection(app: app, manager: m)
            }
            if app.project != nil && !app.projectChanges.isEmpty {
                Section {
                    SidebarHeader(title: "Changes (\(app.projectChanges.count))", expanded: $changesExpanded) {
                        Button { changesAsTree.toggle() } label: {
                            Image(systemName: changesAsTree ? "list.bullet" : "list.bullet.indent").frame(width: 22)
                        }
                        .buttonStyle(SidebarRowButtonStyle(leading: 0))
                        .help(changesAsTree ? "View as List" : "View as Tree")
                    }
                    .contextMenu { stageMenu(app.projectChanges.map(\.path)) }
                    if changesExpanded {
                        if changesAsTree {
                            ForEach(ChangeTree(app.projectChanges).rows(collapsed: collapsedChangeFolders)) { row in
                                changeTreeRow(row)
                            }
                        } else {
                            ForEach(app.projectChanges, id: \.path) { c in changeFileRow(c, depth: 0, showFolder: true) }
                        }
                    }
                }
            }
            if let p = app.project {
                Section {
                    SidebarHeader(title: "Files", expanded: $filesExpanded) {
                        // Create at the project's top level (rows have their own menus for inside a folder).
                        Menu {
                            RowMenu(dir: URL(fileURLWithPath: p.folder, isDirectory: true), item: nil,
                                    isDirectory: true, actions: fileActions)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .frame(width: 22)
                        .help("New file or folder at the top level, or link a folder from elsewhere")
                    }
                    if filesExpanded {
                    FileTreeView(root: URL(fileURLWithPath: p.folder, isDirectory: true), actions: fileActions) { url in
                        app.openFile(url)
                    }
                    .id(p.id)
                    }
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
            .scaledFont(size: 10)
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
            Image(systemName: icon).scaledFont(size: 36).foregroundStyle(.secondary)
            Text(title).scaledFont(size: 17)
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

/// "+12 −3" for a changed file; nothing when git gave no counts (binary files).
struct ChangeCounts: View {
    let change: CodeWorkspace.Change

    var body: some View {
        HStack(spacing: 3) {
            if let a = change.added, a > 0 { Text("+\(a)").foregroundStyle(.green) }
            if let r = change.removed, r > 0 { Text("−\(r)").foregroundStyle(.red) }
        }
        .scaledFont(size: 9, design: .monospaced)
        .opacity(0.8)
    }
}

/// Sidebar section header with an always-visible chevron (the system one only appears on hover, so people
/// did not see that the section can be collapsed).
struct SectionToggle: View {
    let title: String
    @Binding var expanded: Bool

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .scaledFont(size: 9, weight: .semibold)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 10)
                Text(title)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowButtonStyle())
        .help(expanded ? "Collapse" : "Expand")
    }
}

/// Header of a collapsible sidebar section, placed as the section's first row and not in `header:`. macOS adds its
/// own chevron to a real header on hover, which pushes our buttons aside (also with `.collapsible(false)`).
struct SidebarHeader<Trailing: View>: View {
    let title: String
    @Binding var expanded: Bool
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 2) {
            SectionToggle(title: title, expanded: $expanded)
            trailing()
        }
        .scaledFont(size: 11, weight: .semibold)
        .foregroundStyle(.secondary)
    }
}

/// Plain button that also takes clicks in the empty space around its label (a list row is taller than its text).
/// Only the clickable area grows; the layout stays the same.
struct SidebarRowButtonStyle: ButtonStyle {
    var leading: CGFloat = 8
    private let vertical: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.vertical, vertical)
            .padding(.leading, leading)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .padding(.vertical, -vertical)
            .padding(.leading, -leading)
    }
}

/// + = `git add` these files; a green check once they are all staged (click again to unstage).
/// Always visible, so nothing in the row moves on hover.
struct StageButton: View {
    @ObservedObject var app: AppModel
    let paths: [String]
    let what: String

    var body: some View {
        let staged = paths.allSatisfy(app.projectStaged.contains)
        Button { app.setStaged(paths, !staged) } label: {
            Image(systemName: staged ? "checkmark" : "plus")
                .scaledFont(size: 11, weight: .semibold)
                .foregroundStyle(staged ? Color.green : Color.secondary)
                .frame(width: 22, height: 16)
        }
        .buttonStyle(SidebarRowButtonStyle(leading: 0))
        .help(staged ? "Staged. Click to unstage \(what)" : "Stage \(what) (git add)")
    }
}

/// Sidebar project row: click opens it; the ⋯ button (shown on hover and on the open project) and right-click
/// give its actions, so they are discoverable without knowing about the context menu.
struct ProjectRow: View {
    @ObservedObject var app: AppModel
    let project: Project
    @State private var hovering = false

    private var selected: Bool { app.project?.id == project.id }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack")
            Text(project.name).lineLimit(1)
            Spacer(minLength: 4)
            if let n = app.needsYouByProject[project.id], n > 0 {
                Text("\(n)")
                    .scaledFont(size: 10, weight: .semibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.orange))
                    .help("\(n) thread(s) need you")
            }
            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 22, height: 18)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.15)))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(hovering || selected ? 1 : 0)
            .help("Project actions")
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.secondary.opacity(0.18) : Color.clear))
        .onTapGesture { app.open(project) }
        .onHover { hovering = $0 }
        .help(project.folder)
        .contextMenu { actions }
    }

    @ViewBuilder
    private var actions: some View {
        Button("Project Settings…") { app.settingsProject = project }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.folder)]) }
        Divider()
        Button("Remove from ClaudeTeam…") { app.confirmRemoveProject(project) }
    }
}

/// Cache warning for the orchestrator (shown only when its last turn missed the cache).
struct OrchestratorCacheBadge: View {
    @ObservedObject var session: ChatSession

    var body: some View {
        if session.cacheLow { CacheWarning(session: session) }
    }
}

/// Sidebar "Incidents (n)": investigations of the open project. Collapsible; solved ones can be hidden; each row's menu
/// removes it from the list (investigating the same ticket again brings it back) or deletes it for good.
struct IncidentsSection: View {
    @ObservedObject var app: AppModel
    @ObservedObject var manager: IncidentManager
    @AppStorage("claudeteam.incidentsExpanded") private var expanded = true
    @AppStorage("claudeteam.incidentsHideSolved") private var hideSolved = false

    private var rows: [Incident] {
        manager.visible.filter { !hideSolved || $0.status != .solved }
    }

    var body: some View {
        if !manager.visible.isEmpty {
            Section {
                SidebarHeader(title: "Incidents (\(manager.visible.count))", expanded: $expanded) {
                    Menu {
                        Toggle("Hide Solved", isOn: $hideSolved)
                        Divider()
                        Button("Export for KPI (CSV)…") { app.exportIncidentsCSV() }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 22)
                    .help("Filter the list")
                }
                if expanded {
                    ForEach(rows) { i in IncidentRow(app: app, incident: i) }
                    if rows.isEmpty {
                        Text("All solved").scaledFont(size: 11).foregroundStyle(.secondary).padding(.horizontal, 6)
                    }
                }
            }
        }
    }
}

struct IncidentRow: View {
    @ObservedObject var app: AppModel
    let incident: Incident

    private var selected: Bool { app.showInspector && app.inspectorTab == .incident(incident.id) }

    /// Incidents are listed in every project; say where it was investigated when that is another project.
    private var fromProject: String {
        guard incident.projectId != app.project?.id,
              let name = app.projectList.first(where: { $0.id == incident.projectId })?.name else { return "" }
        return " · investigated in \(name)"
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(incident.status == .solved ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            if let key = incident.jiraKey {
                Text(key).scaledFont(size: 11, weight: .semibold, design: .monospaced).lineLimit(1).fixedSize()
            }
            Text(incident.title).lineLimit(1).foregroundStyle(incident.status == .solved ? .secondary : .primary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.secondary.opacity(0.18) : Color.clear))
        .onTapGesture { app.openIncident(incident.id) }
        .help((incident.status == .solved ? "Solved" : "Under investigation") + fromProject)
        .contextMenu {
            Button("Open") { app.openIncident(incident.id) }
            if let url = app.jiraURL(of: incident) {
                Button("Open in Jira") { NSWorkspace.shared.open(url) }
            }
            Divider()
            if incident.status == .solved {
                Button("Reopen") { app.incidentManager?.setStatus(incident.id, .investigating) }
            } else {
                Button("Mark as Solved") { app.incidentManager?.setStatus(incident.id, .solved) }
            }
            Button("Remove from List") { app.hideIncident(incident) }
            Button("Delete for Good…") { app.confirmDeleteIncident(incident) }
        }
    }
}

/// Sidebar rows between Projects and Changes: open the Jira tab in the right panel on My Issues or the sprint board.
struct JiraSidebarRow: View {
    @ObservedObject var app: AppModel
    @ObservedObject var store: JiraStore
    let mode: JiraStore.Mode

    private var selected: Bool { app.showInspector && app.inspectorTab == .jira && store.mode == mode }
    private var busy: Bool {
        mode == .mine ? (store.phase == .signingIn || store.phase == .loading) : store.boardPhase == .loading
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: mode == .mine ? "checklist" : "rectangle.split.3x1")
            Text(mode == .mine ? "My Issues" : "Sprint Board").lineLimit(1)
            Spacer(minLength: 4)
            if busy {
                ProgressView().controlSize(.mini)
            } else if !store.signedIn {
                if mode == .mine { Text("Sign in").scaledFont(size: 10).foregroundStyle(.secondary) }
            } else if mode == .mine, store.loadedAt != nil {
                Text("\(store.issues.count)").scaledFont(size: 10).foregroundStyle(.secondary)
            } else if mode == .board, store.boardLoadedAt != nil, !store.sprintIssues.isEmpty {
                let done = store.sprintIssues.filter { $0.statusCategory == "done" }.count
                Text("\(done)/\(store.sprintIssues.count)").scaledFont(size: 10).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.secondary.opacity(0.18) : Color.clear))
        .onTapGesture { app.openJira(mode) }
        .help(mode == .mine ? "Jira issues assigned to you" : "Your team's active sprint")
    }
}

/// Orchestrator header: start a fresh orchestrator session now. The old one writes a summary first, so the new one
/// knows the goals, decisions and open threads.
struct NewConversationButton: View {
    @ObservedObject var app: AppModel
    /// Observed so the button enables and disables as the orchestrator starts and finishes a turn.
    @ObservedObject var session: ChatSession

    var body: some View {
        Button { app.startNewConversation() } label: { Label("New Conversation", systemImage: "square.and.pencil") }
            .buttonStyle(.plain)
            .labelStyle(.iconOnly)
            .foregroundStyle(.secondary)
            .disabled(!app.canStartNewConversation)
            .help(app.canStartNewConversation
                  ? "New conversation: the orchestrator writes a summary, then a fresh session starts with it and the open threads"
                  : "New conversation (available when the orchestrator is idle and has a conversation)")
    }
}
