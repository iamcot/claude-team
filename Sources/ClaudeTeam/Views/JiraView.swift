import SwiftUI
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
            MessageScreen(icon: "checklist", title: "Jira",
                          detail: "Sign in to see the Jira issues assigned to you and your team's sprint board. Your browser opens the company Jira sign-in; you need the company network or VPN. ClaudeTeam only reads issues, it never changes them.") {
                Button("Sign In to Jira") { store.signIn() }
                    .buttonStyle(.borderedProminent)
                Text(store.serverHost).scaledFont(size: 10).foregroundStyle(.tertiary)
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

    private struct Group: Identifiable {
        let id: String
        var issues: [JiraIssue]
    }

    /// Grouped by project key, in the server's order (most recently updated first).
    private var groups: [Group] {
        var out: [Group] = []
        for i in store.issues where jiraMatches(i, filter) {
            if let k = out.firstIndex(where: { $0.id == i.project }) { out[k].issues.append(i) }
            else { out.append(Group(id: i.project, issues: [i])) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Assigned to me").scaledFont(size: 12, weight: .semibold)
                if !store.issues.isEmpty { Text(countText).scaledFont(size: 11).foregroundStyle(.secondary) }
                Spacer()
                Toggle("Show resolved", isOn: $store.showResolved).toggleStyle(.checkbox)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var countText: String {
        if let t = store.total, t > store.issues.count { return "\(store.issues.count) of \(t)" }
        return "\(store.issues.count)"
    }

    @ViewBuilder
    private var content: some View {
        if case .failed(let msg) = store.phase {
            MessageScreen(icon: "exclamationmark.triangle", title: "Jira is not available", detail: msg) {
                HStack {
                    Button("Try Again") { store.refresh() }.buttonStyle(.borderedProminent)
                    Button("Sign In Again") { store.signIn() }
                }
            }
        } else if store.phase == .loading && store.issues.isEmpty {
            ProgressView("Loading your issues…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let raw = store.rawText, store.issues.isEmpty {
            RawTextView(text: raw)
        } else if store.issues.isEmpty {
            MessageScreen(icon: "checkmark.circle", title: store.loadedAt == nil ? "Not loaded yet" : "Nothing assigned to you",
                          detail: store.showResolved ? "No issues are assigned to you." : "No open issues are assigned to you.") {
                Button("Reload") { store.refresh() }
            }
        } else {
            List {
                ForEach(groups) { g in
                    Section("\(g.id) (\(g.issues.count))") {
                        ForEach(g.issues) { i in JiraIssueRow(issue: i) { store.showDetail(i.key) } }
                    }
                }
            }
            .listStyle(.inset)
            .overlay(alignment: .top) {
                if store.phase == .loading { ProgressView().controlSize(.small).padding(6) }
            }
        }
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
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
        .contextMenu { JiraIssueMenu(issue: issue) }
        .help("Click for details")
    }
}

struct JiraIssueMenu: View {
    let issue: JiraIssue

    var body: some View {
        Button("Open in Browser") { if let u = issue.url { NSWorkspace.shared.open(u) } }.disabled(issue.url == nil)
        Button("Copy Key") { copyToPasteboard(issue.key) }
        if let u = issue.url { Button("Copy Link") { copyToPasteboard(u.absoluteString) } }
    }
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
    @State private var person: String?
    @State private var query = ""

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
            Text("Search by project key (for example SDFENG) or by board name.")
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
                }
            }
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // Header: board, sprint, dates, progress, filters

    private func header(_ board: JiraBoard) -> some View {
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
                Spacer()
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
                Button("Change Board") { store.changeBoard() }
                    .buttonStyle(.plain)
                    .scaledFont(size: 11)
                    .foregroundStyle(.secondary)
                    .help("Board: \(board.name)")
            }
            if !store.sprintIssues.isEmpty {
                let done = store.sprintIssues.filter { $0.statusCategory == "done" }.count
                HStack(spacing: 8) {
                    ProgressView(value: Double(done), total: Double(store.sprintIssues.count))
                        .frame(maxWidth: 200)
                    Text("\(done) of \(store.sprintIssues.count) done").scaledFont(size: 10).foregroundStyle(.secondary)
                }
            }
            if let g = store.sprint?.goal {
                Text(g).scaledFont(size: 11).foregroundStyle(.secondary).lineLimit(2).help(g)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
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

    private var shown: [JiraIssue] {
        store.sprintIssues.filter { i in
            guard jiraMatches(i, filter) else { return false }
            switch person {
            case nil: return true
            case "": return i.assignee != nil && i.assignee == store.myName
            case let p?: return i.assignee == p
            }
        }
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
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(columns) { col in
                        BoardColumn(title: col.id, color: jiraStatusColor(col.category), issues: col.issues,
                                    me: store.myName) { store.showDetail($0) }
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
    let me: String?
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
                        BoardCard(issue: i, mine: me != nil && i.assignee == me).onTapGesture { onOpen(i.key) }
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
    let issue: JiraIssue
    let mine: Bool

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
                if let a = issue.assignee {
                    Text(initials(a))
                        .scaledFont(size: 9, weight: .semibold)
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(mine ? Color.accentColor : Color.gray))
                        .help(a)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Chrome.contentBackground))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(mine ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.2)))
        .contentShape(Rectangle())
        .contextMenu { JiraIssueMenu(issue: issue) }
    }

    private func initials(_ name: String) -> String {
        let parts = name.split(whereSeparator: { $0 == " " || $0 == "," }).prefix(2)
        return parts.compactMap(\.first).map { String($0).uppercased() }.joined()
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
                Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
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
                        Text(c.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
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
