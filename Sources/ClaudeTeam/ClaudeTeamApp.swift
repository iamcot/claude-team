import SwiftUI
import AppKit
import ClaudeTeamCore

@main
struct ClaudeTeamApp: App {
    @StateObject private var app = AppModel()

    init() {
        // Chỉ khi chạy file thực thi trần (`swift run`): cần tự bật chế độ app thường. Trong .app thì để macOS lo.
        if Bundle.main.bundleIdentifier == nil {
            NSApplication.shared.setActivationPolicy(.regular)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    var body: some Scene {
        WindowGroup("ClaudeTeam") {
            RootView(app: app)
                .frame(minWidth: 960, minHeight: 560)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    app.shutdown()
                }
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands {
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
