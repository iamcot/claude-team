import SwiftUI
import ClaudeTeamCore

/// Where each thread card sits and how the canvas is panned / zoomed. Card positions are saved per project.
@MainActor
final class CanvasModel: ObservableObject {
    @Published var positions: [String: CGPoint] = [:]
    @Published var offset: CGSize = .zero
    @Published var scale: CGFloat = 1
    private var dragStart: [String: CGPoint] = [:]
    private var panStart: CGSize?
    private var zoomStart: CGFloat?
    private var projectId = ""

    static let cardSize = CGSize(width: 270, height: 150)

    func load(projectId: String) {
        self.projectId = projectId
        let key = "claudeteam.canvas.\(projectId)"
        if let s = UserDefaults.standard.string(forKey: key), let d = s.data(using: .utf8),
           let raw = try? JSONDecoder().decode([String: [Double]].self, from: d) {
            positions = raw.compactMapValues { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
        } else {
            positions = [:]
        }
    }

    private func save() {
        let raw = positions.mapValues { [Double($0.x), Double($0.y)] }
        if let d = try? JSONEncoder().encode(raw), let s = String(data: d, encoding: .utf8) {
            UserDefaults.standard.set(s, forKey: "claudeteam.canvas.\(projectId)")
        }
    }

    /// Position of a card relative to the canvas centre; new cards get the next free grid slot.
    func position(_ id: String, index: Int) -> CGPoint {
        positions[id] ?? CGPoint(x: CGFloat(index % 4) * 300 - 450, y: CGFloat(index / 4) * 190 - 120)
    }

    func dragCard(_ id: String, index: Int, translation: CGSize) {
        let start = dragStart[id] ?? position(id, index: index)
        dragStart[id] = start
        positions[id] = CGPoint(x: start.x + translation.width / scale, y: start.y + translation.height / scale)
    }

    func endDragCard(_ id: String) { dragStart[id] = nil; save() }

    func pan(_ t: CGSize) {
        let s = panStart ?? offset
        panStart = s
        offset = CGSize(width: s.width + t.width, height: s.height + t.height)
    }
    func endPan() { panStart = nil }

    func zoom(by f: CGFloat) { scale = min(2.5, max(0.3, scale * f)) }
    func pinch(_ m: CGFloat) {
        let s = zoomStart ?? scale
        zoomStart = s
        scale = min(2.5, max(0.3, s * m))
    }
    func endPinch() { zoomStart = nil }
    func reset() { offset = .zero; scale = 1 }
}

/// Spatial view: threads are glass cards on an infinite dark canvas, with a floating toolbar
/// and a "Talk to Claude" bar to speak to the orchestrator. Turned on in Settings.
struct CanvasView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var manager: ThreadManager
    let session: ChatSession
    let project: Project
    @StateObject private var model = CanvasModel()
    @State private var showOrchestrator = false
    @State private var command = ""
    @State private var handTool = false
    /// Session of the open thread, made outside `body` (creating one runs git and must not happen during a view update).
    @State private var panelSession: (id: String, session: ChatSession)?

    private var threads: [ChatThread] { manager.threads.filter { $0.status != .done } }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                CanvasBackdrop(offset: model.offset, scale: model.scale)
                    .gesture(DragGesture().onChanged { model.pan($0.translation) }.onEnded { _ in model.endPan() })
                    .simultaneousGesture(MagnifyGesture().onChanged { model.pinch($0.magnification) }.onEnded { _ in model.endPinch() })
                    .background(ScrollCatcher { d, zoom in
                        if zoom { model.zoom(by: 1 + d.height * 0.01) }
                        else { model.offset = CGSize(width: model.offset.width + d.width, height: model.offset.height + d.height) }
                    })

