import SwiftUI
import AppKit
import SwiftTerm
import ClaudeTeamCore

/// Terminals inside the app (SwiftTerm, a real pty running the user's login shell), shown as a panel at the bottom
/// of the window like VS Code. Tabs belong to a project and keep running while the panel is hidden or another
/// project is open; they close when their shell exits or the app quits.
@MainActor
final class TerminalStore: ObservableObject {
    struct Tab: Identifiable {
        let id = UUID()
        let projectId: String
        var title: String
        let cwd: String
        let view: IMETerminalView
    }

    @Published private(set) var tabs: [Tab] = []
    /// Selected tab per project.
    @Published var selected: [String: UUID] = [:]
    private var delegates: [UUID: TerminalDelegate] = [:]

    func tabs(projectId: String) -> [Tab] { tabs.filter { $0.projectId == projectId } }

    func selectedTab(projectId: String) -> Tab? {
        let list = tabs(projectId: projectId)
        return list.first { $0.id == selected[projectId] } ?? list.last
    }

    @discardableResult
    func open(projectId: String, cwd: String, title: String) -> UUID {
        let view = IMETerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        view.font = TerminalFont.current()
        view.nativeBackgroundColor = .textBackgroundColor
        view.nativeForegroundColor = .textColor
        view.caretColor = .controlAccentColor
        view.optionAsMetaKey = false  // keep Option for typing special characters (Vietnamese keyboards, @ on some layouts)
        let tab = Tab(projectId: projectId, title: title, cwd: cwd, view: view)
        let id = tab.id
        let delegate = TerminalDelegate(
            onTitle: { [weak self] t in self?.rename(id, t) },
            onExit: { [weak self] in self?.remove(id) })
        view.processDelegate = delegate
        delegates[id] = delegate
        tabs.append(tab)
        selected[projectId] = id

        let shell = Self.loginShell()
        view.startProcess(executable: shell, args: ["-l"], environment: Self.environment(),
                          execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: cwd)
        return id
    }

    /// Closes a tab: hang up the shell (an interactive shell ignores SIGTERM) and drop the pty.
    func close(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        let pid = tab.view.process?.shellPid ?? 0
        if pid > 0 { kill(pid, SIGHUP) }
        tab.view.process?.terminate()
        remove(id)
    }

    /// Settings changed: new font for every open terminal.
    func applyFont() {
        let f = TerminalFont.current()
        for t in tabs { t.view.font = f }
    }

    func closeAll() {
        for t in tabs { close(t.id) }
    }

    private func remove(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: i)
        delegates[id] = nil
        tab.view.removeFromSuperview()
        if selected[tab.projectId] == id {
            selected[tab.projectId] = tabs(projectId: tab.projectId).last?.id
        }
    }

    private func rename(_ id: UUID, _ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[i].title = String(t.prefix(40))
    }

    static func loginShell() -> String {
        if let s = ProcessInfo.processInfo.environment["SHELL"], !s.isEmpty { return s }
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell { return String(cString: sh) }
        return "/bin/zsh"
    }

    /// The app's environment (an app started from Finder has a short PATH; the login shell rebuilds it) plus
    /// terminal settings.
    static func environment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "ClaudeTeam"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        for key in env.keys where key.hasPrefix("CLAUDETEAM_") { env[key] = nil }
        return env.map { "\($0.key)=\($0.value)" }
    }
}

