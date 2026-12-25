import SwiftUI
import ClaudeTeamCore

/// Right column: Threads (child threads, opened inline in M2/M3) and Context (project facts, usage, rules).
struct InspectorView: View {
    @ObservedObject var app: AppModel

    var body: some View {
        // The panel's width is fixed to the column: content wider than the column (a long line, a wide
        // header) must not make the panel grow, which pushed the window buttons at the right out of view.
        GeometryReader { geo in
            panel(width: geo.size.width)
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Chrome.contentBackground)
    }

    private func panel(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
            if app.threadExpanded {
                // The center header (and its sidebar toggle) is hidden: the toggle moves here.
                let hidden = app.columnVisibility == .detailOnly
                Button { app.columnVisibility = hidden ? .all : .detailOnly } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(hidden ? "Show the sidebar" : "Hide the sidebar")
                    .padding(.leading, hidden ? Chrome.windowButtonsWidth : 14)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    tabButton(.threads, "Threads", "list.bullet.rectangle")
                    tabButton(.context, "Context", "book")
                    if app.jiraOpen {
                        HStack(spacing: 4) {
                            tabButton(.jira, "Jira", "checklist")
                            Button { app.closeJira() } label: {
                                Image(systemName: "xmark").scaledFont(size: 9, weight: .semibold)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Close tab")
                        }
                    }
                    if app.wikiOpen {
                        HStack(spacing: 4) {
                            tabButton(.wiki, "Wiki", "books.vertical")
                            Button { app.closeWiki() } label: {
                                Image(systemName: "xmark").scaledFont(size: 9, weight: .semibold)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Close tab")
                        }
                    }
                    ForEach(app.openIncidents, id: \.self) { id in
                        HStack(spacing: 4) {
                            tabButton(.incident(id), app.incidentManager?.incident(id)?.shortName ?? "Incident", "stethoscope")
                            Button { app.closeIncident(id) } label: {
                                Image(systemName: "xmark").scaledFont(size: 9, weight: .semibold)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Close tab")
                        }
                    }
                    ForEach(app.openCode, id: \.self) { target in
                        HStack(spacing: 4) {
                            tabButton(.code(target), target.title, "chevron.left.forwardslash.chevron.right")
                            Button { app.closeCode(target) } label: {
                                Image(systemName: "xmark").scaledFont(size: 9, weight: .semibold)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Close tab")
                        }
                    }
                    ForEach(app.openFiles, id: \.self) { url in
                        HStack(spacing: 4) {
                            tabButton(.file(url), url.lastPathComponent, "doc.text")
                            Button { app.closeFile(url) } label: {
                                Image(systemName: "xmark").scaledFont(size: 9, weight: .semibold)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Close tab")
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
                Button { app.threadExpanded.toggle() } label: {
                    Image(systemName: app.threadExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(app.threadExpanded ? "Show the orchestrator again" : "Expand this panel")
                Button { app.threadExpanded = false; app.showInspector = false } label: { Image(systemName: "sidebar.right") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Hide the right panel")
            }
            .padding(.trailing, 14)
            .frame(width: width, height: Chrome.headerHeight)
            .titleBarArea()
            Divider()
            ZStack {
                switch app.inspectorTab {
                case .threads: ThreadsPanel(app: app)
                case .context: ContextTab(app: app)
                case .jira: JiraPanel(store: app.jira)
                case .wiki: WikiPanel(store: app.wiki, chats: app.wikiChats, openURL: { app.openWebPage($0) })
                case .file(let url): FileViewer(url: url, projectFolder: app.project?.folder).id(url)
                case .code: Color.clear
                case .incident(let id):
                    if let m = app.incidentManager {
                        IncidentView(app: app, manager: m, incidentId: id).id(id)
                    } else {
                        Color.clear
                    }
                }
                // Code panels stay alive while another tab is shown, so unsaved edits are not lost.
                ForEach(app.openCode, id: \.self) { target in
                    let shown = app.inspectorTab == .code(target)
                    CodePanel(target: target, openRequest: app.codeOpenRequest?.target == target ? app.codeOpenRequest : nil)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                }
            }
            // Exactly the column's width (an explicit width is what the VStack sees, whatever the content asks).
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .clipped()
        }
        .background(Chrome.contentBackground)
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

struct ThreadsPanel: View {
    @ObservedObject var app: AppModel

    var body: some View {
        if let m = app.threadManager {
            ThreadsTab(manager: m, app: app)
        } else {
            EmptyThreads()
        }
    }
}

struct EmptyThreads: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "list.bullet.rectangle")
                .scaledFont(size: 28)
                .foregroundStyle(.tertiary)
            Text("No threads yet")
                .scaledFont(size: 13, weight: .semibold)
            Text("Ask the orchestrator for a task. It starts a child thread for each task; threads appear here and open in this panel so you can steer them.")
                .scaledFont(size: 10)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ThreadsTab: View {
    @ObservedObject var manager: ThreadManager
    @ObservedObject var app: AppModel
    @State private var showDone = false

    private static let groups: [(String, [ThreadStatus])] = [
        ("Needs you", [.needsYou]),
        ("Running", [.running, .queued]),
        ("Ready for review", [.reviewReady, .failed]),
    ]

    var body: some View {
        if let id = app.selectedThreadId, let t = manager.thread(id), let s = manager.session(for: id) {
            ThreadChat(thread: t, session: s, manager: manager, app: app)
                .id(id)
        } else if visible.isEmpty {
            EmptyThreads()
        } else {
            List {
                ForEach(Self.groups, id: \.0) { name, statuses in
                    let items = visible.filter { statuses.contains($0.status) }.reversed()
                    if !items.isEmpty {
                        Section(name) {
                            ForEach(Array(items)) { t in row(t) }
                        }
                    }
                }
                let done = visible.filter { $0.status == .done }.reversed()
                if !done.isEmpty {
                    Section {
                        if showDone { ForEach(Array(done)) { t in row(t) } }
                    } header: {
                        // Always-visible chevron: the inset list style hides the system one.
                        SectionToggle(title: "Done (\(done.count))", expanded: $showDone)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    /// Review threads are hidden (a badge on the thread they review), unless they wait for an approval.
    private var visible: [ChatThread] {
        manager.threads.filter { !manager.isReviewer($0.id) || $0.status == .needsYou }
    }

    private func row(_ t: ChatThread) -> some View {
        Button { app.selectedThreadId = t.id } label: {
            HStack(alignment: .top, spacing: 8) {
                StatusDot(status: t.status).padding(.top, 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).scaledFont(size: 13, weight: .medium).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(t.mode == .code ? (t.branch ?? "work") : "research")
                        if t.engine == .codex { Text("· codex") }
                        if let m = t.model { Text("· \(m)") }
                    }
                    .scaledFont(size: 10, design: .monospaced)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    if let s = t.lastSummary, !s.isEmpty {
                        Text(s).scaledFont(size: 10).foregroundStyle(.secondary).lineLimit(2)
                    }
                    ForEach(manager.checks(for: t.id), id: \.kind) { r in
                        ReviewBadge(review: r)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
    }
}

struct StatusDot: View {
    let status: ThreadStatus

    var body: some View {
        switch status {
        case .running: ProgressView().controlSize(.mini).frame(width: 10, height: 10)
        case .queued: Image(systemName: "clock").scaledFont(size: 9).foregroundStyle(.secondary)
        case .needsYou: Circle().fill(Color.orange).frame(width: 8, height: 8)
        case .reviewReady: Circle().fill(Color.green).frame(width: 8, height: 8)
        case .failed: Circle().fill(Color.red).frame(width: 8, height: 8)
        case .done: Image(systemName: "checkmark").scaledFont(size: 9).foregroundStyle(.secondary)
        }
    }
}

/// A child thread opened in the right column: header (back, title, done) + its chat with its own input.
struct ThreadChat: View {
    let thread: ChatThread
    @ObservedObject var session: ChatSession
    @ObservedObject var manager: ThreadManager
    @ObservedObject var app: AppModel
    /// The "Threads" back button belongs to the right panel; the canvas shows threads in their own windows.
    var showBack = true
    /// Double-click on the header (the canvas uses it to fill the screen and back).
    var onHeaderDoubleClick: (() -> Void)?
    /// Why a check did not start (shown in an alert).
    @State private var reviewNote: String?
    /// Checks tab instead of the chat (offered once the thread has a check run).
    @State private var showChecks = false

    /// The checks menu (shield) is offered for work threads.
    private var canCheck: Bool { thread.mode == .code && !manager.isReviewer(thread.id) }

    /// When this thread is the one that ran a check, the work thread that was checked.
    private var reviewTargetId: String? {
        manager.reviews.values.first { $0.reviewerId == thread.id }?.targetId
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if showBack {
                Button { app.selectedThreadId = nil } label: {
                    Label("Threads", systemImage: "chevron.left")
                        .scaledFont(size: 12, weight: .medium)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .keyboardShortcut("[", modifiers: .command)
                .help("Back to threads (⌘[)")
                }
                StatusDot(status: thread.status)
                VStack(alignment: .leading, spacing: 1) {
                    Text(thread.title).scaledFont(size: 13, weight: .semibold).lineLimit(1)
                    Text(thread.mode == .code ? (thread.branch.map { b in thread.baseBranch.map { "\(b) ← \($0)" } ?? b } ?? "work · project folder" + (thread.baseBranch.map { " (\($0))" } ?? "")) : "research")
                        .scaledFont(size: 10, design: .monospaced)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if session.cacheLow {
                    CacheWarning(session: session)
                }
                if let u = app.usageByThread[thread.id], u.turns > 0 {
                    UsageLabel(totals: u, prefix: "Thread ")
                }
                if thread.status == .failed && (thread.sessionId != nil || session.sessionId != nil) {
                    Button("Retry") { manager.retry(thread.id) }
                        .controlSize(.small)
                        .help("Resume the thread and ask it to finish the task")
                }
                if canCheck {
                    Menu {
                        ForEach(ReviewKind.allCases, id: \.self) { kind in
                            Button(kind.actionLabel) {
                                reviewNote = manager.requestCheck(kind, thread.id)
                                if reviewNote == nil { showChecks = true }
                            }
                                .disabled(!manager.canCheck(kind, thread.id))
                        }
                    } label: { Image(systemName: "checkmark.shield") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Check this thread's changes with another model: review against the criteria, mutation test, or tests written from the ticket. Each one runs only when you choose it.")
                }
                if let targetId = reviewTargetId, let target = manager.thread(targetId) {
                    Menu {
                        ForEach(ReviewKind.allCases, id: \.self) { kind in
                            Button(kind.actionLabel) {
                                reviewNote = manager.requestCheck(kind, targetId)
                                if reviewNote == nil { app.selectedThreadId = targetId }
                            }
                            .disabled(!manager.canCheck(kind, targetId))
                        }
                    } label: { Label("More checks", systemImage: "checkmark.shield") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Run another check on the same changes: review again, mutation test, or tests written from the ticket.")
                    Button("Open Checks") { app.selectedThreadId = targetId }
                        .controlSize(.small)
                        .help("Open \(target.title) with the Checks board (findings, proof, steps)")
                }
                if thread.status == .done {
                    Button("Reopen") { manager.reopen(thread.id) }
                        .controlSize(.small)
                } else {
                    Button { manager.markDone(thread.id) } label: { Image(systemName: "checkmark.circle") }
                        .buttonStyle(.plain)
                        .help("Mark done")
                }
                Menu {
                    Button(thread.worktreePath != nil ? "Review Changes in Editor" : "Open Code Editor") {
                        app.openThreadCode(thread)
                    }
                    if session.sessionId ?? thread.sessionId != nil {
                        Button("Open in Terminal") { app.openInTerminal(thread) }
                    }
                    if thread.worktreePath != nil {
                        Divider()
                        if WorktreeOps.canMergeBack(into: thread.baseBranch), let base = thread.baseBranch {
                            Button("Merge into \(base)…") { app.mergeBack(thread) }
                        }
                        Button("Commit & Push…") { app.commitAndPush(thread) }
                        Button("Remove Worktree…") { app.removeWorktree(thread) }
                            .disabled(thread.status != .done)
                            .help("Mark the thread done first")
                        Divider()
                    }
                    let folder = thread.worktreePath ?? manager.project.folder
                    Button(thread.worktreePath != nil ? "Open Worktree in VS Code" : "Open Folder in VS Code") {
                        AppModel.openInVSCode(path: folder)
                    }
                    Button(thread.worktreePath != nil ? "Reveal Worktree in Finder" : "Reveal Folder in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)])
                    }
                    if let sid = session.sessionId {
                        Button("Copy Session ID") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(sid, forType: .string)
                        }
                    }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onHeaderDoubleClick?() }
            Divider()
            let checks = manager.checks(for: thread.id)
            if !checks.isEmpty {
                HStack(spacing: 8) {
                    Picker("", selection: $showChecks) {
                        Text("Chat").tag(false)
                        Text("Checks").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer(minLength: 6)
                    let broken = checks.reduce(0) { $0 + $1.broken.count }
                    let openCount = checks.reduce(0) { $0 + $1.checks.filter { $0.verdict == .open }.count }
                    if checks.contains(where: { $0.status == .running }) { ProgressView().controlSize(.mini) }
                    Text(broken > 0 ? "\(broken) proven" + (openCount > 0 ? " · \(openCount) open" : "") : openCount > 0 ? "\(openCount) open" : "no problems proven")
                        .scaledFont(size: 11, weight: broken > 0 ? .semibold : .regular)
                        .foregroundStyle(broken > 0 ? Color.red : .secondary)
                        .lineLimit(1)
                        .help(checks.map(\.badge).joined(separator: "\n"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                Divider()
            }
            if showChecks && !checks.isEmpty {
                ChecksView(thread: thread, manager: manager, app: app)
            } else {
                ChatView(session: session, placeholder: "Steer this thread…") { id, choice in
                    app.decide(id, choice)
                }
            }
        }
        .alert("Check not started", isPresented: Binding(get: { reviewNote != nil }, set: { if !$0 { reviewNote = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(reviewNote ?? "")
        }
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
                if app.project != nil {
                    UsageFacts(app: app)
                }
                if let p = app.project {
                    MemoryFacts(memory: ProjectMemory(projectId: p.id)) { app.openFile($0) }
                }
                factSection("Always allowed") {
                    if app.rules.isEmpty {
                        Text("Nothing yet. Choose “Always allow” on a permission card to add a rule.")
                            .scaledFont(size: 10)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(app.rules, id: \.self) { r in
                        HStack {
                            Text(r.label).scaledFont(size: 12, design: .monospaced)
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
            if let r = session.lastUsage?.cacheHitRatio {
                factRow("Cache hit (last turn)", "\(Int((r * 100).rounded()))%")
            }
        }
    }
}

@ViewBuilder
func factSection<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title.uppercased())
            .scaledFont(size: 10, weight: .semibold)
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
    .scaledFont(size: 12)
}

/// Context tab: the project's notes (written by the orchestrator) and the user's instructions file.
struct MemoryFacts: View {
    let memory: ProjectMemory
    let open: (URL) -> Void
    @State private var notes: [String] = []

    var body: some View {
        factSection("Project memory") {
            if notes.isEmpty {
                Text("No notes yet. The orchestrator keeps durable facts here (memory_write).")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
            }
            ForEach(notes, id: \.self) { n in
                Button { open(memory.memoryDir.appendingPathComponent(n)) } label: {
                    Label(n, systemImage: "note.text").scaledFont(size: 12)
                }
                .buttonStyle(.plain)
            }
            Button {
                if !FileManager.default.fileExists(atPath: memory.instructionsURL.path) {
                    try? memory.setInstructions("# Instructions for the orchestrator of this project\n\n")
                }
                NSWorkspace.shared.open(memory.instructionsURL)
            } label: {
                Label("Edit project instructions…", systemImage: "square.and.pencil").scaledFont(size: 12)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .help("Standing instructions added to the orchestrator's role (applies from its next start or handoff)")
        }
        .onAppear { notes = memory.list() }
    }
}

/// Stored cost of the project: total, orchestrator, threads, cache hit.
struct UsageFacts: View {
    @ObservedObject var app: AppModel

    var body: some View {
        let all = app.projectUsage
        let orch = app.session.flatMap { app.usageByThread[$0.threadId] } ?? UsageTotals()
        factSection("Usage (estimated)") {
            factRow("Total cost", all.costText)
            factRow("Orchestrator", orch.costText)
            factRow("Threads", (UsageTotals(costUSD: all.costUSD - orch.costUSD)).costText)
            if let r = all.tokens.cacheHitRatio {
                factRow("Cache hit", "\(Int((r * 100).rounded()))%")
            }
            factRow("Input tokens", all.tokens.totalInput.formatted())
            factRow("Output tokens", all.tokens.outputTokens.formatted())
            factRow("Turns", "\(all.turns)")
        }
    }
}

/// "$0.123" with tokens and cache hit in the tooltip.
struct UsageLabel: View {
    let totals: UsageTotals
    var prefix = ""

    var body: some View {
        Text(prefix + totals.costOrTokensText)
            .scaledFont(size: 11, design: .monospaced)
            .foregroundStyle(.secondary)
            .help(Self.tooltip(totals))
    }

    static func tooltip(_ t: UsageTotals) -> String {
        var s = "Estimated cost \(t.costText) over \(t.turns) turn(s), \(t.tokens.totalInput.formatted()) input and "
            + "\(t.tokens.outputTokens.formatted()) output tokens (Codex turns count tokens only, no cost)"
        if let r = t.tokens.cacheHitRatio { s += ", \(Int((r * 100).rounded()))% from cache" }
        return s
    }
}

/// Orange badge when the last turn read little from the prompt cache.
struct CacheWarning: View {
    @ObservedObject var session: ChatSession

    var body: some View {
        let pct = session.lastUsage?.cacheHitRatio.map { Int(($0 * 100).rounded()) } ?? 0
        Label("Cache \(pct)%", systemImage: "exclamationmark.triangle.fill")
            .scaledFont(size: 10, weight: .medium)
            .foregroundStyle(.orange)
            .help(CacheCheck.hint)
    }
}
