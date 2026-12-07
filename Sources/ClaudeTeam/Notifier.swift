import AppKit
import UserNotifications
import ClaudeTeamCore

/// macOS notifications when a thread needs the user, is ready for review or failed — only while the app is not
/// frontmost. Clicking one opens that thread. Needs a bundle (the .app from scripts/run.sh or build-app.sh):
/// UNUserNotificationCenter crashes in a bare executable, so it is disabled there.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpenThread: ((_ projectId: String, _ threadId: String) -> Void)?
    private var authorized = false

    var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

    func setUp() {
        guard isAvailable else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.authorized = granted } }
        }
    }

    func threadChanged(_ t: ChatThread, projectName: String) {
        guard isAvailable, authorized, !NSApp.isActive,
              UserDefaults.standard.object(forKey: AppModel.notificationsKey) as? Bool ?? true else { return }
        let content = UNMutableNotificationContent()
        switch t.status {
        case .needsYou: content.title = "\(t.title) needs you"
        case .reviewReady: content.title = "\(t.title) is ready for review"
        case .failed: content.title = "\(t.title) failed"
        default: return
        }
        content.subtitle = projectName
        content.body = t.lastSummary ?? ""
        content.sound = .default
        content.userInfo = ["projectId": t.projectId, "threadId": t.id]
        let req = UNNotificationRequest(identifier: "\(t.id)-\(t.status.rawValue)-\(Date().timeIntervalSince1970)",
                                        content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let pid = info["projectId"] as? String
        let tid = info["threadId"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                NSApp.activate(ignoringOtherApps: true)
                if let pid, let tid { self.onOpenThread?(pid, tid) }
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([])
    }
}
