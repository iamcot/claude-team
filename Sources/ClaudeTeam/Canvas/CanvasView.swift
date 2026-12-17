import SwiftUI
import ClaudeTeamCore

/// What a floating window shows.
enum CanvasKind: Hashable {
    case thread(String)
    case jira
    case incident(String)

    var key: String {
        switch self {
        case .thread(let id): return "thread:\(id)"
        case .jira: return "jira"
        case .incident(let id): return "incident:\(id)"
        }
    }
}

struct CanvasWindow: Identifiable, Equatable {
    var kind: CanvasKind
    var id: String { kind.key }
}

/// Open windows, in the order they sit side by side, and which one fills the screen.
@MainActor
final class CanvasModel: ObservableObject {
    @Published var windows: [CanvasWindow] = []
    @Published var maximized: String?
    /// Last window opened: the row scrolls to it.
    @Published var reveal: String?

    func has(_ kind: CanvasKind) -> Bool { windows.contains { $0.id == kind.key } }

    /// Opens a window at the right end (or scrolls to it when it is already open).
    func open(_ kind: CanvasKind) {
        if !has(kind) { windows.append(CanvasWindow(kind: kind)) }
        reveal = kind.key
    }

    func close(_ id: String) {
        windows.removeAll { $0.id == id }
        if maximized == id { maximized = nil }
    }

    func closeAll() { windows = []; maximized = nil; reveal = nil }

    /// Moves a window one place left (-1) or right (+1).
    func shift(_ id: String, _ by: Int) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        let j = i + by
        guard windows.indices.contains(j) else { return }
        windows.swapAt(i, j)
        reveal = id
    }

    func toggleMaximize(_ id: String) { maximized = maximized == id ? nil : id }
}