/// SwiftTerm 1.10.1 ignores IME composition (`setMarkedText` does nothing, `hasMarkedText` is always false) and
/// drops text committed as an attributed string, so Vietnamese Telex/VNI from the macOS input sources showed
/// nothing while typing and sometimes lost letters. This keeps the marked text, shows it underlined at the cursor,
/// and commits it as plain text. (Newer SwiftTerm fixes this but needs the Metal toolchain to build.)
final class IMETerminalView: LocalProcessTerminalView {
    private var marked: String?
    private var overlay: NSTextField?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let s = Self.plain(string)
        marked = s.isEmpty ? nil : s
        updateOverlay()
    }

    override func unmarkText() {
        if let m = marked { marked = nil; super.insertText(m as NSString, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        updateOverlay()
    }

    override func hasMarkedText() -> Bool { marked != nil }

    override func markedRange() -> NSRange {
        guard let m = marked else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: 0, length: (m as NSString).length)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        marked = nil
        updateOverlay()
        super.insertText(Self.plain(string) as NSString, replacementRange: replacementRange)
    }

    private static func plain(_ string: Any) -> String {
        (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }

    private func updateOverlay() {
        guard let m = marked else {
            overlay?.removeFromSuperview()
            overlay = nil
            return
        }
        let field: NSTextField
        if let o = overlay {
            field = o
        } else {
            field = NSTextField(labelWithString: "")
            field.drawsBackground = true
            field.backgroundColor = .textBackgroundColor
            addSubview(field)
            overlay = field
        }
        field.attributedStringValue = NSAttributedString(string: m, attributes: [
            .font: font,
            .foregroundColor: NSColor.textColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
        field.sizeToFit()
        // Caret position: firstRect gives it in screen coordinates.
        let screen = firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        guard let window, screen != .zero else { return }
        let local = convert(window.convertFromScreen(screen), from: nil)
        field.frame = NSRect(x: local.minX, y: local.minY, width: field.frame.width, height: max(field.frame.height, local.height))
    }
}

/// Terminal font: the family chosen in Settings, else an installed Nerd Font (needed by oh-my-posh / Powerline
/// prompts), else the system monospaced font.
enum TerminalFont {
    static let familyKey = "claudeteam.terminalFont"
    static let sizeKey = "claudeteam.terminalFontSize"

    static func current() -> NSFont {
        let d = UserDefaults.standard
        let size = d.double(forKey: sizeKey) > 0 ? d.double(forKey: sizeKey) : 12
        let chosen = d.string(forKey: familyKey) ?? ""
        let family = chosen.isEmpty ? automaticFamily() : chosen
        if let family, let f = font(family: family, size: size) { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func font(family: String, size: CGFloat) -> NSFont? {
        NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
            ?? NSFont(name: family, size: size)
    }

    /// First installed Nerd Font, preferring the Meslo mono variants that oh-my-posh recommends.
    static func automaticFamily() -> String? {
        let families = NSFontManager.shared.availableFontFamilies
        let preferred = ["MesloLGL Nerd Font Mono", "MesloLGM Nerd Font Mono", "MesloLGS Nerd Font Mono",
                         "MesloLGL Nerd Font", "MesloLGM Nerd Font", "MesloLGS Nerd Font", "MesloLGS NF"]
        if let p = preferred.first(where: families.contains) { return p }
        return families.first { $0.contains("Nerd Font Mono") } ?? families.first { $0.contains("Nerd Font") }
    }

    /// Installed families whose regular face is fixed pitch (plus every Nerd Font).
    static func monospacedFamilies() -> [String] {
        NSFontManager.shared.availableFontFamilies.filter { fam in
            if fam.contains("Nerd Font") { return true }
            return font(family: fam, size: 12)?.isFixedPitch ?? false
        }
    }
}

/// SwiftTerm delegate; forwards title changes and exit to the store on the main thread.
final class TerminalDelegate: NSObject, LocalProcessTerminalViewDelegate {
    private let onTitle: @MainActor (String) -> Void
    private let onExit: @MainActor () -> Void

    init(onTitle: @escaping @MainActor (String) -> Void, onExit: @escaping @MainActor () -> Void) {
        self.onTitle = onTitle
        self.onExit = onExit
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        let f = onTitle
        DispatchQueue.main.async { MainActor.assumeIsolated { f(title) } }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        let f = onExit
        DispatchQueue.main.async { MainActor.assumeIsolated { f() } }
    }
}

/// Hosts a terminal view that the store owns, so it survives SwiftUI rebuilding the panel.
struct TerminalHost: NSViewRepresentable {
    let view: LocalProcessTerminalView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        attach(to: container)
    }

    private func attach(to container: NSView) {
        guard view.superview !== container else { return }
        view.removeFromSuperview()
        container.subviews.forEach { $0.removeFromSuperview() }
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
}

/// Bottom panel: drag handle, tab bar (+ menu for the project folder or a thread's folder), the selected terminal.
struct TerminalPanel: View {
    @ObservedObject var app: AppModel
    @ObservedObject var store: TerminalStore
    @AppStorage("claudeteam.terminalHeight") private var height: Double = 240
    @State private var dragStart: Double?

    var body: some View {
        let pid = app.project?.id ?? ""
        let tabs = store.tabs(projectId: pid)
        let current = store.selectedTab(projectId: pid)
        VStack(spacing: 0) {
            handle
            HStack(spacing: 4) {
                Text("TERMINAL")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 6)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(tabs) { t in
                            tabButton(t, selected: t.id == current?.id)
                        }
                    }
                }
                newMenu
                Spacer(minLength: 0)
                Button { app.showTerminal = false } label: {
                    Image(systemName: "chevron.down").frame(width: 22, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Hide the terminal (⌃`)")
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            Divider()
            if let t = current {
                TerminalHost(view: t.view)
                    .id(t.id)
                    .padding(.leading, 6)
            } else {
                VStack(spacing: 8) {
                    Text("No terminal open").foregroundStyle(.secondary)
                    Button("New Terminal") { app.openTerminal() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: height)
        .background(Chrome.contentBackground)
    }

    private var handle: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .overlay(
                Color.clear
                    .frame(height: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { v in
                                let start = dragStart ?? height
                                dragStart = start
                                height = min(max(start - v.translation.height, 100), 900)
                            }
                            .onEnded { _ in dragStart = nil }
                    )
            )
    }

    private func tabButton(_ t: TerminalStore.Tab, selected: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "terminal").font(.system(size: 10))
            Text(t.title).font(.system(size: 11)).lineLimit(1)
            Button { store.close(t.id) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close this terminal")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.secondary.opacity(0.18) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { store.selected[t.projectId] = t.id }
        .help(t.cwd)
    }

    private var newMenu: some View {
        Menu {
            Button("Project Folder") { app.openTerminal(folder: app.project?.folder) }
            let threads = (app.threadManager?.threads ?? []).filter { $0.worktreePath != nil }
            if !threads.isEmpty {
                Divider()
                ForEach(threads, id: \.id) { t in
                    Button("Thread: \(t.title)") { app.openTerminal(folder: t.worktreePath, title: t.title) }
                }
            }
        } label: {
            Image(systemName: "plus")
        } primaryAction: {
            app.openTerminal()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("New terminal (click: current folder; hold: choose a thread's folder)")
    }
}
