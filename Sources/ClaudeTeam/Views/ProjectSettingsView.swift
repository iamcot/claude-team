import SwiftUI
import ClaudeTeamCore

/// Per-project preferences kept in UserDefaults (no DB migration needed).
enum ProjectPrefs {
    private static func key(_ id: String, _ name: String) -> String { "claudeteam.project.\(id).\(name)" }

    /// Threads running at once for this project; nil = the app setting.
    static func maxThreads(_ id: String) -> Int? {
        let v = UserDefaults.standard.integer(forKey: key(id, "maxThreads"))
        return v > 0 ? v : nil
    }
    static func setMaxThreads(_ id: String, _ v: Int?) { UserDefaults.standard.set(v ?? 0, forKey: key(id, "maxThreads")) }

    /// Work threads ask before each file edit (permission mode default instead of acceptEdits).
    static func askBeforeEdits(_ id: String) -> Bool { UserDefaults.standard.bool(forKey: key(id, "askBeforeEdits")) }
    static func setAskBeforeEdits(_ id: String, _ v: Bool) { UserDefaults.standard.set(v, forKey: key(id, "askBeforeEdits")) }

    /// Allow tool calls without a card, except risky commands (`AutoApprove`). On unless turned off.
    static func autoApprove(_ id: String) -> Bool {
        UserDefaults.standard.object(forKey: key(id, "autoApprove")) as? Bool ?? true
    }
    static func setAutoApprove(_ id: String, _ v: Bool) { UserDefaults.standard.set(v, forKey: key(id, "autoApprove")) }

    /// A second model reviews each work thread's code changes when its turn ends. Off unless turned on (a review is a
    /// whole extra turn; the Review Changes button runs one when wanted).
    static func autoReview(_ id: String) -> Bool { UserDefaults.standard.bool(forKey: key(id, "autoReview")) }
    static func setAutoReview(_ id: String, _ v: Bool) { UserDefaults.standard.set(v, forKey: key(id, "autoReview")) }

    /// Engine of new threads when the orchestrator does not pick one (Claude Code unless set to Codex).
    static func threadEngine(_ id: String) -> ThreadEngine {
        ThreadEngine.parse(UserDefaults.standard.string(forKey: key(id, "threadEngine"))) ?? .claude
    }
    static func setThreadEngine(_ id: String, _ v: ThreadEngine) { UserDefaults.standard.set(v.rawValue, forKey: key(id, "threadEngine")) }

    /// Folders with the code of other systems (partner services…), one per line like "Billing: ~/code/billing". Given to
    /// incident investigations so threads read that code instead of guessing.
    static func otherCode(_ id: String) -> String { UserDefaults.standard.string(forKey: key(id, "otherCode")) ?? "" }

