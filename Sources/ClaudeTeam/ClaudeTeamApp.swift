import SwiftUI
import AppKit
import ClaudeTeamCore

@main
struct ClaudeTeamApp: App {
    @StateObject private var app = AppModel()

    init() {
        // Cho phép chạy từ `swift run` / terminal như một app thường.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("ClaudeTeam") {
            RootView(app: app)
                .frame(minWidth: 760, minHeight: 480)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    app.shutdown()
                }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Open Project Folder…") { app.chooseFolder() }
                    .keyboardShortcut("o", modifiers: [.command])
            }
        }
    }
}
