import SwiftUI
import Charts
import ClaudeTeamCore

/// Right-panel Jira tab: sign in to the company Jira MCP server, then "My Issues" (assigned to the user) or
/// "Sprint Board" (the team's active sprint). Click an issue for its details. Read-only: never calls write tools.
struct JiraPanel: View {
    @ObservedObject var store: JiraStore
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            if store.signedIn && store.phase != .signingIn {
                topBar
                Divider()
                Group {
                    switch store.mode {
                    case .mine: MyIssuesView(store: store, filter: filter)
                    case .board: SprintBoardView(store: store, filter: filter)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                signInScreen
            }
        }
        .sheet(isPresented: Binding(get: { store.detailKey != nil }, set: { if !$0 { store.closeDetail() } })) {
            JiraIssueDetailView(store: store)
        }
        .alert(store.askError ?? "", isPresented: Binding(get: { store.askError != nil && store.detailKey == nil },
                                                          set: { if !$0 { store.askError = nil } })) {
            Button("OK") { store.askError = nil }
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Picker("", selection: $store.mode) {
                Text("My Issues").tag(JiraStore.Mode.mine)
                Text("Sprint Board").tag(JiraStore.Mode.board)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            TextField("Filter", text: $filter)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 160)
            Button {
                store.mode == .mine ? store.refresh() : store.refreshBoard(keepSprint: true)
            } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reload")
            Menu {
                if store.webSignedIn {
                    Button("Sign Out of Jira Web (avatars)") { store.signOutWeb() }
                } else {
                    Button("Sign In to Jira Web to Show Avatars…") { store.signInWeb() }
                }
                Divider()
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

    @ViewBuilder
    private var signInScreen: some View {
        switch store.phase {
        case .signingIn:
            MessageScreen(icon: "person.badge.key", title: "Waiting for the browser…",
                          detail: "Sign in to Jira in the browser window that opened and click Allow. This page updates when you are done.") {
                Button("Cancel") { store.cancel() }
            }
        case .failed(let msg):
            MessageScreen(icon: "exclamationmark.triangle", title: "Could not sign in", detail: msg) {
                Button("Sign In Again") { store.signIn() }.buttonStyle(.borderedProminent)
            }
        default:
            if !store.hasServer {
                MessageScreen(icon: "checklist", title: "Jira",
                              detail: "No Jira server is set yet. Enter your company's Jira MCP server in Settings ▸ Jira.") {
                    SettingsLink { Text("Open Settings…") }
                }
            } else {
                MessageScreen(icon: "checklist", title: "Jira",
                              detail: "Sign in to see the Jira issues assigned to you and your team's sprint board. Your browser opens the company Jira sign-in; you need the company network or VPN. ClaudeTeam only reads issues, it never changes them.") {
                    Button("Sign In to Jira") { store.signIn() }
                        .buttonStyle(.borderedProminent)
                    Text(store.serverHost).scaledFont(size: 10).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

func jiraMatches(_ i: JiraIssue, _ filter: String) -> Bool {
    let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return true }
    return [i.key, i.summary, i.status ?? "", i.assignee ?? "", i.type ?? ""].contains { $0.lowercased().contains(q) }
}

func jiraStatusColor(_ category: String?) -> Color {
    switch category ?? "" {
    case "done", "complete", "green": return .green
    case "indeterminate", "in progress", "in_progress", "yellow": return .blue
    default: return .gray
    }
}

// MARK: My issues

struct MyIssuesView: View {
    @ObservedObject var store: JiraStore
    let filter: String
    @State private var managing = false
    /// The filter sheet opens with a new filter ready to edit (+ button).
    @State private var addingFilter = false

    private struct Group: Identifiable {
        let id: String
        var issues: [JiraIssue]
    }

    private var narrowed: [JiraIssue] {
        let list = store.issues.filter { i in
            jiraMatches(i, filter)
                && (store.pickedStatus.isEmpty || store.pickedStatus.contains(i.status ?? ""))
                && (store.pickedType.isEmpty || store.pickedType.contains(i.type ?? ""))
                && (store.pickedPriority.isEmpty || store.pickedPriority.contains(i.priority ?? ""))
                && (store.pickedProject.isEmpty || store.pickedProject.contains(i.project))
        }
        return store.sort.sorted(list)
    }

    /// Groups in order of first appearance in the sorted list.
    private var groups: [Group] {
        var out: [Group] = []
        for i in narrowed {
            let k = store.grouping.key(i)
            if let n = out.firstIndex(where: { $0.id == k }) { out[n].issues.append(i) }
            else { out.append(Group(id: k, issues: [i])) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            // A narrow panel scrolls the bar instead of growing past the column.
            ViewThatFits(in: .horizontal) {
                filterBar
                ScrollView(.horizontal, showsIndicators: false) { filterBar }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $managing, onDismiss: { addingFilter = false }) { JiraFilterManager(store: store, startNew: addingFilter) }
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(store.filters) { f in
                    Button { store.filterId = f.id } label: {
                        if f.id == store.currentFilter.id { Label(f.name, systemImage: "checkmark") } else { Text(f.name) }
                    }
                }
                Divider()
                Button("Manage Filters…") { managing = true }
            } label: {
                Text(store.currentFilter.name).scaledFont(size: 12, weight: .semibold)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(store.currentFilter.jql)
            Button { addingFilter = true; managing = true } label: {
                Image(systemName: "plus").scaledFont(size: 11, weight: .semibold)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Add a custom filter (JQL)")
            if !store.issues.isEmpty { Text(countText).scaledFont(size: 11).foregroundStyle(.secondary) }
            Spacer()
            pickMenu("Status", values: values(\.status), picked: $store.pickedStatus)
            pickMenu("Type", values: values(\.type), picked: $store.pickedType)
            pickMenu("Priority", values: values(\.priority), picked: $store.pickedPriority)
            pickMenu("Project", values: Array(Set(store.issues.map(\.project))).sorted(), picked: $store.pickedProject)
            Menu {
                Picker("Sort by", selection: $store.sort) {
                    ForEach(JiraSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Group by", selection: $store.grouping) {
                    ForEach(JiraGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Sort and group")
        }
    }

    private func values(_ path: KeyPath<JiraIssue, String?>) -> [String] {
        Array(Set(store.issues.compactMap { $0[keyPath: path] })).sorted()
    }

    /// Multi-select menu; the label shows how many values are picked.
    private func pickMenu(_ title: String, values: [String], picked: Binding<Set<String>>) -> some View {
        Menu {
            ForEach(values, id: \.self) { v in
                Button {
                    if picked.wrappedValue.contains(v) { picked.wrappedValue.remove(v) } else { picked.wrappedValue.insert(v) }
                } label: {
                    if picked.wrappedValue.contains(v) { Label(v, systemImage: "checkmark") } else { Text(v) }
                }
            }
            if !picked.wrappedValue.isEmpty {
                Divider()
                Button("Show All") { picked.wrappedValue = [] }
            }
        } label: {
            Text(picked.wrappedValue.isEmpty ? title : "\(title) (\(picked.wrappedValue.count))")
                .scaledFont(size: 11)
                .foregroundStyle(picked.wrappedValue.isEmpty ? Color.secondary : Color.accentColor)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(values.isEmpty)
    }

    private var countText: String {
        let n = narrowed.count
        if n != store.issues.count { return "\(n) of \(store.issues.count)" }
        if let t = store.total, t > store.issues.count { return "\(store.issues.count) of \(t)" }
        return "\(store.issues.count)"
    }

    @ViewBuilder
    private var content: some View {
        if case .failed(let msg) = store.phase {
            MessageScreen(icon: "exclamationmark.triangle", title: "Jira is not available", detail: msg) {
                HStack {
                    Button("Try Again") { store.refresh() }.buttonStyle(.borderedProminent)
                    Button("Manage Filters…") { managing = true }
                    Button("Sign In Again") { store.signIn() }
                }
            }
        } else if store.phase == .loading && store.issues.isEmpty {
            ProgressView("Loading your issues…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let raw = store.rawText, store.issues.isEmpty {
            RawTextView(text: raw)
        } else if store.issues.isEmpty {
            MessageScreen(icon: "checkmark.circle", title: store.loadedAt == nil ? "Not loaded yet" : "No issues",
                          detail: "Nothing matches the filter \"\(store.currentFilter.name)\".") {
                Button("Reload") { store.refresh() }
            }
        } else {
            List {
                ForEach(groups) { g in
                    if store.grouping == .none {
                        ForEach(g.issues) { i in JiraIssueRow(issue: i) { store.showDetail(i.key) } }
                    } else {
                        Section("\(g.id) (\(g.issues.count))") {
                            ForEach(g.issues) { i in JiraIssueRow(issue: i) { store.showDetail(i.key) } }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .overlay(alignment: .top) {
                if store.phase == .loading { ProgressView().controlSize(.small).padding(6) }
            }
        }
    }
}

/// Add, rename, edit (JQL), reorder and delete the saved filters of My Issues.
struct JiraFilterManager: View {
    @ObservedObject var store: JiraStore
    /// Opens with a new filter added and selected.
    var startNew = false
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Filters").scaledFont(size: 13, weight: .semibold)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    List(selection: $selection) {
                        ForEach(store.filters) { f in Text(f.name).tag(f.id as String?) }
                            .onMove { store.filters.move(fromOffsets: $0, toOffset: $1) }
                    }
                    HStack(spacing: 4) {
                        Button { add() } label: { Image(systemName: "plus") }.help("New filter")
                        Button { remove() } label: { Image(systemName: "minus") }
                            .disabled(selection == nil || store.filters.count <= 1)
                            .help("Delete the selected filter")
                        Spacer()
                        Button("Restore Defaults") {
                            store.filters = JiraFilter.defaults
                            selection = store.filters.first?.id
                        }
                        .controlSize(.small)
                    }
                    .buttonStyle(.borderless)
                    .padding(6)
                }
                .frame(width: 210)
                Divider()
                if let id = selection, store.filters.contains(where: { $0.id == id }) {
                    Form {
                        TextField("Name", text: field(id, \.name))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("JQL").scaledFont(size: 11).foregroundStyle(.secondary)
                            TextEditor(text: field(id, \.jql))
                                .font(.system(size: 12, design: .monospaced))
                                .frame(minHeight: 90)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                            Text("For example: assignee = currentUser() AND project = ABC AND resolution = Unresolved ORDER BY priority DESC")
                                .scaledFont(size: 10).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Button("Use This Filter") {
                            store.filterId = id
                            store.refresh()
                            dismiss()
                        }
                    }
                    .formStyle(.grouped)
                } else {
                    Text("Select a filter").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(width: 680, height: 420)
        .onAppear { if startNew { add() } else { selection = store.currentFilter.id } }
    }

    /// Binding to one field of the filter with `id` (by id, so deleting another filter cannot break it).
    private func field(_ id: String, _ path: WritableKeyPath<JiraFilter, String>) -> Binding<String> {
        Binding(
            get: { store.filters.first { $0.id == id }?[keyPath: path] ?? "" },
            set: { v in
                if let i = store.filters.firstIndex(where: { $0.id == id }) { store.filters[i][keyPath: path] = v }
            })
    }

    private func add() {
        let f = JiraFilter(id: UUID().uuidString, name: "New filter",
                           jql: "assignee = currentUser() AND resolution = Unresolved ORDER BY updated DESC")
        store.filters.append(f)
        selection = f.id
    }

    private func remove() {
        guard let id = selection, store.filters.count > 1 else { return }
        store.filters.removeAll { $0.id == id }
        if store.filterId == id { store.filterId = store.filters[0].id }
        selection = store.filters.first?.id
    }
}

struct JiraIssueRow: View {
    let issue: JiraIssue
    var showAssignee = false
    let onOpen: () -> Void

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
                    if let s = issue.status { StatusPill(text: s, color: jiraStatusColor(issue.statusCategory)) }
                    if let t = issue.type { Text(t) }
                    if let p = issue.priority { Text("· \(p)") }
                    if showAssignee, let a = issue.assignee { Text("· \(a)") }
                    if let d = issue.due { Text("· due \(d)") }
                    if let u = issue.updated { Text("· updated \(relativeDate(u))") }
                }
                .scaledFont(size: 10)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            OpenInBrowserButton(url: issue.url)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
        .contextMenu { JiraIssueMenu(issue: issue) }
        .help("Click for details")
    }
}

/// Small arrow that opens the issue on the Jira web site (the row itself opens the detail view).
struct OpenInBrowserButton: View {
    let url: URL?

    var body: some View {
        if let url {
            Button { NSWorkspace.shared.open(url) } label: {
                Image(systemName: "arrow.up.right.square").scaledFont(size: 11)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Open in Jira (browser)")
        }
    }
}

struct JiraIssueMenu: View {
    let issue: JiraIssue

    var body: some View {
        if let store = JiraStore.current {
            Button("Work on This with Claude") { store.workOn(issue) }
            Button("Investigate (Find Root Cause)") { store.investigateIssue(issue) }
            Menu("Ask Claude") {
                ForEach(JiraPrompts.issueQuestions, id: \.self) { q in Button(q) { store.ask(q, about: issue) } }
                Divider()
                Button("Your Own Question…") { store.showDetail(issue.key) }
            }
            ForEach(store.linkedThreads[issue.key] ?? []) { t in
                Button("Open Thread: \(t.title)") { store.openThread?(t.id) }
            }
            Divider()
        }
        Button("Open in Browser") { if let u = issue.url { NSWorkspace.shared.open(u) } }.disabled(issue.url == nil)
        Button("Copy Key") { copyToPasteboard(issue.key) }
        if let u = issue.url { Button("Copy Link") { copyToPasteboard(u.absoluteString) } }
    }
}

/// 5 → "5", 2.5 → "2.5".
func fmt(_ v: Double) -> String {
    v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
}

func copyToPasteboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

private let relativeFormatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f
}()

func relativeDate(_ d: Date) -> String { relativeFormatter.localizedString(for: d, relativeTo: Date()) }

struct StatusPill: View {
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

struct RawTextView: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(text)
                .scaledFont(size: 11, design: .monospaced)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
    }
}

// MARK: Sprint board

struct SprintBoardView: View {
    @ObservedObject var store: JiraStore
    let filter: String
    /// nil = everyone, "" = only me, else a person's name.
    /// "" = everyone, "\u{1}me" = only mine, else a person's name (kept between launches).
    @AppStorage("claudeteam.jira.boardPerson") private var personSetting = ""
    private var person: String? {
        get { personSetting.isEmpty ? nil : personSetting == Self.meTag ? "" : personSetting }
        nonmutating set { personSetting = newValue == nil ? "" : newValue == "" ? Self.meTag : newValue! }
    }
    private static let meTag = "\u{1}me"
    @State private var query = ""
    @AppStorage("claudeteam.jira.boardPage") private var page: Page = .board
    @State private var editingFilter = false
    @State private var askingSprint = false
    /// Redraws when Settings switches the burndown between points and issues.
    @AppStorage(JiraStore.byPointsKey) private var byPointsSetting = true

    enum Page: String { case board, health, changes }  // RawRepresentable: stored by @AppStorage

    var body: some View {
        if let board = store.board {
            VStack(spacing: 0) {
                header(board)
                Divider()
                boardContent.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            picker
        }
    }

    // Board picker

    private var picker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose your team's board").scaledFont(size: 13, weight: .semibold)
            Text("Search by project key (for example ABC) or by board name.")
                .scaledFont(size: 11).foregroundStyle(.secondary)
            HStack {
                TextField("Project key or board name", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { store.searchBoards(query) }
                Button("Search") { store.searchBoards(query) }
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !store.myProjects.isEmpty {
                HStack(spacing: 6) {
                    Text("Your projects:").scaledFont(size: 11).foregroundStyle(.secondary)
                    ForEach(store.myProjects, id: \.self) { p in
                        Button(p) { query = p; store.searchBoards(p) }.controlSize(.small)
                    }
                }
            }
            if store.searchingBoards {
                ProgressView().controlSize(.small)
            } else if case .failed(let msg) = store.boardPhase {
                Text(msg).foregroundStyle(.red).textSelection(.enabled)
            } else if let found = store.boardResults {
                if found.isEmpty {
                    Text("No boards found.").foregroundStyle(.secondary)
                } else {
                    List(found) { b in
                        HStack {
                            Text(b.name)
                            if let t = b.type { Text(t).scaledFont(size: 10).foregroundStyle(.secondary) }
                            Spacer()
                            Text("#\(b.id)").scaledFont(size: 10).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { store.choose(b) }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
            .scrollContentBackground(.hidden)
                }
            }
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // Header: board, sprint, dates, progress, filters

    /// Wide: sprint | burndown | pages and filters. Narrower panels drop the burndown, then stack the rows,
    /// so the header never pushes the panel (and its window buttons) wider than the column.
    private func header(_ board: JiraBoard) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                sprintInfo.frame(width: 300, alignment: .leading)
                if let s = store.sprint, let start = s.start, let end = s.end, !store.sprintIssues.isEmpty {
                    BurndownChart(issues: store.sprintIssues, start: start, end: end, byPoints: store.byPoints)
                        .frame(width: 320, height: 85)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 6) {
                    pagePicker
                    controls(board)
                }
            }
            VStack(alignment: .trailing, spacing: 6) {
                HStack(alignment: .top, spacing: 12) {
                    sprintInfo.frame(width: 260, alignment: .leading)
                    Spacer(minLength: 0)
                    pagePicker
                }
                controls(board)
            }
            VStack(alignment: .leading, spacing: 6) {
                sprintInfo.frame(maxWidth: .infinity, alignment: .leading)
                pagePicker
                ScrollView(.horizontal, showsIndicators: false) { controls(board) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var sprintInfo: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if store.sprints.count > 1 {
                    Menu {
                        ForEach(store.sprints) { s in Button(s.name) { store.chooseSprint(s) } }
                    } label: {
                        Text(store.sprint?.name ?? "Sprint").scaledFont(size: 12, weight: .semibold)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } else {
                    Text(store.sprint?.name ?? "No active sprint").scaledFont(size: 12, weight: .semibold)
                }
                if let s = store.sprint { Text(dates(s)).scaledFont(size: 10).foregroundStyle(.secondary) }
            }
            if !store.sprintIssues.isEmpty {
                let pts = store.byPoints
                let total = store.sprintIssues.reduce(0) { $0 + JiraBurndown.weight($1, points: pts) }
                let done = store.sprintIssues.filter { JiraSprintHealth.category($0) == 2 }
                    .reduce(0) { $0 + JiraBurndown.weight($1, points: pts) }
                HStack(spacing: 8) {
                    ProgressView(value: done, total: max(total, 1))
                        .frame(maxWidth: 200)
                    Text("\(fmt(done)) of \(fmt(total)) \(pts ? "points" : "issues") done")
                        .scaledFont(size: 10).foregroundStyle(.secondary)
                }
            }
            if let g = store.sprint?.goal { SprintGoal(text: g) }
        }
    }

    private var pagePicker: some View {
        Picker("", selection: $page) {
            Text("Board").tag(Page.board)
            Text(healthTitle).tag(Page.health)
            Text(changesTitle).tag(Page.changes)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .controlSize(.small)
    }

    private func controls(_ board: JiraBoard) -> some View {
        HStack(spacing: 10) {
            Menu {
                Button("Everyone") { person = nil }
                if store.myName != nil { Button("Only Mine") { person = "" } }
                Divider()
                ForEach(people, id: \.self) { p in Button(p) { person = p } }
            } label: {
                Label(personLabel, systemImage: "person.crop.circle").scaledFont(size: 11)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Button { askingSprint = true } label: {
                Label("Ask Claude", systemImage: "sparkles").scaledFont(size: 11).lineLimit(1).fixedSize()
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .help("Ask the orchestrator about this sprint (the board's data is sent with the question)")
            .popover(isPresented: $askingSprint) { SprintAskView(store: store) { askingSprint = false } }
            Button { editingFilter = true } label: {
                Label(store.boardJQL.isEmpty ? "Team filter" : "Filtered", systemImage: "line.3.horizontal.decrease.circle")
                    .scaledFont(size: 11).lineLimit(1).fixedSize()
            }
            .buttonStyle(.plain)
            .foregroundStyle(store.boardJQL.isEmpty ? Color.secondary : Color.accentColor)
            .help(store.boardJQL.isEmpty ? "Show only part of the board (JQL), e.g. your component" : store.boardJQL)
            .popover(isPresented: $editingFilter) { BoardFilterEditor(store: store) }
            Button("Change Board") { store.changeBoard() }
                .buttonStyle(.plain)
                .scaledFont(size: 11)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(.secondary)
                .help("Board: \(board.name)")
        }
    }

    private var healthTitle: String {
        let n = store.health.map { Set($0.warnings.keys).count } ?? 0
        return n > 0 ? "Health (\(n))" : "Health"
    }

    private var changesTitle: String {
        guard let c = store.changes, c.since != nil else { return "Changes" }
        let n = c.moved.count + c.added.count + c.removed.count + c.reassigned.count
        return n > 0 ? "Changes (\(n))" : "Changes"
    }

    private func dates(_ s: JiraSprint) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        var parts: [String] = []
        if let a = s.start, let b = s.end { parts.append("\(f.string(from: a)) – \(f.string(from: b))") }
        if let e = s.end {
            let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                                       to: Calendar.current.startOfDay(for: e)).day ?? 0
            parts.append(days >= 0 ? "\(days) day\(days == 1 ? "" : "s") left" : "ended")
        }
        return parts.joined(separator: " · ")
    }

    private var people: [String] {
        var seen: [String] = []
        for i in store.sprintIssues { if let a = i.assignee, !seen.contains(a) { seen.append(a) } }
        return seen.sorted()
    }

    private var personLabel: String {
        switch person {
        case nil: return "Everyone"
        case "": return "Only mine"
        case let p?: return p
        }
    }

    private func personMatches(_ i: JiraIssue) -> Bool {
        switch person {
        case nil: return true
        case "": return i.assignee != nil && i.assignee == store.myName
        case let p?: return i.assignee == p
        }
    }

    private var shown: [JiraIssue] {
        store.sprintIssues.filter { jiraMatches($0, filter) && personMatches($0) }
    }

    private struct Column: Identifiable {
        let id: String
        let category: String?
        var issues: [JiraIssue]
    }

    /// One column per status: to do, then in progress, then done; same category in the server's order.
    private var columns: [Column] {
        func rank(_ c: String?) -> Int {
            switch c ?? "" {
            case "done", "complete": return 2
            case "indeterminate", "in progress", "in_progress": return 1
            default: return 0
            }
        }
        var cols: [Column] = []
        for i in store.sprintIssues {
            let s = i.status ?? "No status"
            if !cols.contains(where: { $0.id == s }) { cols.append(Column(id: s, category: i.statusCategory, issues: [])) }
        }
        let visible = shown
        for k in cols.indices { cols[k].issues = visible.filter { ($0.status ?? "No status") == cols[k].id } }
        return cols.enumerated().sorted { a, b in
            let ra = rank(a.element.category), rb = rank(b.element.category)
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    @ViewBuilder
    private var boardContent: some View {
        if case .failed(let msg) = store.boardPhase {
            MessageScreen(icon: "exclamationmark.triangle", title: "Could not load the board", detail: msg) {
                HStack {
                    Button("Try Again") { store.refreshBoard(keepSprint: true) }.buttonStyle(.borderedProminent)
                    Button("Change Board") { store.changeBoard() }
                }
            }
        } else if store.boardPhase == .loading && store.sprintIssues.isEmpty {
            ProgressView("Loading the sprint…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.sprint == nil && store.boardLoadedAt != nil {
            MessageScreen(icon: "calendar", title: "No active sprint",
                          detail: "This board has no active sprint right now.") {
                Button("Change Board") { store.changeBoard() }
            }
        } else if let raw = store.sprintRaw, store.sprintIssues.isEmpty {
            RawTextView(text: raw)
        } else if page == .health {
            SprintHealthView(store: store, keep: { i in jiraMatches(i, filter) && personMatches(i) })
        } else if page == .changes {
            SprintChangesView(store: store, keep: { i in jiraMatches(i, filter) && personMatches(i) })
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(columns) { col in
                        BoardColumn(title: col.id, color: jiraStatusColor(col.category), issues: col.issues, client: store.client,
                                    linked: store.linkedThreads, openThread: { store.openThread?($0) },
                                    me: store.myName, health: store.health) { store.showDetail($0) }
                    }
                }
                .padding(12)
            }
            .overlay(alignment: .top) {
                if store.boardPhase == .loading { ProgressView().controlSize(.small).padding(6) }
            }
        }
    }
}

private struct BoardColumn: View {
    let title: String
    let color: Color
    let issues: [JiraIssue]
    let client: JiraClient
    let linked: [String: [ChatThread]]
    let openThread: (String) -> Void
    let me: String?
    let health: JiraSprintHealth?
    let onOpen: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title.uppercased()).scaledFont(size: 10, weight: .semibold).foregroundStyle(.secondary)
                Text("\(issues.count)").scaledFont(size: 10).foregroundStyle(.tertiary)
            }
            ScrollView(.vertical) {
                LazyVStack(spacing: 6) {
                    ForEach(issues) { i in
                        BoardCard(issue: i, mine: me != nil && i.assignee == me, client: client,
                                  threads: linked[i.key] ?? [], openThread: openThread, days: health?.daysInStatus[i.key],
                                  warnings: health?.warnings[i.key] ?? []).onTapGesture { onOpen(i.key) }
                    }
                }
            }
        }
        .padding(8)
        .frame(width: 230)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
    }
}

private struct BoardCard: View {
    @Environment(\.inGlass) private var inGlass
    let issue: JiraIssue
    let mine: Bool
    let client: JiraClient
    var threads: [ChatThread] = []
    var openThread: (String) -> Void = { _ in }
    var days: Int?
    var warnings: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(issue.summary.isEmpty ? "(no summary)" : issue.summary)
                .scaledFont(size: 12)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                Text(issue.key).scaledFont(size: 10, weight: .semibold, design: .monospaced).foregroundStyle(.secondary)
                if let t = issue.type { Text(t).scaledFont(size: 10).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                OpenInBrowserButton(url: issue.url)
                if let t = threads.first {
                    Button { openThread(t.id) } label: {
                        Image(systemName: "bubble.left.and.bubble.right.fill").scaledFont(size: 10)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .help("Claude thread: \(t.title) (\(t.status.rawValue))")
                }
                if let p = issue.points {
                    Text(fmt(p))
                        .scaledFont(size: 9, weight: .semibold)
                        .padding(.horizontal, 4)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                        .help("Story points")
                }
                if !warnings.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .scaledFont(size: 10)
                        .foregroundStyle(.orange)
                        .help(warnings.joined(separator: "\n"))
                }
                if let d = days {
                    Text("\(d)d")
                        .scaledFont(size: 9, weight: .semibold)
                        .foregroundStyle(d >= 7 ? Color.red : d >= 3 ? Color.orange : Color.secondary)
                        .help("\(d) day\(d == 1 ? "" : "s") in \(issue.status ?? "this status")")
                }
                if let a = issue.assignee {
                    JiraAvatar(name: a, url: issue.avatarURL, client: client, highlight: mine, size: 20)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(inGlass ? Color.primary.opacity(0.06) : Chrome.contentBackground))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(mine ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.2)))
        .contentShape(Rectangle())
        .contextMenu { JiraIssueMenu(issue: issue) }
    }

}

/// JQL kept with the board and added to the sprint query, e.g. `component in (Team_A)`.
struct BoardFilterEditor: View {
    @ObservedObject var store: JiraStore
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Team filter").scaledFont(size: 12, weight: .semibold)
            Text("JQL added to the sprint (board, Health and Changes). Also in Settings ▸ Jira.")
                .scaledFont(size: 10).foregroundStyle(.secondary)
            TextField("component in (Team_A)", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .onSubmit(apply)
            HStack {
                Button("Clear") { text = ""; apply() }.disabled(store.boardJQL.isEmpty)
                Spacer()
                Button("Apply", action: apply).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 380)
        .onAppear { text = store.boardJQL }
    }

    private func apply() {
        store.setBoardJQL(text)
        dismiss()
    }
}

/// Sprint goal in two lines; hovering shows all of it.
struct SprintGoal: View {
    let text: String
    @State private var hovering = false

    var body: some View {
        Text(text)
            .scaledFont(size: 11)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .onHover { hovering = $0 }
            .popover(isPresented: $hovering, arrowEdge: .bottom) {
                ScrollView {
                    Text(text)
                        .scaledFont(size: 12)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(width: 420)
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
            }
    }
}

/// Issues left per day (count) against the ideal straight line from start to end.
struct BurndownChart: View {
    let issues: [JiraIssue]
    let start: Date
    let end: Date
    var byPoints = false

    var body: some View {
        let pts = JiraBurndown.points(issues: issues, start: start, end: end, byPoints: byPoints)
        let total = issues.reduce(0) { $0 + JiraBurndown.weight($1, points: byPoints) }
        Chart {
            LineMark(x: .value("Day", start), y: .value("Ideal", total), series: .value("Line", "Ideal"))
                .foregroundStyle(Color.secondary.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            LineMark(x: .value("Day", end), y: .value("Ideal", 0), series: .value("Line", "Ideal"))
                .foregroundStyle(Color.secondary.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            ForEach(pts, id: \.day) { p in
                LineMark(x: .value("Day", p.day), y: .value("Remaining", p.remaining), series: .value("Line", "Remaining"))
                    .foregroundStyle(Color.red)
                    .interpolationMethod(.stepEnd)
            }
            if let last = pts.last {
                PointMark(x: .value("Day", last.day), y: .value("Remaining", last.remaining))
                    .foregroundStyle(Color.red)
                    .symbolSize(20)
                    .annotation(position: .top, alignment: .trailing) {
                        Text("\(fmt(last.remaining)) \(byPoints ? "pts" : "") left").scaledFont(size: 9).foregroundStyle(.secondary)
                    }
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: 0...max(total, 1))
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: false)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3))
        }
        .help(byPoints ? "Burndown: story points not done per day. Dashed: ideal line."
                       : "Burndown: issues not done per day (no story points found; see Settings ▸ Jira). Dashed: ideal line.")
    }
}

/// Jira avatar (loaded through `JiraClient`, cached there); initials until it loads or when it cannot.
struct JiraAvatar: View {
    let name: String
    let url: URL?
    let client: JiraClient
    var highlight = false
    var size: CGFloat = 20
    @State private var image: NSImage?
    @State private var reload = 0

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Text(Self.initials(name))
                    .scaledFont(size: size * 0.45, weight: .semibold)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.gray)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(highlight ? Color.accentColor : Color.clear, lineWidth: 2))
        .help(name)
        .task(id: "\(url?.absoluteString ?? "")#\(reload)") {
            guard let url else { return }
            image = await client.avatar(url).flatMap { NSImage(data: $0) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jiraWebSession)) { _ in reload += 1 }
    }

    /// "Bui, An" → "AB" (Jira writes "Last, First"); "An Bui" → "AB".
    static func initials(_ name: String) -> String {
        let parts: [Substring]
        if name.contains(",") {
            parts = name.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces)[...] }.reversed()
        } else {
            parts = name.split(separator: " ")
        }
        return parts.prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined()
    }
}

/// Description or comment with its formatting: Jira's rendered HTML when the server sends it, else the
/// server's Markdown (mcp-atlassian escapes `*` and leaves `{*}` from Jira's wiki markup, cleaned up here).
struct JiraRichText: View {
    let html: String?
    let text: String
    @State private var rendered: AttributedString?
    @State private var height: CGFloat = 40

    var body: some View {
        if (html ?? "").isEmpty, JiraMarkdownView.markedJS != nil {
            // Markdown from the server: rendered as GFM (tables, lists) in a small web view.
            JiraMarkdownView(markdown: text, height: $height)
                .frame(height: height)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(rendered ?? AttributedString(text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .task(id: (html ?? "") + text) { rendered = render() }
        }
    }

    private func render() -> AttributedString? {
        if let html, !html.isEmpty, let a = Self.fromHTML(html) { return a }
        return Self.fromMarkdown(text)
    }

    /// HTML → attributed text in the system font and text colour. Images are dropped first: they would be
    /// fetched synchronously and need Jira's web sign-in anyway.
    static func fromHTML(_ html: String) -> AttributedString? {
        let noImages = html.replacingOccurrences(of: "<img[^>]*>", with: "", options: .regularExpression)
        let page = """
        <meta charset="utf-8"><style>
        body { font-family: -apple-system, sans-serif; font-size: 13px; }
        pre, code, tt { font-family: Menlo, monospace; font-size: 12px; }
        table { border-collapse: collapse; } td, th { border: 1px solid #8884; padding: 2px 6px; }
        </style>\(noImages)
        """
        guard let ns = try? NSMutableAttributedString(
            data: Data(page.utf8),
            options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue],
            documentAttributes: nil) else { return nil }
        // Follow light/dark mode: the HTML importer fixes black text.
        let all = NSRange(location: 0, length: ns.length)
        ns.enumerateAttribute(.link, in: all) { link, range, _ in
            if link == nil { ns.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range) }
        }
        while ns.string.hasSuffix("\n") { ns.deleteCharacters(in: NSRange(location: ns.length - 1, length: 1)) }
        // SwiftUI's Text draws SwiftUI fonts and colours, not AppKit ones: copy them over (bold, code, headings).
        // Fonts are read from the NSAttributedString (NSFont is not Sendable, so not read through AttributedString runs).
        var fonts: [(NSRange, Font)] = []
        ns.enumerateAttribute(.font, in: NSRange(location: 0, length: ns.length)) { v, r, _ in
            if let f = v as? NSFont { fonts.append((r, Font(f as CTFont))) }
        }
        guard var out = try? AttributedString(ns, including: \.appKit) else { return nil }
        for (r, f) in fonts {
            if let range = Range(r, in: out) { out[range].font = f }
        }
        for run in out.runs {
            if let c = run.appKit.foregroundColor, run.link == nil { out[run.range].foregroundColor = Color(nsColor: c) }
        }
        return out
    }

    static func fromMarkdown(_ s: String) -> AttributedString? {
        var t = s.replacingOccurrences(of: "{\\*\\*}", with: "**")
        t = t.replacingOccurrences(of: "{\\*}", with: "*")
        for c in ["*", "_", "-", "+", "#", "[", "]", "(", ")", "!", "{", "}", "|", "~", "`", ">"] {
            t = t.replacingOccurrences(of: "\\" + c, with: c)
        }
        t = t.replacingOccurrences(of: "{**}", with: "**")
        // Jira bullets ("* item", "** sub item") → "• item".
        let lines = t.components(separatedBy: "\n").map { line -> String in
            guard let r = line.range(of: #"^(\*+|#+|-)\s+"#, options: .regularExpression) else { return line }
            let marker = line[r].trimmingCharacters(in: .whitespaces)
            let depth = marker == "-" ? 1 : max(1, marker.count > 2 ? marker.count / 2 : marker.count)
            return String(repeating: "    ", count: depth - 1) + "• " + line[r.upperBound...]
        }
        return try? AttributedString(markdown: lines.joined(separator: "\n"),
                                     options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    }
}

/// Under the issue title: "Work on this", ready-made questions, and a field for your own question.
struct IssueAskBar: View {
    @ObservedObject var store: JiraStore
    let issue: JiraIssue
    @State private var question = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { store.workOn(issue) } label: { Label("Work on This", systemImage: "hammer") }
                    .buttonStyle(.borderedProminent)
                    .help("The orchestrator starts a thread for this issue, with its description and comments")
                Button { store.investigateIssue(issue) } label: { Label("Investigate", systemImage: "stethoscope") }
                    .help("Find the root cause of this bug: guesses are tested by threads in parallel, results show in the Incident tab")
                TextField("Ask Claude about this issue…", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
                Button("Ask", action: send).disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
                Menu {
                    ForEach(JiraPrompts.issueQuestions, id: \.self) { q in Button(q) { store.ask(q, about: issue) } }
                } label: { Image(systemName: "text.bubble") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Ready-made questions")
                if store.preparing == issue.key { ProgressView().controlSize(.small) }
            }
            if let threads = store.linkedThreads[issue.key], !threads.isEmpty {
                HStack(spacing: 6) {
                    Text("Threads:").scaledFont(size: 10).foregroundStyle(.secondary)
                    ForEach(threads) { t in
                        Button(t.title) { store.openThread?(t.id); store.closeDetail() }
                            .buttonStyle(.link)
                            .scaledFont(size: 10)
                    }
                }
            }
            if let e = store.askError {
                Text(e).scaledFont(size: 10).foregroundStyle(.red)
            }
        }
    }

    private func send() {
        store.ask(question, about: issue)
        question = ""
    }
}

/// Popover of the board's "Ask Claude": ready-made questions or your own, sent with the sprint's data.
struct SprintAskView: View {
    @ObservedObject var store: JiraStore
    let close: () -> Void
    @State private var question = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ask Claude about this sprint").scaledFont(size: 12, weight: .semibold)
            Text("The orchestrator gets the sprint as the board shows it: issues, workload, warnings and changes.")
                .scaledFont(size: 10).foregroundStyle(.secondary)
            ForEach(JiraPrompts.sprintQuestions, id: \.self) { q in
                Button(q) { send(q) }.buttonStyle(.link)
            }
            HStack {
                TextField("Your question…", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { send(question) }
                Button("Ask") { send(question) }
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let e = store.askError { Text(e).scaledFont(size: 10).foregroundStyle(.red) }
        }
        .padding(14)
        .frame(width: 400)
    }

    private func send(_ q: String) {
        store.askSprint(q)
        if store.askError == nil { close() }
    }
}

// MARK: Sprint health and changes

struct SprintHealthView: View {
    @ObservedObject var store: JiraStore
    let keep: (JiraIssue) -> Bool

    var body: some View {
        if let h = store.health {
            List {
                if store.healthLoading || store.healthNote != nil {
                    HStack(spacing: 6) {
                        if store.healthLoading {
                            ProgressView().controlSize(.small)
                            Text("Reading status dates and linked code…")
                        }
                        if let n = store.healthNote { Text(n).foregroundStyle(.secondary) }
                    }
                    .scaledFont(size: 11)
                }
                Section("Workload") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                        GridRow {
                            Text("Person")
                            Text("To do")
                            Text("In progress")
                            Text("Done")
                        }
                        .foregroundStyle(.secondary)
                        ForEach(h.workload, id: \.person) { l in
                            GridRow {
                                HStack(spacing: 6) {
                                    JiraAvatar(name: l.person, url: store.sprintIssues.first { $0.assignee == l.person }?.avatarURL,
                                               client: store.client, size: 18)
                                    Text(l.person).fontWeight(l.person == store.myName ? .semibold : .regular)
                                }
                                Text("\(l.todo)")
                                Text("\(l.inProgress)").foregroundStyle(l.inProgress >= 3 ? Color.orange : Color.primary)
                                Text("\(l.done)")
                            }
                        }
                    }
                    .scaledFont(size: 11)
                }
                flags("Stuck (3+ days in the same status)", h.stuck.filter { keep($0.issue) }, empty: "Nothing is stuck.")
                flags("Code and Jira don't match", h.mismatches.filter { keep($0.issue) }, empty: "Linked code matches the board.")
                let late = h.addedLate.filter(keep)
                Section("Added after the sprint started (\(late.count))") {
                    if late.isEmpty { Text("No scope added.").foregroundStyle(.secondary) }
                    ForEach(late) { i in JiraIssueRow(issue: i, showAssignee: true) { store.showDetail(i.key) } }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func flags(_ title: String, _ list: [JiraSprintHealth.Flag], empty: String) -> some View {
        Section("\(title) (\(list.count))") {
            if list.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(list, id: \.issue.key) { f in
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.text).scaledFont(size: 10, weight: .semibold).foregroundStyle(.orange)
                    JiraIssueRow(issue: f.issue, showAssignee: true) { store.showDetail(f.issue.key) }
                }
            }
        }
    }
}

struct SprintChangesView: View {
    @ObservedObject var store: JiraStore
    let keep: (JiraIssue) -> Bool

    var body: some View {
        if let c = store.changes, let since = c.since {
            List {
                Text("Since \(since). The app saves the sprint each time it loads, once a day is enough.")
                    .scaledFont(size: 10).foregroundStyle(.secondary)
                let moved = c.moved.filter { keep($0.issue) }
                Section("Moved (\(moved.count))") {
                    ForEach(moved, id: \.issue.key) { m in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(m.from ?? "?") → \(m.to ?? "?")").scaledFont(size: 10, weight: .semibold).foregroundStyle(.blue)
                            JiraIssueRow(issue: m.issue, showAssignee: true) { store.showDetail(m.issue.key) }
                        }
                    }
                }
                let added = c.added.filter(keep)
                Section("New in the sprint (\(added.count))") {
                    ForEach(added) { i in JiraIssueRow(issue: i, showAssignee: true) { store.showDetail(i.key) } }
                }
                let re = c.reassigned.filter { keep($0.issue) }
                Section("Reassigned (\(re.count))") {
                    ForEach(re, id: \.issue.key) { m in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(m.from ?? "Unassigned") → \(m.to ?? "Unassigned")").scaledFont(size: 10, weight: .semibold).foregroundStyle(.purple)
                            JiraIssueRow(issue: m.issue) { store.showDetail(m.issue.key) }
                        }
                    }
                }
                Section("Removed from the sprint (\(c.removed.count))") {
                    ForEach(c.removed, id: \.key) { r in
                        HStack(spacing: 8) {
                            Text(r.key).scaledFont(size: 11, weight: .semibold, design: .monospaced).foregroundStyle(.secondary)
                            Text(r.entry.summary).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { store.showDetail(r.key) }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        } else {
            MessageScreen(icon: "clock.arrow.circlepath", title: "First look at this sprint",
                          detail: "The app saved today's state of the sprint. From tomorrow this page shows what moved, what was added or removed, and who was reassigned since the last time you opened the board.") {
                EmptyView()
            }
        }
    }
}

// MARK: Issue detail

struct JiraIssueDetailView: View {
    @ObservedObject var store: JiraStore
    @State private var showRaw = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(store.detailKey ?? "").scaledFont(size: 13, weight: .semibold, design: .monospaced)
                if let i = store.detail?.issue {
                    if let s = i.status { StatusPill(text: s, color: jiraStatusColor(i.statusCategory)) }
                    if let t = i.type { Text(t).scaledFont(size: 11).foregroundStyle(.secondary) }
                }
                Spacer()
                if let u = store.detail?.issue.url {
                    Button("Open in Browser") { NSWorkspace.shared.open(u) }
                }
                Button("Close") { store.closeDetail() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            if let i = store.detail?.issue {
                IssueAskBar(store: store, issue: i)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
            Divider()
            if let d = store.detail {
                ScrollView { content(d).padding(16) }
            } else if let e = store.detailError {
                MessageScreen(icon: "exclamationmark.triangle", title: "Could not load the issue", detail: e) {
                    if let k = store.detailKey { Button("Try Again") { store.showDetail(k) } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 620, idealWidth: 720, minHeight: 480, idealHeight: 640)
    }

    private func content(_ d: JiraIssueDetail) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(d.issue.summary).scaledFont(size: 17, weight: .semibold).textSelection(.enabled)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                fact("Assignee", d.issue.assignee)
                fact("Reporter", d.reporter)
                fact("Priority", d.issue.priority)
                fact("Due", d.issue.due)
                fact("Created", d.created.map { $0.formatted(date: .abbreviated, time: .shortened) })
                fact("Updated", d.issue.updated.map { $0.formatted(date: .abbreviated, time: .shortened) })
                fact("Labels", d.labels.isEmpty ? nil : d.labels.joined(separator: ", "))
                fact("Components", d.components.isEmpty ? nil : d.components.joined(separator: ", "))
            }
            .scaledFont(size: 11)
            if let text = d.description {
                section("Description")
                JiraRichText(html: d.descriptionHTML, text: text)
            }
            if !d.related.isEmpty {
                section("Related")
                ForEach(Array(d.related.enumerated()), id: \.offset) { pair in
                    HStack(spacing: 6) {
                        Text(pair.element.relation).scaledFont(size: 10).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                        JiraIssueRow(issue: pair.element.issue) { store.showDetail(pair.element.issue.key) }
                    }
                }
            }
            if !d.comments.isEmpty {
                section("Comments (\(d.comments.count))")
                ForEach(d.comments) { c in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(c.author ?? "Someone").scaledFont(size: 11, weight: .semibold)
                            if let t = c.created { Text(relativeDate(t)).scaledFont(size: 10).foregroundStyle(.secondary) }
                        }
                        JiraRichText(html: c.html, text: c.body)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.07)))
                }
            }
            DisclosureGroup("Raw data from Jira", isExpanded: $showRaw) {
                if showRaw {
                    Text(pretty(d.raw))
                        .scaledFont(size: 10, design: .monospaced)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .scaledFont(size: 11)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func fact(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled)
            }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).scaledFont(size: 12, weight: .semibold).padding(.top, 4)
    }

    private func pretty(_ v: JSONValue) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