/// Spatial view: the orchestrator is always docked on the left, thread / Jira / incident windows sit side by side in
/// the middle (two share the screen, more scroll sideways), and thread cards wait in a tray on the right. Turned on in Settings → Theme.
struct CanvasView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var manager: ThreadManager
    let session: ChatSession
    let project: Project
    @StateObject private var model = CanvasModel()

    private let railWidth: CGFloat = 56
    private let trayWidth: CGFloat = 340
    private let gap: CGFloat = 14
    private let top: CGFloat = 66
    private let margin: CGFloat = 16

    private var trayThreads: [ChatThread] {
        manager.threads.filter { $0.status != .done && !model.has(.thread($0.id)) }
    }

    var body: some View {
        GeometryReader { geo in
            let full = model.maximized != nil
            let orchW = min(460, geo.size.width * 0.3)
            let leftX = margin + railWidth + gap
            let areaX = full ? leftX : leftX + orchW + gap
            let areaRight = full ? geo.size.width - margin : geo.size.width - margin - trayWidth - gap
            let area = CGSize(width: max(300, areaRight - areaX), height: max(300, geo.size.height - top - margin))

            ZStack(alignment: .topLeading) {
                CanvasBackdrop(offset: .zero, scale: 1)

                // Orchestrator: always shown unless a window is maximized.
                if !full {
                    VStack(spacing: 0) {
                        Text("Orchestrator").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).frame(height: 30)
                        ChatView(session: session, placeholder: "Ask a question or start a task…",
                                 onDecide: { id, choice in app.decide(id, choice) },
                                 onOpenThread: { app.openThread($0) })
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .glassPanel()
                    .frame(width: orchW, height: area.height)
                    .offset(x: leftX, y: top)
                }

                // Thread tray (cards that are not open as windows).
                if !full {
                    tray
                        .frame(width: trayWidth, height: area.height)
                        .offset(x: geo.size.width - margin - trayWidth, y: top)
                }

                // Windows: side by side. One fills the area, two share it, more scroll sideways.
                windowRow(area: area)
                    .frame(width: area.width, height: area.height)
                    .offset(x: areaX, y: top)

                if model.windows.isEmpty && !full && trayThreads.isEmpty {
                    Text("No threads yet. Ask the orchestrator for a task and a card appears here.")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(20).glassPanel()
                        .frame(width: area.width).offset(x: areaX, y: top + area.height / 2 - 30)
                }

                toolRail
                    .offset(x: margin, y: top)
                topBar
                    .offset(x: margin, y: 14)
            }
            .onChange(of: app.selectedThreadId) { _, id in
                if let id { model.open(.thread(id)); app.selectedThreadId = nil }
            }
            .onChange(of: project.id) { _, _ in model.closeAll(); app.selectedThreadId = nil }
            .onChange(of: app.jiraOpen, initial: true) { _, open in
                if open { model.open(.jira) } else { model.close(CanvasKind.jira.key) }
            }
            .onChange(of: app.openIncidents, initial: true) { _, ids in
                for id in ids { model.open(.incident(id)) }
                for w in model.windows { if case .incident(let id) = w.kind, !ids.contains(id) { model.close(w.id) } }
            }
        }
        .tint(Glass.gold)
        .clipped()
    }

    // MARK: Windows

    private func title(_ kind: CanvasKind) -> (String, String) {
        switch kind {
        case .thread(let id): return (manager.thread(id)?.title ?? "Thread", "bubble.left.and.bubble.right")
        case .jira: return ("Jira", "checklist")
        case .incident(let id): return (app.incidentManager?.incident(id)?.shortName ?? "Incident", "stethoscope")
        }
    }

    private func closeWindow(_ w: CanvasWindow) {
        switch w.kind {
        case .thread: model.close(w.id)
        case .jira: app.closeJira()
        case .incident(let id): app.closeIncident(id)
        }
        model.close(w.id)
    }

    private func windowRow(area: CGSize) -> some View {
        let gap = self.gap
        let n = model.windows.count
        let shown = model.maximized.map { id in model.windows.filter { $0.id == id } } ?? model.windows
        let width: CGFloat = (model.maximized != nil || n <= 1) ? area.width : (area.width - gap) / 2
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: gap) {
                    ForEach(shown) { w in
                        windowView(w, isMax: model.maximized == w.id)
                            .frame(width: width, height: area.height)
                            .id(w.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.automatic)
            .onChange(of: model.reveal) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .trailing) }
            }
        }
    }

    private func windowView(_ w: CanvasWindow, isMax: Bool) -> some View {
        let (name, icon) = title(w.kind)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 11)).foregroundStyle(.secondary)
                Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if !isMax && model.windows.count > 1 {
                    Button { model.shift(w.id, -1) } label: { Image(systemName: "chevron.left") }
                        .disabled(model.windows.first?.id == w.id)
                        .help("Move left")
                    Button { model.shift(w.id, 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(model.windows.last?.id == w.id)
                        .help("Move right")
                }
                Button { model.toggleMaximize(w.id) } label: {
                    Image(systemName: isMax ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .help(isMax ? "Back to the normal layout" : "Fill the screen")
                Button { closeWindow(w) } label: { Image(systemName: "xmark") }
                    .help("Close")
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .padding(.horizontal, 14)
            .frame(height: 32)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.toggleMaximize(w.id) }

            Group {
                switch w.kind {
                case .thread(let id): ThreadWindowBody(app: app, manager: manager, id: id).id(id)
                case .jira: JiraPanel(store: app.jira)
                case .incident(let id):
                    if let m = app.incidentManager { IncidentView(app: app, manager: m, incidentId: id).id(id) }
                    else { Color.clear }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .glassPanel()
    }

    // MARK: Chrome

    private var tray: some View {
        VStack(spacing: 8) {
            Text("Threads  \(trayThreads.count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 6).glassPill()
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(trayThreads) { t in
                        ThreadCard(thread: t, selected: false)
                            .frame(height: CanvasModel.cardHeight)
                            .onTapGesture { app.selectedThreadId = t.id }
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Text(project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 16).padding(.vertical, 8).glassPill()
            HStack(spacing: 6) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text("\(manager.threads.filter { $0.status != .done }.count) threads · \(model.windows.count) open")
                    .font(.system(size: 12))
            }
            .padding(.horizontal, 16).padding(.vertical, 8).glassPill()
        }
    }

    private var toolRail: some View {
        VStack(spacing: 18) {
            railButton("sidebar.left", "Show or hide the project list") {
                app.columnVisibility = app.columnVisibility == .detailOnly ? .all : .detailOnly
            }
            railButton("checklist", "Open Jira") { app.openJira(.mine) }
            railButton("rectangle.split.3x1", "Back to the classic view") {
                UserDefaults.standard.set(false, forKey: AppModel.glassCanvasKey)
            }
        }
        .padding(.vertical, 16).padding(.horizontal, 10)
        .glassPanel(cornerRadius: 28)
    }

    private func railButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16)).frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

extension CanvasModel { static let cardHeight: CGFloat = 150 }

/// A thread window's content. The session is created after the first draw: making one runs git, which must not
/// happen while SwiftUI is updating a view.
struct ThreadWindowBody: View {
    @ObservedObject var app: AppModel
    @ObservedObject var manager: ThreadManager
    let id: String
    @State private var session: ChatSession?

    var body: some View {
        Group {
            if let t = manager.thread(id), let s = session {
                ThreadChat(thread: t, session: s, manager: manager, app: app, showBack: false)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            await Task.yield()
            session = manager.session(for: id)
        }
    }
}

/// One thread card in the tray.
struct ThreadCard: View {
    let thread: ChatThread
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusDot(status: thread.status)
                Text(thread.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 0)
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
