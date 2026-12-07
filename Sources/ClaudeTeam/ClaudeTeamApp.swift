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
            CommandGroup(after: .newItem) {
                Button("Open Project Folder…") { app.chooseFolder() }
                    .keyboardShortcut("o", modifiers: [.command])
            }
        }

        Settings {
            SettingsView(app: app)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Closing the main window quits (threads and the orchestrator stop cleanly) instead of leaving an app
    /// without a window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