    /// Folder of the firefighter notes / rulebook (one Markdown file per past incident): read first when investigating,
    /// written by Close Out.
    static func notesFolder(_ id: String) -> String {
        (UserDefaults.standard.string(forKey: key(id, "notesFolder")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func setNotesFolder(_ id: String, _ v: String) { UserDefaults.standard.set(v, forKey: key(id, "notesFolder")) }

    /// What investigations get: the app-wide list (Settings, every team's repos) plus this project's own lines.
    static func allOtherCode(_ id: String) -> String {
        let global = UserDefaults.standard.string(forKey: AppModel.otherCodeKey) ?? ""
        return [global, otherCode(id)].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
    static func setOtherCode(_ id: String, _ v: String) { UserDefaults.standard.set(v, forKey: key(id, "otherCode")) }
}

/// Sheet: name, default model, thread limit, file-edit approvals, instructions, remove.
struct ProjectSettingsView: View {
    @ObservedObject var app: AppModel
    let project: Project
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var model = ""
    @State private var customLimit = false
    @State private var limit = 3
    @State private var askBeforeEdits = false
    @State private var autoReview = false
    @State private var autoApprove = true
    @State private var engine = ThreadEngine.claude
    @State private var instructions = ""
    @State private var otherCode = ""
    @State private var notesFolder = ""
    @State private var confirmRemove = false

    private var memory: ProjectMemory { ProjectMemory(projectId: project.id) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Project") {
                    TextField("Name", text: $name)
                    LabeledContent("Folder") {
                        Text(project.folder).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Picker("Default model", selection: $model) {
                        ForEach(ModelChoice.builtIn) { m in Text(m.label).tag(m.alias) }
                        if !model.isEmpty && !ModelChoice.builtIn.contains(where: { $0.alias == model }) {
                            Text(model).tag(model)
                        }
                        Text("Claude default").tag("")
                    }
                }
                Section("Threads") {
                    Picker("Run new threads with", selection: $engine) {
                        ForEach(ThreadEngine.allCases, id: \.self) { e in Text(e.displayName).tag(e) }
                    }
                    Text(engine == .codex
                         ? (AppModel.codexPath() == nil
                            ? "Codex was not found on this Mac. Install it, or set its path in Settings ▸ General."
                            : "Threads run on the Codex CLI unless the orchestrator picks Claude Code. Codex runs commands in its own sandbox (work threads write only inside their folder, research threads are read-only); commands it asks about go through the same approval rules and cards as Claude.")
                         : "The orchestrator can still start a thread on Codex when you ask it to.")
                        .scaledFont(size: 10)
                        .foregroundStyle(engine == .codex && AppModel.codexPath() == nil ? Color.red : Color.secondary)
                    Toggle("Own limit of threads running at once", isOn: $customLimit)
                    if customLimit {
                        Stepper("At most \(limit) running at once", value: $limit, in: 1...10)
                    }
                    Toggle("Run commands without asking", isOn: $autoApprove)
                    Text("On: Claude runs commands and tools without approval cards. It still asks for risky ones: sudo, rm -r/-f, git commit/push/reset/checkout, kill, chmod, piping into a shell, publishing or deploying, and editing files outside the project folder.")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                    Toggle("Ask before work threads edit files", isOn: $askBeforeEdits)
                    Text("Off: work threads edit files in their own worktree without asking (commands still ask). Applies to threads started or resumed after the change.")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                    Toggle("Review code changes automatically", isOn: $autoReview)
                    Text("Off: use the shield menu in a work thread’s header: Review with Another Model (another engine checks the changes against the criteria notes review/*.md), Mutation Test the Changes, or Write Tests from the Ticket. On: every work thread that changed code is reviewed when its turn ends, which uses a whole extra turn each time.")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                }
                Section("Instructions for the orchestrator") {
                    TextEditor(text: $instructions)
                        .scaledFont(size: 12)
                        .frame(minHeight: 120)
                    Text("Standing rules for this project (language, conventions, what to avoid). Used from the orchestrator's next start or handoff.")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                }
                Section("Incidents") {
                    TextField("Firefighter notes folder", text: $notesFolder, prompt: Text("e.g. ~/code/orders/docs/firefighter"))
                    Text("Past incidents, one Markdown file each. Investigations read them first; Close Out writes a new one there.")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                }
                Section("Code of other systems") {
                    TextEditor(text: $otherCode)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 60)
                    Text("Only for this project, added to the list in Settings ▸ General. One per line, for example “Billing: ~/code/billing”.")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Remove Project from ClaudeTeam…", role: .destructive) { confirmRemove = true }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 520, height: 600)
        .onAppear(perform: load)
        .confirmationDialog("Remove “\(project.name)” from ClaudeTeam?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                let id = project.id
                dismiss()
                // After the sheet has gone (it still shows this project while closing).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { app.removeProject(id) } }
            }
        } message: {
            Text("Its orchestrator and threads stop and disappear from the app. The folder, worktrees, branches and notes stay on disk.")
        }
    }

    private func load() {
        name = project.name
        model = project.model ?? ""
        let own = ProjectPrefs.maxThreads(project.id)
        customLimit = own != nil
        limit = own ?? 3
        askBeforeEdits = ProjectPrefs.askBeforeEdits(project.id)
        autoReview = ProjectPrefs.autoReview(project.id)
        autoApprove = ProjectPrefs.autoApprove(project.id)
        engine = ProjectPrefs.threadEngine(project.id)
        instructions = memory.instructions
        otherCode = ProjectPrefs.otherCode(project.id)
        notesFolder = ProjectPrefs.notesFolder(project.id)
    }

    private func save() {
        if name != project.name { app.renameProject(project.id, to: name) }
        if model != (project.model ?? "") { app.setProjectModel(project.id, model.isEmpty ? nil : model) }
        ProjectPrefs.setMaxThreads(project.id, customLimit ? limit : nil)
        ProjectPrefs.setAskBeforeEdits(project.id, askBeforeEdits)
        ProjectPrefs.setAutoReview(project.id, autoReview)
        ProjectPrefs.setOtherCode(project.id, otherCode)
        ProjectPrefs.setNotesFolder(project.id, notesFolder)
        ProjectPrefs.setAutoApprove(project.id, autoApprove)
        ProjectPrefs.setThreadEngine(project.id, engine)
        app.refreshAutoApprove(projectId: project.id)
        if instructions.trimmingCharacters(in: .whitespacesAndNewlines) != memory.instructions {
            try? memory.setInstructions(instructions)
        }
        app.applyThreadSettings()
    }
}
