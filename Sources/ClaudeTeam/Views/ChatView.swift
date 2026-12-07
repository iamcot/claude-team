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
                            Text("Bắt đầu bằng một câu hỏi hoặc một việc cần làm trong project.")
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
            Button("Tên model khác…") {
                custom = current ?? ""
                showCustom = true
            }
            Button("Mặc định của claude") { onSelect(nil) }
            Divider()
            Text("Đổi model thì lượt kế tiếp không dùng cache")
        } label: {
            Text(current ?? "mặc định")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
        .help(running.map { "Đang chạy: \($0). Bấm để đổi model." } ?? "Bấm để đổi model")
        .popover(isPresented: $showCustom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tên model (alias hoặc tên đầy đủ)").font(.caption)
                TextField("vd: claude-sonnet-5-5", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
                HStack {
                    Spacer()
                    Button("Huỷ") { showCustom = false }
                    Button("Dùng") {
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
                Text(String(format: "Lượt cuối $%.4f", c))
            }
            if session.totalCostUSD > 0 {
                Text(String(format: "Tổng $%.3f", session.totalCostUSD))
            }
            if let r = session.lastUsage?.cacheHitRatio {
                Text("Cache \(Int((r * 100).rounded()))%")
                    .help("Tỉ lệ đọc từ cache của lượt cuối (đọc cache / tổng đầu vào)")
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
        case .notStarted: return "Chưa chạy"
        case .starting: return "Đang khởi động"
        case .idle: return "Sẵn sàng"
        case .busy: return "Đang trả lời…"
        case .stopped: return "Đã dừng"
        case .failed: return "Lỗi"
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
