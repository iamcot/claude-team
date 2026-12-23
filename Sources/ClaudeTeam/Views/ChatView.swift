import SwiftUI
import ClaudeTeamCore

struct ChatView: View {
    @ObservedObject var session: ChatSession
    let placeholder: String
    var emptyText = "Start with a question or a task for this project."
    let onDecide: (String, PermissionChoice) -> Void
    /// Shown above the input.
    var accessory: AnyView? = nil
    var onOpenThread: ((String) -> Void)? = nil
    @State private var draft = ""
    @State private var attachments: [URL] = []
    @State private var shown = ChatView.page
    private static let page = 150

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    // Plain VStack, not LazyVStack: lazy rows with wrapped text get estimated heights, and when the
                    // pane width changes (thread pane opens/closes) or the chat switches, the estimate leaves a
                    // blank area until the user scrolls. Long chats only render the last `shown` items.
                    // FitWidth: one row that is too wide must not widen (and cut off) all the others.
                    FitWidth {
                        VStack(alignment: .leading, spacing: 16) {
                            if session.items.count > shown {
                                Button("Show earlier messages (\(session.items.count - shown) more)") { shown += Self.page }
                                    .buttonStyle(.link)
                                    .frame(maxWidth: .infinity)
                            }
                            if session.items.isEmpty {
                                Text(emptyText)
                                    .multilineTextAlignment(.center)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, 40)
                            }
                            ForEach(session.items.suffix(shown)) { item in
                                MessageRow(item: item, isLast: item.id == session.items.last?.id,
                                           onDecide: onDecide, onOpenThread: onOpenThread)
                                    .id(item.id)
                            }
                            Color.clear.frame(height: 1).id(Self.bottomId)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 860)
                    .frame(maxWidth: .infinity)
                }
                // Start at the bottom without waiting for a scrollTo after layout.
                .defaultScrollAnchor(.bottom)
                // A new ScrollView per thread: the old offset never carries over to a shorter chat.
                .id(ObjectIdentifier(session))
                .onChange(of: session.items) { _, _ in
                    DispatchQueue.main.async { proxy.scrollTo(Self.bottomId, anchor: .bottom) }
                }
                .onAppear {
                    DispatchQueue.main.async { proxy.scrollTo(Self.bottomId, anchor: .bottom) }
                }
                .onChange(of: ObjectIdentifier(session)) { _, _ in
                    shown = Self.page
                    DispatchQueue.main.async { proxy.scrollTo(Self.bottomId, anchor: .bottom) }
                }
            }
            VStack(spacing: 6) {
                accessory
                CommandHints(draft: $draft)
                Composer(text: $draft, attachments: $attachments, placeholder: placeholder, busy: session.isBusy,
                         onSend: send, onStop: { session.interrupt() })
                // An EKX conversation cannot read files.
                ComposerFooter(session: session, onAttach: ThreadIdentity.isWiki(session.threadId) ? nil : attach)
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 10)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
    }

    private static let bottomId = "chat-bottom"

    private func attach() {
        for url in chooseAttachments() where !attachments.contains(url) { attachments.append(url) }
    }

    private func send() {
        let t = draft
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else { return }
        if let query = EKXSkill.query(in: t), attachments.isEmpty {
            draft = ""
            if query.isEmpty { AppModel.current?.openEKX() }
            // In an EKX conversation the question is all that is needed.
            else if ThreadIdentity.isWiki(session.threadId) { session.send(query) }
            else { session.send(EKXSkill.prompt(query), display: t.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return
        }
        let paths = Attachments.stash(attachments, store: attachmentStore)
        draft = ""
        attachments = []
        session.send(Attachments.compose(t, paths: paths))
    }
}

/// Commands of the app that fit what is being typed (`/ekx`, `/wiki`), above the input. A click fills it in.
struct CommandHints: View {
    @Binding var draft: String

    var body: some View {
        let found = EKXSkill.matches(draft)
        if !found.isEmpty {
            HStack(spacing: 8) {
                ForEach(found, id: \.self) { c in
                    Button { draft = c + " " } label: { Text(c).scaledFont(size: 12, weight: .semibold) }
                        .buttonStyle(.bordered)
                }
                Text(EKXSkill.summary).scaledFont(size: 11).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
    }
}

/// Under the input: retry note, cost, cache, model picker, activity spinner.
struct ComposerFooter: View {
    @ObservedObject var session: ChatSession
    var onAttach: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            if let onAttach {
                Button(action: onAttach) {
                    Image(systemName: "plus").scaledFont(size: 14, weight: .medium)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .help("Attach files (or drop them on the input box)")
            }
            if let note = session.statusNote {
                Text(note).foregroundStyle(.orange).lineLimit(1)
            } else if case .failed = session.state {
                Text("Error").foregroundStyle(.red)
            }
            Spacer()
            if session.engine == .codex, let u = session.lastUsage {
                // Codex reports tokens, not dollars.
                Text("Last turn " + TokenUsage.format(u.totalInput + u.outputTokens) + " tokens")
                    .help("Tokens of this chat's last turn: \(u.totalInput.formatted()) input (\(u.cacheReadInputTokens.formatted()) from cache), \(u.outputTokens.formatted()) output. "
                          + "Since the app opened: \(TokenUsage.format(session.usage.totalInput + session.usage.outputTokens)) tokens. Codex does not report a cost.")
            } else if let c = session.lastCostUSD {
                Text("Last turn " + String(format: "$%.4f", c))
                    .help(String(format: "Estimated cost of this chat's last turn. This chat since the app opened: $%.3f", session.totalCostUSD))
            }
            if let r = session.lastUsage?.cacheHitRatio {
                Text("cache \(Int((r * 100).rounded()))%")
                    .help("Cache hit rate of the last turn (cache reads / total input)")
            }
            ModelBadge(current: session.model, running: session.runningModel, engine: session.engine) { m in
                session.changeModel(m)
            }
            if session.isBusy {
                ProgressView().controlSize(.small)
            } else {
                Circle().fill(session.state == .idle ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                    .help(session.state == .idle ? "Ready" : "Not running")
            }
        }
        .scaledFont(size: 11)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }
}

/// Badge model: bấm mở menu đổi model (giống deskbuddy).
struct ModelBadge: View {
    let current: String?
    let running: String?
    var engine: ThreadEngine = .claude
    let onSelect: (String?) -> Void
    @State private var showCustom = false
    @State private var custom = ""

    var body: some View {
        Menu {
            ForEach(engine == .codex ? ModelChoice.codex : ModelChoice.builtIn) { c in
                Button {
                    onSelect(c.alias)
                } label: {
                    if current == c.alias { Label(c.label, systemImage: "checkmark") } else { Text(c.label) }
                }
            }
            Divider()
            Button("Other model…") {
                custom = current ?? ""
                showCustom = true
            }
            Button("\(engine.binaryName) default") { onSelect(nil) }
            Divider()
            Text("Switching models skips the cache for the next turn")
        } label: {
            Text((engine == .codex ? "Codex · " : "") + (current ?? "default"))
                .scaledFont(size: 11, weight: .medium, design: .monospaced)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(running.map { "Running: \($0). Click to switch models." } ?? "Click to switch models")
        .popover(isPresented: $showCustom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Model name (alias or full name)").scaledFont(size: 10)
                TextField(engine == .codex ? "e.g. gpt-6.2-sol" : "e.g. claude-sonnet-5-5", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
                HStack {
                    Spacer()
                    Button("Cancel") { showCustom = false }
                    Button("Use") {
                        onSelect(custom)
                        showCustom = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(12)
        }
    }
}

