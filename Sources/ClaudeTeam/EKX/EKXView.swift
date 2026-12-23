import SwiftUI
import ClaudeTeamCore

/// The EKX window: sign in to the company knowledge graph, then ask Claude about it (Ask) or search it (Search).
/// Read-only.
struct EKXPanel: View {
    @ObservedObject var store: EKXStore
    @ObservedObject var chats: EKXChatStore
    let openURL: (URL) -> Void
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            if !store.ready {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.signedIn && store.phase != .signingIn {
                topBar
                Divider()
                switch store.mode {
                case .ask: conversation
                case .search:
                    searchBar
                    Divider()
                    content
                }
            } else {
                signInScreen
            }
        }
        .onAppear { if !store.ready { store.start() } }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Circle().fill(healthColor).frame(width: 8, height: 8)
                .help(healthText)
                .onTapGesture { store.checkHealth() }
            Picker("", selection: $store.mode) {
                Text("Ask").tag(EKXStore.Mode.ask)
                Text("Search").tag(EKXStore.Mode.search)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 0)
            if store.mode == .ask {
                conversationList
                Button { chats.startNew() } label: { Image(systemName: "square.and.pencil") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("New conversation")
            }
            menu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: Ask

    @ViewBuilder
    private var conversation: some View {
        if let s = chats.session {
            ChatView(session: s, placeholder: "Ask about a term, product or component…",
                     emptyText: "Ask anything about the company wiki. Claude looks it up in EKX and answers here.",
                     onDecide: { _, _ in })
                .id(chats.currentId)
        } else {
            MessageScreen(icon: "books.vertical", title: "Ask EKX",
                          detail: "Claude Code is not ready. Check the claude path in Settings, then try again.") {
                Button("Try Again") { chats.openIfNeeded() }
            }
            .onAppear { chats.openIfNeeded() }
        }
    }

    private var conversationList: some View {
        Menu {
            ForEach(chats.conversations) { c in
                Button { chats.open(c) } label: {
                    if c.id == chats.currentId { Label(c.title, systemImage: "checkmark") } else { Text(c.title) }
                }
            }
            if let id = chats.currentId, chats.conversations.contains(where: { $0.id == id }) {
                Divider()
                Button("Remove This Conversation from the List") { chats.remove(id) }
            }
        } label: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(chats.conversations.isEmpty)
        .help("Earlier conversations")
    }

    // MARK: Search bar

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Search the company wiki", text: $store.query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searching)
                    .onSubmit { store.search() }
                    .onChange(of: store.query) { _, _ in store.typed() }
                if store.phase == .loading { ProgressView().controlSize(.small) }
            }
            Picker("", selection: Binding(get: { store.type }, set: { store.setType($0) })) {
                Text("All types").tag(String?.none)
                ForEach(EKXStore.knownTypes, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: 190)
            if searching && !store.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(store.suggestions, id: \.self) { s in
                        row(s, icon: "magnifyingglass") { store.pick(s) }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .onAppear { searching = true }
    }

    private var menu: some View {
        Menu {
            Button("Copy Raw Response") { store.copyRaw() }.disabled(!store.hasRaw)
            Button("Copy Server Info (Tools and Instructions)") { store.copyServerInfo() }
            Divider()
            Button("Clear Recent Searches") { store.clearHistory() }.disabled(store.history.isEmpty)
            Divider()
            Button("Sign Out of EKX") { store.signOut() }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var healthColor: Color {
        switch store.health {
        case .unknown: return .gray
        case .ok: return .green
        case .down: return .red
        }
    }

    private var healthText: String {
        switch store.health {
        case .unknown: return "Checking EKX. Click to check again."
        case .ok: return "EKX is up. Click to check again."
        case .down: return "EKX does not answer. Click to check again."
        }
    }

    private func row(_ text: String, icon: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(text).lineLimit(1)
            Spacer(minLength: 0)
        }
        .scaledFont(size: 12)
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }

    // MARK: Results

    private var content: some View {
        VStack(spacing: 0) {
            if case .failed(let msg) = store.phase {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(msg).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("Try Again") { store.search() }
                }
                .scaledFont(size: 12)
                .padding(12)
            }
            // Wide window: list and details side by side. Narrow: the details take the list's place.
            GeometryReader { geo in
                let wide = geo.size.width > 720
                HStack(spacing: 0) {
                    if wide || store.selected == nil {
                        list.frame(width: wide && store.selected != nil ? geo.size.width * 0.55 : geo.size.width)
                    }
                    if let item = store.selected {
                        EKXDetail(item: item, showBack: !wide, store: store, openURL: openURL)
                            .frame(width: wide ? geo.size.width * 0.45 : geo.size.width)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        if let raw = store.unreadable {
            ScrollView {
                Text(raw).scaledFont(size: 12).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        } else if store.searched == nil {
            recent
        } else if store.items.isEmpty && store.phase != .loading {
            MessageScreen(icon: "magnifyingglass", title: "Nothing found",
                          detail: "No entry matches “\(store.searched ?? "")”. Try another word, or All types.") { EmptyView() }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(store.items) { item in
                        EKXRow(item: item, selected: store.selected == item)
                            .onTapGesture { store.selected = item }
                            .contextMenu { actions(item) }
                        Divider()
                    }
                    if store.canLoadMore {
                        Button("Load More") { store.loadMore() }
                            .disabled(store.phase == .loading)
                            .frame(maxWidth: .infinity)
                            .padding(12)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func actions(_ item: EKXItem) -> some View {
        Button("Copy URI") { store.copy(item.uri) }
        if let url = item.webURL { Button("Open") { openURL(url) } }
    }

    @ViewBuilder
    private var recent: some View {
        if store.history.isEmpty {
            MessageScreen(icon: "books.vertical", title: "Search EKX",
                          detail: "Find business terms, components and documents. In a chat you can also type /ekx or /wiki and what you look for.") { EmptyView() }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Recent searches").scaledFont(size: 11, weight: .semibold).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.bottom, 4)
                    ForEach(store.history, id: \.self) { q in
                        row(q, icon: "clock") { store.pick(q) }
                            .contextMenu { Button("Remove") { store.forget(q) } }
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: Sign-in

    @ViewBuilder
    private var signInScreen: some View {
        switch store.phase {
        case .signingIn:
            MessageScreen(icon: "person.badge.key", title: "Waiting for the browser…",
                          detail: "Sign in to EKX in the browser window that opened. This page updates when you are done.") {
                Button("Cancel") { store.cancelSignIn() }
            }
        case .failed(let msg):
            MessageScreen(icon: "exclamationmark.triangle", title: "Could not sign in", detail: msg) {
                Button("Sign In Again") { store.signIn() }.buttonStyle(.borderedProminent)
            }
        default:
            MessageScreen(icon: "books.vertical", title: "Company wiki (EKX)",
                          detail: "Sign in to search the SAP EKX knowledge graph. Your browser opens the company sign-in. ClaudeTeam only reads from EKX.") {
                Button("Sign In to EKX") { store.signIn() }.buttonStyle(.borderedProminent)
                Text(store.serverHost).scaledFont(size: 10).foregroundStyle(.tertiary)
            }
        }
    }
}

/// One result. Many entries share a label, so the kind, the source and the path are always shown.
private struct EKXRow: View {
    let item: EKXItem
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.label).scaledFont(size: 13, weight: .semibold).lineLimit(2)
            Text([item.stereotype, item.source, item.type].compactMap { $0 }.joined(separator: " · "))
                .scaledFont(size: 11).foregroundStyle(.secondary).lineLimit(2)
            Text(item.path).scaledFont(size: 10).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(selected ? Color.accentColor.opacity(0.15) : Color.clear)
        .contentShape(Rectangle())
        .help(item.uri)
    }
}

private struct EKXDetail: View {
    let item: EKXItem
    let showBack: Bool
    @ObservedObject var store: EKXStore
    let openURL: (URL) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Button { store.selected = nil } label: {
                    Label(showBack ? "Back to results" : "Close", systemImage: showBack ? "chevron.left" : "xmark")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Text(item.label).scaledFont(size: 17, weight: .semibold).textSelection(.enabled)
                field("Type", item.type)
                field("Stereotype", item.stereotype)
                field("Source", item.source)
                field("URI", item.uri)
                ForEach(item.extra.keys.sorted(), id: \.self) { k in field(k, item.extra[k]) }
                HStack(spacing: 8) {
                    if let url = item.webURL { Button("Open") { openURL(url) } }
                    Button("Copy URI") { store.copy(item.uri) }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .leading) { if !showBack { Divider() } }
    }

    @ViewBuilder
    private func field(_ name: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).scaledFont(size: 10).foregroundStyle(.secondary)
                Text(value).scaledFont(size: 12).textSelection(.enabled)
            }
        }
    }
}

/// Settings ▸ EKX: server and sign-out.
struct EKXSettings: View {
    @ObservedObject var store: EKXStore
    @AppStorage(EKXClient.serverKey) private var server = ""

    var body: some View {
        Form {
            Section("Server") {
                TextField("EKX MCP server", text: $server, prompt: Text(EKXClient.defaultServer.absoluteString))
                Text("Leave empty for the company server. A new server takes effect after you reopen ClaudeTeam.")
                    .scaledFont(size: 10).foregroundStyle(.secondary)
                LabeledContent("Signed in") { Text(store.signedIn ? "Yes" : "No").foregroundStyle(.secondary) }
                if store.signedIn { Button("Sign Out of EKX") { store.signOut() } }
            }
        }
        .formStyle(.grouped)
        .onAppear { store.start() }
    }
}
