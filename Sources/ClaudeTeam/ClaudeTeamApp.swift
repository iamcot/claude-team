import SwiftUI
import AppKit
import ClaudeTeamCore

@main
struct ClaudeTeamApp: App {
    @StateObject private var app = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Chỉ khi chạy file thực thi trần (`swift run`): cần tự bật chế độ app thường. Trong .app thì để macOS lo.
        if Bundle.main.bundleIdentifier == nil {
            NSApplication.shared.setActivationPolicy(.regular)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    var body: some Scene {
        // One main window (not a WindowGroup): the app holds one AppModel, and a second window or a window
        // re-created after closing got a broken state. Closing it quits the app; ⌘W only closes tabs.
        Window("ClaudeTeam", id: "main") {
            RootView(app: app)
                .appTextScale()
                .frame(minWidth: 960, minHeight: 560)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    app.shutdown()
                }
        }
        // No toolbar: our own headers start at the top of the window, so the center header and the right panel's
        // tab bar share one line, and the sidebar starts under the window buttons.
        .windowStyle(.hiddenTitleBar)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .appInfo) {
                Button("About ClaudeTeam") { AboutPanel.show() }
            }
            CommandGroup(after: .newItem) {
                Button("Open Project Folder…") { app.chooseFolder() }
                    .keyboardShortcut("o", modifiers: [.command])
                Button("Go to File…") { if app.project != nil { app.showQuickOpen.toggle() } }
                    .keyboardShortcut("p", modifiers: [.command])
            }
            CommandGroup(after: .toolbar) {
                Button("Bigger Text") { TextScale.bigger() }
                    .keyboardShortcut("=", modifiers: [.command])
                Button("Smaller Text") { TextScale.smaller() }
                    .keyboardShortcut("-", modifiers: [.command])
                Button("Actual Text Size") { TextScale.reset() }
                    .keyboardShortcut("0", modifiers: [.command])
                Divider()
            }
            CommandGroup(after: .sidebar) {
                Button("Toggle Terminal") { app.toggleTerminal() }
                    .keyboardShortcut("`", modifiers: [.control])
                Button("New Terminal") { app.openTerminal() }
                    .keyboardShortcut("`", modifiers: [.control, .shift])
            }
        }

        Settings {
            SettingsView(app: app)
                .appTextScale()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    /// ⌘+ is ⌘⇧= on most layouts, which the "Bigger Text" menu item (⌘=) does not match; catch it here.
    func applicationDidFinishLaunching(_ notification: Notification) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.command), !flags.contains(.control), !flags.contains(.option),
               event.charactersIgnoringModifiers == "+" || (flags.contains(.shift) && event.charactersIgnoringModifiers == "=") {
                TextScale.bigger()
                return nil
            }
            return event
        }
    }

    /// Closing the main window quits (threads and the orchestrator stop cleanly) instead of leaving an app
    /// without a window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Standard About panel with a credits line (author, coffee link, issues link).
enum AboutPanel {
    /// Set to a donation page (Buy Me a Coffee, Ko-fi…) to make "buy me a coffee" a link.
    static let coffeeURL: URL? = nil
    static let issuesURL = URL(string: "https://github.com/iamcot/claude-team/issues")!

    static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits()])
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func credits() -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: para,
        ]
        let s = NSMutableAttributedString(string: "Developed by CoT with ❤️\nFeel free to ", attributes: base)
        s.append(link("buy me a coffee", coffeeURL, base))
        s.append(NSAttributedString(string: " or ", attributes: base))
        s.append(link("raise an issue", issuesURL, base))
        s.append(NSAttributedString(string: ".", attributes: base))
        return s
    }

    private static func link(_ text: String, _ url: URL?, _ base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        var attrs = base
        if let url { attrs[.link] = url }
        return NSAttributedString(string: text, attributes: attrs)
    }
}