                ZStack {
                    ForEach(Array(threads.enumerated()), id: \.element.id) { i, t in
                        let p = model.position(t.id, index: i)
                        ThreadCard(thread: t, selected: app.selectedThreadId == t.id)
                            .frame(width: CanvasModel.cardSize.width, height: CanvasModel.cardSize.height)
                            .position(x: geo.size.width / 2 + p.x, y: geo.size.height / 2 + p.y)
                            .onTapGesture { app.selectedThreadId = t.id }
                            .gesture(DragGesture(minimumDistance: 3)
                                .onChanged { handTool ? model.pan($0.translation) : model.dragCard(t.id, index: i, translation: $0.translation) }
                                .onEnded { _ in handTool ? model.endPan() : model.endDragCard(t.id) })
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(model.scale)
                .offset(model.offset)

                if threads.isEmpty {
                    VStack(spacing: 6) {
                        Text("No threads yet").font(.headline)
                        Text("Tell Claude below what you need. Each task becomes a card here.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(22)
                    .glassPanel()
                }

                VStack {
                    toolbar
                    Spacer()
                    commandBar
                }
                .padding(16)

                toolRail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.leading, 16)

                HStack(alignment: .top) {
                    if showOrchestrator {
                        VStack(spacing: 0) {
                            ChatView(session: session, placeholder: "Ask a question or start a task…",
                                     onDecide: { id, choice in app.decide(id, choice) },
                                     onOpenThread: { app.openThread($0) })
                        }
                        .frame(width: min(460, geo.size.width * 0.45))
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .glassPanel()
                    }
                    Spacer(minLength: 0)
                    if let id = app.selectedThreadId, let t = manager.thread(id), let ps = panelSession, ps.id == id {
                        let s = ps.session
                        VStack(spacing: 0) {
                            HStack {
                                Spacer()
                                Button { app.selectedThreadId = nil } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.plain).padding(10)
                                    .help("Close")
                            }
                            ThreadChat(thread: t, session: s, manager: manager, app: app).id(id)
                        }
                        .frame(width: min(520, geo.size.width * 0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .glassPanel()
                    }
                }
                .padding(.top, 76).padding(.bottom, 84).padding(.leading, 84).padding(.trailing, 16)
            }
        }
        .clipped()
        .task(id: app.selectedThreadId) {
            await Task.yield()
            if let id = app.selectedThreadId, let s = manager.session(for: id) { panelSession = (id, s) } else { panelSession = nil }
        }
        .onAppear { model.load(projectId: project.id) }
        .onChange(of: project.id) { _, id in model.load(projectId: id) }
    }

    /// Top row: project pill on the left, zoom slider on the right.
    private var toolbar: some View {
        HStack(spacing: 10) {
            Text(project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .glassPill()
            HStack(spacing: 6) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text("Canvas  \(threads.count) card\(threads.count == 1 ? "" : "s")").font(.system(size: 12))
            }
            .padding(.horizontal, 16).padding(.vertical, 9)
            .glassPill()
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: "minus").foregroundStyle(.secondary)
                Slider(value: Binding(get: { Double(model.scale) }, set: { model.scale = CGFloat($0) }), in: 0.3...2.5)
                    .frame(width: 150)
                Image(systemName: "plus").foregroundStyle(.secondary)
                Text("\(Int(model.scale * 100))%").font(.system(size: 11, design: .monospaced)).frame(width: 40)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 16).padding(.vertical, 9)
            .glassPill()
        }
    }

    /// Floating vertical tool rail on the left.
    private var toolRail: some View {
        VStack(spacing: 18) {
            railButton("cursorarrow", "Select and move cards", active: !handTool) { handTool = false }
            railButton("hand.raised", "Move the canvas", active: handTool) { handTool = true }
            railButton("scope", "Center the canvas", active: false) { model.reset() }
            railButton("bubble.left.and.bubble.right", "Orchestrator chat", active: showOrchestrator) { showOrchestrator.toggle() }
            railButton("rectangle.split.3x1", "Back to the classic view", active: false) {
                UserDefaults.standard.set(false, forKey: AppModel.glassCanvasKey)
            }
            railButton("sidebar.left", "Show or hide the project list", active: false) {
                app.columnVisibility = app.columnVisibility == .detailOnly ? .all : .detailOnly
            }
        }
        .padding(.vertical, 18).padding(.horizontal, 10)
        .glassPanel(cornerRadius: 28)
    }

    private func railButton(_ icon: String, _ help: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16))
                .foregroundStyle(active ? Color.accentColor : .primary)
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var commandBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(.secondary)
                .frame(width: 30, height: 30).background(Circle().fill(Color.white.opacity(0.12)))
            TextField("Talk to Claude…", text: $command)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .onSubmit(send)
            Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 22)) }
                .buttonStyle(.plain)
                .foregroundStyle(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : Color.accentColor)
                .disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
        .frame(maxWidth: 640)
        .glassPill()
    }

    private func send() {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        session.send(text)
        command = ""
        showOrchestrator = true
    }
}

/// One thread on the canvas.
struct ThreadCard: View {
    let thread: ChatThread
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusDot(status: thread.status)
                Text(thread.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text(thread.mode == .code ? (thread.branch ?? "work") : "research")
                if let m = thread.model { Text("· \(m)") }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            if let s = thread.lastSummary, !s.isEmpty {
                Text(s).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(4)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassPanel(cornerRadius: 20, tint: tint)
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var tint: Color? {
        switch thread.status {
        case .needsYou: return .orange
        case .failed: return .red
        case .reviewReady: return .green
        default: return nil
        }
    }
}
