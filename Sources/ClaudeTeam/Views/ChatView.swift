import SwiftUI
import ClaudeTeamCore

struct ChatView: View {
    @ObservedObject var session: ChatSession
    let title: String
    let subtitle: String
    let onDecide: (String, PermissionChoice) -> Void
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if session.items.isEmpty {
                            Text("Start with a question or a task for this project.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 40)
                        }
                        ForEach(session.items) { item in
                            MessageRow(item: item, onDecide: onDecide)
                                .id(item.id)
                        }
                        Color.clear.frame(height: 1).id(Self.bottomId)
                    }
                    .padding(16)
                }
                .onChange(of: session.items) { _, _ in
                    proxy.scrollTo(Self.bottomId, anchor: .bottom)
                }
                .onAppear { proxy.scrollTo(Self.bottomId, anchor: .bottom) }
            }
            Divider()
            Composer(text: $draft, busy: session.isBusy, onSend: send, onStop: { session.interrupt() })
            StatusBar(session: session)
        }
    }

    private static let bottomId = "chat-bottom"

    private func send() {
        let t = draft
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = ""
        session.send(t)
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ModelBadge(current: session.model, running: session.runningModel) { m in
                session.changeModel(m)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// Badge model: bấm mở menu đổi model (giống deskbuddy).
struct ModelBadge: View {
    let current: String?
    let running: String?
    let onSelect: (String?) -> Void
    @State private var showCustom = false
    @State private var custom = ""

    var body: some View {
        Menu {
            ForEach(ModelChoice.builtIn) { c in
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
            Button("claude default") { onSelect(nil) }
            Divider()
            Text("Switching models skips the cache for the next turn")
        } label: {
            Text(current ?? "default")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
        .help(running.map { "Running: \($0). Click to switch models." } ?? "Click to switch models")
        .popover(isPresented: $showCustom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Model name (alias or full name)").font(.caption)
                TextField("e.g. claude-sonnet-5-5", text: $custom)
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

struct StatusBar: View {
    @ObservedObject var session: ChatSession

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Circle().fill(stateColor).frame(width: 7, height: 7)
                Text(stateText)
            }
            if let m = session.runningModel { Text(m) }
            if let note = session.statusNote {
                Text(note).foregroundStyle(.orange)
            }
            Spacer()
            if let c = session.lastCostUSD {
                Text(String(format: "Last turn $%.4f", c))
            }
            if session.totalCostUSD > 0 {
                Text(String(format: "Total $%.3f", session.totalCostUSD))
            }
            if let r = session.lastUsage?.cacheHitRatio {
                Text("Cache \(Int((r * 100).rounded()))%")
                    .help("Cache hit rate of the last turn (cache reads / total input)")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color.secondary.opacity(0.06))
    }

    private var stateText: String {
        switch session.state {
        case .notStarted: return "Not started"
        case .starting: return "Starting"
        case .idle: return "Ready"
        case .busy: return "Responding…"
        case .stopped: return "Stopped"
        case .failed: return "Error"
        }
    }

    private var stateColor: Color {
        switch session.state {
        case .busy, .starting: return .blue
        case .idle: return .green
        case .failed: return .red
        default: return .gray
        }
    }
}
