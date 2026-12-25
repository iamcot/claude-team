import SwiftUI
import AppKit
import ClaudeTeamCore

/// What a floating window shows.
enum CanvasKind: Hashable {
    case thread(String)
    case jira
    case wiki
    case web
    case incident(String)
    /// A code editor (a file a thread pointed to from the Incident tab, or Open in Editor).
    case code(CodeTarget)
    /// A document or image (Quick Look), or a read-only text file.
    case file(URL)

    var key: String {
        switch self {
        case .thread(let id): return "thread:\(id)"
        case .jira: return "jira"
        case .wiki: return "wiki"
        case .web: return "web"
        case .incident(let id): return "incident:\(id)"
        case .code(let t): return "code:\(t.root)"
        case .file(let url): return "file:\(url.path)"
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
    @Published var reveal: String? { didSet { revealCount += 1 } }
    /// Changes on every `reveal`, also for the same window again (the user may have scrolled away from it).
    @Published private(set) var revealCount = 0
    /// Widths the user dragged, by window id (kept between launches). No entry = automatic width.
    @Published var widths: [String: CGFloat] = (UserDefaults.standard.dictionary(forKey: "canvasWidths") as? [String: Double] ?? [:])
        .mapValues { CGFloat($0) }

    static let minWidth: CGFloat = 420
    static let maxWidth: CGFloat = 1400

    func setWidth(_ id: String, _ w: CGFloat) {
        widths[id] = min(Self.maxWidth, max(Self.minWidth, w))
    }

    func resetWidth(_ id: String) { widths[id] = nil; saveWidths() }

    func saveWidths() {
        UserDefaults.standard.set(widths.mapValues { Double($0) }, forKey: "canvasWidths")
    }

    func has(_ kind: CanvasKind) -> Bool { windows.contains { $0.id == kind.key } }

    /// Opens a window at the right end (or scrolls to it when it is already open).
    func open(_ kind: CanvasKind) {
        if !has(kind) { windows.append(CanvasWindow(kind: kind)) }
        // Another window fills the screen: leave that, or the opened one stays hidden behind it.
        if let m = maximized, m != kind.key { maximized = nil }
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

    static let orchestratorId = "orchestrator"

    func toggleMaximize(_ id: String) { maximized = maximized == id ? nil : id }
}

/// Keeps the canvas's file and wiki windows in step with the app. Apart from `CanvasView.body`, whose chain of
/// modifiers is already long for the type checker.
private struct FileAndWikiWindows: ViewModifier {
    @ObservedObject var app: AppModel
    @ObservedObject var model: CanvasModel

    func body(content: Content) -> some View {
        content
            .onChange(of: app.fileOpenRequest?.token) { _, _ in
                if let url = app.fileOpenRequest?.url { model.open(.file(url)) }
            }
            .onChange(of: app.openFiles) { _, open in
                for w in model.windows { if case .file(let url) = w.kind, !open.contains(url) { model.close(w.id) } }
            }
            .onChange(of: app.wikiShown, initial: true) { _, _ in
                if app.wikiOpen { model.open(.wiki) }
            }
            .onChange(of: app.wikiOpen) { _, open in
                if !open { model.close(CanvasKind.wiki.key) }
            }
    }
}

/// Spatial view: the orchestrator is always docked on the left, thread / Jira / incident windows sit side by side in
/// the middle (two share the screen, more scroll sideways), and thread cards wait in a tray on the right. Turned on in Settings → Theme.
struct CanvasView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var manager: ThreadManager
    let session: ChatSession
    let project: Project
    @StateObject private var model = CanvasModel()
    @AppStorage(Glass.toneKey) private var tone = "dark"

    private let trayWidth: CGFloat = 340
    private let gap: CGFloat = 14
    private let top: CGFloat = 62
    private let margin: CGFloat = 16

    @State private var showDone = false

    /// Finished threads not open as windows, newest first.
    private var doneThreads: [ChatThread] {
        manager.threads.filter { $0.status == .done && !model.has(.thread($0.id)) }.reversed()
    }

    private var trayThreads: [ChatThread] {
        manager.threads.filter { $0.status != .done && !model.has(.thread($0.id)) }
    }

    var body: some View {
        GeometryReader { geo in
            let full = model.maximized != nil
            let leftX = margin
            // Visible width of the scrolling row (everything right of the tool rail).
            let viewW = max(400, geo.size.width - leftX - margin)
            let height = max(300, geo.size.height - top - margin)
            let orchW = min(640, max(480, viewW * 0.36))
            // Orchestrator + two windows fill the screen; the thread list is then one scroll to the right.
            // On smaller screens (14") windows keep a readable width and the row scrolls instead.
            // Automatic width is capped so a very wide screen does not stretch windows; drag an edge to change it.
            let autoW = min(860, max(580, (viewW - orchW - 2 * gap) / 2))
            let winW = full ? viewW : autoW
            // The browser window starts wider: web pages need desktop width (a narrow window cuts tables and menus).
            let webW = full ? viewW : max(autoW, min(1100, viewW * 0.7))

            ZStack(alignment: .topLeading) {
                CanvasBackdrop(offset: .zero, scale: 1)

                // One row that scrolls sideways: orchestrator, open windows, thread list.
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: gap) {
                            if !full || model.maximized == CanvasModel.orchestratorId {
                                orchestratorPanel
                                    .frame(width: model.maximized == CanvasModel.orchestratorId ? viewW : (model.widths[CanvasModel.orchestratorId] ?? orchW), height: height)
                                    .overlay(alignment: .trailing) {
                                        if model.maximized == nil {
                                            ResizeHandle(model: model, id: CanvasModel.orchestratorId, current: model.widths[CanvasModel.orchestratorId] ?? orchW)
                                        }
                                    }
                                    .id("orchestrator")
                            }
                            ForEach(model.maximized.map { id in model.windows.filter { $0.id == id } } ?? model.windows) { w in
                                windowView(w, isMax: model.maximized == w.id)
                                    .frame(width: full ? viewW : (model.widths[w.id] ?? (w.kind == .web ? webW : winW)), height: height)
                                    .overlay(alignment: .trailing) {
                                        if !full { ResizeHandle(model: model, id: w.id, current: model.widths[w.id] ?? (w.kind == .web ? webW : winW)) }
                                    }
                                    .id(w.id)
                            }
                            if !full {
                                tray
                                    .frame(width: trayWidth, height: height)
                                    .id("tray")
                            }
                        }
                        .padding(.trailing, margin)
                    }
                    .scrollIndicators(.automatic)
                    .onChange(of: model.revealCount) { _, _ in
                        guard let id = model.reveal else { return }
                        withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .trailing) }
                    }
                }
                .frame(width: geo.size.width - leftX, height: height)
                .offset(x: leftX, y: top)

