import SwiftUI
import ClaudeTeamCore

/// Settings window (⌘,): claude path, default model, thread limits, idle stop, resume at launch, notifications.
struct SettingsView: View {
    @ObservedObject var app: AppModel
    @AppStorage(AppModel.claudePathKey) private var claudePathSetting = ""
    @AppStorage(AppModel.defaultModelKey) private var defaultModel = ModelChoice.defaultAlias
    @AppStorage(AppModel.maxThreadsKey) private var maxThreads = 3
    @AppStorage(AppModel.idleMinutesKey) private var idleMinutes = 30
    @AppStorage(AppModel.autoResumeKey) private var autoResume = false
    @AppStorage(AppModel.notificationsKey) private var notifications = true
    @AppStorage(AppModel.handoffTokensKey) private var handoffTokens = 150_000

    var body: some View {
        Form {
            Section("Claude Code") {
                LabeledContent("Found at") {
                    Text(app.claudePath ?? "not found")
                        .foregroundStyle(app.claudePath == nil ? .red : .secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                TextField("Custom path", text: $claudePathSetting, prompt: Text("empty = detect automatically"))
                HStack {
                    Button("Choose…") { app.chooseClaudeBinary() }
                    Button("Detect Again") { app.setClaudePath(claudePathSetting) }
                }
            }
            Section("New projects") {
                Picker("Default model", selection: $defaultModel) {
                    ForEach(ModelChoice.builtIn) { m in Text(m.label).tag(m.alias) }
                }
            }
            Section("Threads") {
                Stepper("At most \(maxThreads) running at once", value: $maxThreads, in: 1...10)
                Picker("Stop an idle thread after", selection: $idleMinutes) {
                    Text("10 minutes").tag(10)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                    Text("Never").tag(0)
                }
                Text("A stopped thread keeps its session; sending it a message resumes it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Resume interrupted threads when the app opens", isOn: $autoResume)
                Toggle("Notify when a thread needs me, is ready or failed", isOn: $notifications)
            }
            Section("Orchestrator") {
                Picker("Start a fresh session above", selection: $handoffTokens) {
                    Text("100k tokens").tag(100_000)
                    Text("150k tokens").tag(150_000)
                    Text("300k tokens").tag(300_000)
                    Text("600k tokens").tag(600_000)
                }
                Text("Also on the first message of a new day. The old session writes a summary (kept in the project's daily notes) and the new one starts from it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onChange(of: maxThreads) { _, _ in app.applyThreadSettings() }
        .onChange(of: idleMinutes) { _, _ in app.applyThreadSettings() }
        .onChange(of: handoffTokens) { _, _ in app.applyThreadSettings() }
    }
}
