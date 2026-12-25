import AppKit
import SwiftUI
import ClaudeTeamCore

/// The wiki window: ask Claude about the company knowledge graph (Ask) or search it (Search). The connection is the
/// wiki's MCP server of the user's own Claude Code. Read-only.
struct WikiPanel: View {
    @ObservedObject var store: WikiStore
    @ObservedObject var chats: WikiChatStore
    let openURL: (URL) -> Void
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            if store.signingIn {
                signInScreen
            } else if store.status == .connected {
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
        .onAppear { if store.status == nil { store.start() } }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Picker("", selection: $store.mode) {
                Text("Ask").tag(WikiStore.Mode.ask)
                Text("Search").tag(WikiStore.Mode.search)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 0)
            if store.checking { ProgressView().controlSize(.small).help("Checking the wiki connection") }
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
                     emptyText: "Ask anything about the company wiki. Claude looks it up and answers here.",
                     onDecide: { _, _ in },
                     accessory: sources.isEmpty ? nil : AnyView(WikiSourceList(items: sources, openURL: openURL)))
                .id(chats.currentId)
                // Links of an answer open inside the app.
                .environment(\.openURL, OpenURLAction { url in
                    openURL(url)
                    return .handled
                })
        } else {
            MessageScreen(icon: "books.vertical", title: "Ask the Wiki",
                          detail: "Claude Code is not ready. Check the claude path in Settings, then try again.") {
                Button("Try Again") { chats.openIfNeeded() }
            }
            .onAppear { chats.openIfNeeded() }
        }
    }

    private var sources: [WikiItem] { chats.currentId.flatMap { chats.sources[$0]?.items } ?? [] }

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
        HStack(spacing: 8) {
            TextField("Search the company wiki", text: $store.query)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
                .onSubmit { store.search() }
            if store.phase == .loading {
                ProgressView().controlSize(.small)
                Button("Stop") { store.cancelSearch() }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .onAppear { searching = true }
    }

    private var menu: some View {
        Menu {
            Button("Copy Raw Response") { store.copyRaw() }.disabled(!store.hasRaw)
            Button("Clear Recent Searches") { store.clearHistory() }.disabled(store.history.isEmpty)
            Divider()
            Button("Check Connection") { store.start() }
            Button("Sign In Again") { store.signIn(again: true) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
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
                        WikiDetail(item: item, showBack: !wide, store: store, openURL: openURL)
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
                          detail: "No entry matches “\(store.searched ?? "")”. Try another word.") { EmptyView() }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(store.items) { item in
                        WikiRow(item: item, selected: store.selected == item)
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
    private func actions(_ item: WikiItem) -> some View {
        Button("Copy URI") { store.copy(item.uri) }
        if let url = item.webURL { Button("Open") { openURL(url) } }
    }

    @ViewBuilder
    private var recent: some View {
        if store.history.isEmpty {
            MessageScreen(icon: "books.vertical", title: "Search the Wiki",
                          detail: "Find business terms, components and documents. In a chat you can also type /wiki and what you look for.") { EmptyView() }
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
        if store.signingIn {
            MessageScreen(icon: "person.badge.key", title: "Waiting for the browser…",
                          detail: "Choose Allow Access in the browser window that opened, then sign in with your company account. This page updates when you are done.") {
                if let page = store.signInPage { Button("Open the Sign-In Page Again") { NSWorkspace.shared.open(page) } }
                Button("Cancel") { store.cancelSignIn() }
            }
        } else if let msg = store.signInError {
            MessageScreen(icon: "exclamationmark.triangle", title: "Could not sign in", detail: msg) {
                Button("Sign In Again") { store.signIn(again: true) }.buttonStyle(.borderedProminent)
            }
        } else {
            switch store.status {
            case nil, .connected:
                ProgressView("Checking the wiki connection…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let msg):
                MessageScreen(icon: "exclamationmark.triangle", title: "The wiki is not connected", detail: msg) {
                    Button("Try Again") { store.start() }.buttonStyle(.borderedProminent).disabled(store.checking)
                    Button("Sign In Again") { store.signIn(again: true) }
                }
            case .needsSignIn:
                MessageScreen(icon: "books.vertical", title: "Company wiki",
                              detail: "Sign in to ask and search the company wiki. Your browser opens the company sign-in. Claude Code keeps the sign-in; ClaudeTeam only reads from it.") {
                    Button("Sign In") { store.signIn() }.buttonStyle(.borderedProminent)
                }
            case .notSetUp:
                MessageScreen(icon: "books.vertical", title: "Company wiki",
                              detail: "Claude Code on this Mac does not know the server “\(store.server.name)” yet. This adds \(store.server.url.isEmpty ? "it" : store.server.url) to your Claude Code, then opens the company sign-in in your browser.") {
                    if store.server.url.isEmpty {
                        Text("Enter the server address in Settings ▸ Wiki first.").scaledFont(size: 11).foregroundStyle(.secondary)
                        SettingsLink { Text("Open Settings…") }
                    } else {
                        Button("Set Up and Sign In") { store.signIn() }.buttonStyle(.borderedProminent)
                    }
                }
            case .noServer:
                MessageScreen(icon: "books.vertical", title: "Company wiki",
                              detail: "No wiki is set yet. Enter your company's wiki server in Settings ▸ Wiki.") {
                    SettingsLink { Text("Open Settings…") }
                    Button("Try Again") { store.start() }
                }
            }
        }
    }
}

/// The entries the latest answer rests on, above the input. Closed until the user opens it.
private struct WikiSourceList: View {
    let items: [WikiItem]
    let openURL: (URL) -> Void
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: open ? "chevron.down" : "chevron.right").scaledFont(size: 9)
                Text("Sources (\(items.count))").scaledFont(size: 11, weight: .semibold)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .onTapGesture { open.toggle() }
            if open {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in
                            WikiRow(item: item, selected: false)
                                .onTapGesture { if let url = item.webURL { openURL(url) } }
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One result. Many entries share a label, so the kind, the source and the path are always shown.
private struct WikiRow: View {
    let item: WikiItem
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.label).scaledFont(size: 13, weight: .semibold).lineLimit(2)
            Text([item.identifier, item.type, item.stereotype, item.source].compactMap { $0 }.joined(separator: " · "))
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

private struct WikiDetail: View {
    let item: WikiItem
    let showBack: Bool
    @ObservedObject var store: WikiStore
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
                field("Identifier", item.identifier)
                field("Type", item.type)
                field("Stereotype", item.stereotype)
                field("Source", item.source)
                field("Domain", item.domain)
                field("URI", item.uri)
                ForEach(item.extra.keys.sorted(), id: \.self) { k in field(k, item.extra[k]) }
                HStack(spacing: 8) {
                    if let url = item.webURL { Button("Open in Browser") { openURL(url) } }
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

/// Settings ▸ Wiki: which wiki, and the connection of Claude Code to it.
struct WikiSettings: View {
    @ObservedObject var store: WikiStore
    @State private var name = ""
    @State private var url = ""

    var body: some View {
        Form {
            Section("Server") {
                TextField("Name in Claude Code", text: $name, prompt: Text("the name claude mcp list shows"))
                TextField("Address", text: $url, prompt: Text("https://mcp.wiki.example.com/"))
                HStack {
                    Text("Ask your team for these. The address can stay empty when Claude Code already has the server.")
                        .scaledFont(size: 10).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save") { store.setServer(name: name, url: url) }
                        .disabled(WikiConfig(name: name, url: url) == store.server)
                }
            }
            Section("Connection") {
                LabeledContent("Status") { Text(status).foregroundStyle(.secondary) }
                HStack {
                    Button("Check Again") { store.start() }.disabled(store.checking || store.signingIn || !store.server.isSet)
                    if store.signingIn {
                        Button("Cancel Sign-In") { store.cancelSignIn() }
                    } else {
                        Button(store.status == .connected ? "Sign In Again" : "Sign In") { store.signIn(again: store.status == .connected) }
                            .disabled(!store.server.isSet)
                        if store.status == .connected { Button("Sign Out") { store.signOut() } }
                    }
                }
                Text("The wiki uses this server of your Claude Code. Signing out here also signs out Claude Code in the terminal.")
                    .scaledFont(size: 10).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            show(store.server)
            store.start()
        }
        .onChange(of: store.server) { _, s in show(s) }
    }

    private func show(_ s: WikiConfig) {
        name = s.name
        url = s.url
    }

    private var status: String {
        if store.signingIn { return "Waiting for the browser…" }
        switch store.status {
        case nil: return "Checking…"
        case .connected: return "Connected"
        case .needsSignIn: return "Not signed in"
        case .notSetUp: return "Not set up in Claude Code"
        case .noServer: return "No server set"
        case .failed(let why): return why
        }
    }
}