                topBar
                    .offset(x: margin, y: 14)
            }
            .onChange(of: app.selectedThreadId) { _, id in
                if let id { model.open(.thread(id)); app.selectedThreadId = nil }
            }
            // A thread that becomes done closes its window (it moves to Done in the list).
            .onChange(of: manager.threads) { old, new in
                for t in new where t.status == .done && old.first(where: { $0.id == t.id })?.status != .done {
                    model.close(CanvasKind.thread(t.id).key)
                }
            }
            .onChange(of: project.id) { _, _ in
                model.closeAll()
                app.selectedThreadId = nil
                // Incidents are app-wide: their windows stay.
                for id in app.openIncidents { model.open(.incident(id)) }
                if app.jiraOpen { model.open(.jira) }
                if app.wikiOpen { model.open(.wiki) }
                if app.webOpen { model.open(.web) }
            }
            .onChange(of: app.codeOpenRequest?.token) { _, _ in
                if let t = app.codeOpenRequest?.target { model.open(.code(t)) }
            }
            .onChange(of: app.openCode) { _, open in
                for w in model.windows { if case .code(let t) = w.kind, !open.contains(t) { model.close(w.id) } }
            }
            .modifier(FileAndWikiWindows(app: app, model: model))
            .onChange(of: app.jiraOpen, initial: true) { _, open in
                if open { model.open(.jira) } else { model.close(CanvasKind.jira.key) }
            }
            .onChange(of: app.webOpen, initial: true) { _, open in
                if open { model.open(.web) } else { model.close(CanvasKind.web.key) }
            }
            .onChange(of: app.openIncidents, initial: true) { _, ids in
                for id in ids { model.open(.incident(id)) }
                for w in model.windows { if case .incident(let id) = w.kind, !ids.contains(id) { model.close(w.id) } }
            }
        }
        .tint(Glass.accent(tone))
        .environment(\.inGlass, true)
        .clipped()
    }

    // MARK: Windows

    private func title(_ kind: CanvasKind) -> (String, String) {
        switch kind {
        case .thread(let id): return (manager.thread(id)?.title ?? "Thread", "bubble.left.and.bubble.right")
        case .jira: return ("Jira", "checklist")
        case .wiki: return ("Wiki", "books.vertical")
        case .web: return ("Web", "globe")
        case .incident(let id): return (app.incidentManager?.incident(id)?.shortName ?? "Incident", "stethoscope")
        case .code(let t): return (t.title == "Code" ? "Code" : "Code · \(t.title)", "chevron.left.forwardslash.chevron.right")
        case .file(let url): return (url.lastPathComponent, "doc.text")
        }
    }

    private func closeWindow(_ w: CanvasWindow) {
        switch w.kind {
        case .thread: model.close(w.id)
        case .jira: app.closeJira()
        case .wiki: app.closeWiki()
        case .web: app.closeWeb()
        case .incident(let id): app.closeIncident(id)
        case .code(let t): app.closeCode(t)
        case .file(let url): app.closeFile(url)
        }
        model.close(w.id)
    }

    private var orchestratorPanel: some View {
        VStack(spacing: 0) {
            Text("Orchestrator").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).frame(height: 30)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.toggleMaximize(CanvasModel.orchestratorId) }
                .help("Double-click to fill the screen, again to go back")
                .overlay(alignment: .trailing) {
                    NewConversationButton(app: app, session: session).padding(.trailing, 14)
                }
            ChatView(session: session, placeholder: "Ask a question or start a task…",
                     onDecide: { id, choice in app.decide(id, choice) },
                     onOpenThread: { app.openThread($0) })
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .glassPanel()
    }

    private func windowView(_ w: CanvasWindow, isMax: Bool) -> some View {
        let (name, icon) = title(w.kind)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                // A thread window shows its title in its own header just below, so the bar stays empty.
                if case .thread = w.kind {} else {
                    Image(systemName: icon).font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                }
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
                case .thread(let id): ThreadWindowBody(app: app, manager: manager, id: id) { model.toggleMaximize(w.id) }.id(id)
                case .jira: JiraPanel(store: app.jira)
                case .wiki: WikiPanel(store: app.wiki, chats: app.wikiChats, openURL: { app.openWebPage($0) })
                case .web: WebPanel(store: app.web)
                case .incident(let id):
                    if let m = app.incidentManager { IncidentView(app: app, manager: m, incidentId: id).id(id) }
                    else { Color.clear }
                case .code(let t):
                    CodePanel(target: t, openRequest: app.codeOpenRequest?.target == t ? app.codeOpenRequest : nil)
                case .file(let url): FileViewer(url: url, projectFolder: app.project?.folder).id(url)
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
            if trayThreads.isEmpty && doneThreads.isEmpty {
                Text(manager.threads.isEmpty ? "No threads yet. Ask the orchestrator for a task and a card appears here." : "All threads are open.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(20)
            }
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(trayThreads) { t in
                        ThreadCard(thread: t, selected: false)
                            .frame(height: CanvasModel.cardHeight)
                            .onTapGesture { app.selectedThreadId = t.id }
                    }
                    if !doneThreads.isEmpty {
                        Button { showDone.toggle() } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showDone ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                                Text("Done (\(doneThreads.count))").font(.system(size: 12, weight: .semibold))
                                Spacer()
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 6)
                        if showDone {
                            ForEach(doneThreads) { t in
                                HStack(spacing: 8) {
                                    StatusDot(status: t.status)
                                    Text(t.title).font(.system(size: 12)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .glassPanel(cornerRadius: 14)
                                .contentShape(Rectangle())
                                .onTapGesture { app.selectedThreadId = t.id }
                            }
                        }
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
            toolRail
        }
    }

    private var toolRail: some View {
        HStack(spacing: 16) {
            railButton("sidebar.left", "Show or hide the project list") {
                app.columnVisibility = app.columnVisibility == .detailOnly ? .all : .detailOnly
            }
            railButton("checklist", "Open Jira") { app.openJira(.mine) }
            railButton("globe", "Open the web browser (test your web app)") { app.openWeb() }
            railButton("books.vertical", "Search the company wiki") { app.openWiki() }
            railButton("circle.lefthalf.filled", "Change the glass color (graphite, slate, light)") {
                tone = Glass.next(tone)
            }
            railButton("rectangle.split.3x1", "Back to the classic view") {
                UserDefaults.standard.set(false, forKey: AppModel.glassCanvasKey)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 2)
        .glassPill()
    }

    private func railButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14)).frame(width: 28, height: 30)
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
    var onHeaderDoubleClick: (() -> Void)?
    @State private var session: ChatSession?

    var body: some View {
        Group {
            if let t = manager.thread(id), let s = session {
                ThreadChat(thread: t, session: s, manager: manager, app: app, showBack: false, onHeaderDoubleClick: onHeaderDoubleClick)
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

/// Thin strip on a window's right edge: drag to change its width, double-click to go back to automatic.
struct ResizeHandle: View {
    @ObservedObject var model: CanvasModel
    let id: String
    let current: CGFloat
    @State private var start: CGFloat?

    var body: some View {
        Rectangle().fill(Color.clear)
            .frame(width: 10)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { v in
                    if start == nil { start = current }
                    model.setWidth(id, (start ?? current) + v.translation.width)
                }
                .onEnded { _ in start = nil; model.saveWidths() })
            .onTapGesture(count: 2) { model.resetWidth(id) }
            .help("Drag to change the width. Double-click for automatic width.")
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
        .glassPanel(cornerRadius: 20)
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
