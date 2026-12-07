import SwiftUI
import AppKit
import ClaudeTeamCore

@main
struct ClaudeTeamApp: App {
    init() {
        // Cho phép chạy từ `swift run` / terminal như một app thường.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 8) {
                Text("ClaudeTeam").font(.largeTitle)
                Text("Phiên bản \(ClaudeTeamCore.version)").foregroundStyle(.secondary)
            }
            .frame(minWidth: 320, minHeight: 200)
        }
    }
}
