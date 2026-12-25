import SwiftUI
import ClaudeTeamCore

/// Settings window (⌘,): General, Usage, Diagnostics tabs.
struct SettingsView: View {
    @ObservedObject var app: AppModel

    var body: some View {
        TabView {
            GeneralSettings(app: app)
                .tabItem { Label("General", systemImage: "gearshape") }
            UsageSettings(app: app)
                .tabItem { Label("Usage", systemImage: "dollarsign.circle") }
            JiraSettings(store: app.jira)
                .tabItem { Label("Jira", systemImage: "checklist") }
            WikiSettings(store: app.wiki)
                .tabItem { Label("Wiki", systemImage: "books.vertical") }
            DiagnosticsSettings(app: app)
                .tabItem { Label("Diagnostics", systemImage: "stethoscope") }
        }
        .frame(width: 520)
    }
}

/// claude path, default model, thread limits, idle stop, resume at launch, notifications, handoff.
struct GeneralSettings: View {
    @ObservedObject var app: AppModel
    @AppStorage(AppModel.claudePathKey) private var claudePathSetting = ""
    @AppStorage(AppModel.codexPathKey) private var codexPathSetting = ""
    @AppStorage(AppModel.defaultModelKey) private var defaultModel = ModelChoice.defaultAlias
    @AppStorage(AppModel.maxThreadsKey) private var maxThreads = 3
    @AppStorage(AppModel.idleMinutesKey) private var idleMinutes = 30
    @AppStorage(AppModel.autoResumeKey) private var autoResume = false
    @AppStorage(AppModel.notificationsKey) private var notifications = true
    @AppStorage(AppModel.handoffTokensKey) private var handoffTokens = 150_000
    @AppStorage(AppModel.chromeEnabledKey) private var chromeEnabled = false
    @AppStorage(AppModel.chromeURLKey) private var chromeURL = ""
    @AppStorage(AppModel.chromeModeKey) private var chromeMode = AppModel.chromeMode
    @AppStorage(AppModel.otherCodeKey) private var otherCode = ""
    @AppStorage(AppModel.incidentSchemeKey) private var incidentScheme = IncidentScheme.defaultText
    @State private var chromeError: String?
    @AppStorage(AppModel.glassCanvasKey) private var glassCanvas = false
    @AppStorage(Glass.toneKey) private var glassTone = "dark"
    @AppStorage(TextScale.key) private var textScale = TextScale.defaultValue
    @AppStorage(TerminalFont.familyKey) private var terminalFont = ""
    @AppStorage(TerminalFont.sizeKey) private var terminalFontSize = 12.0
    @State private var monoFamilies: [String] = []
    @State private var npxPath: String?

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
            Section("Theme") {
                Picker("Look", selection: Binding(
                    get: { glassCanvas ? (["dark", "slate", "light"].contains(glassTone) ? glassTone : "dark") : "classic" },
                    set: { v in
                        glassCanvas = v != "classic"
                        if v != "classic" { glassTone = v }
                    })) {
                    Text("Classic").tag("classic")
                    Text("Glass graphite").tag("dark")
                    Text("Glass slate").tag("slate")
                    Text("Glass light").tag("light")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(glassCanvas
                     ? "Canvas view: the orchestrator, open windows and thread cards side by side on glass. Graphite is a warm dark grey, slate a dark blue-grey, light a soft grey. Pick Classic any time if it tires your eyes."
                     : "The normal three-column layout. Pick a Glass look to try the canvas view.")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
            }
            Section("Codex (optional)") {
                let found = AppModel.codexPath()
                LabeledContent("Found at") {
                    Text(found ?? "not found")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                TextField("Custom path", text: $codexPathSetting, prompt: Text("empty = detect automatically"))
                Text("Threads can run on the OpenAI Codex CLI instead of Claude Code: pick it per project in Project Settings, or ask the orchestrator for a Codex thread. Codex uses its own sign-in and config (~/.codex).")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
            }
            Section("Chrome (optional)") {
                Toggle("Let threads use Chrome (Chrome DevTools MCP)", isOn: $chromeEnabled)
                LabeledContent("Node.js (npx)") {
                    Text(npxPath ?? "not found, install Node.js 20.19+ (brew install node)")
                        .foregroundStyle(npxPath == nil ? .red : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Picker("Chrome to use", selection: $chromeMode) {
                    Text("A Chrome just for Claude (recommended)").tag("claude")
                    Text("My running Chrome (asks each time)").tag("mine")
                    Text("Browser URL").tag("url")
                }
                .disabled(!chromeEnabled)
                switch chromeMode {
                case "mine":
                    Text("In Chrome 144+ open chrome://inspect/#remote-debugging, turn on remote debugging and allow the connection each time Chrome asks.")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                case "url":
                    TextField("Browser URL", text: $chromeURL, prompt: Text("http://127.0.0.1:9222"))
                        .disabled(!chromeEnabled)
                    Text("A Chrome you started yourself with --remote-debugging-port and its own --user-data-dir.")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                default:
                    HStack {
                        Button("Open Chrome for Claude") { chromeError = ClaudeChrome.start(bringToFront: true) }
                            .disabled(!chromeEnabled)
                        if let e = chromeError { Text(e).scaledFont(size: 10).foregroundStyle(.red) }
                    }
                    Text("The app opens a normal Chrome window with its own profile (~/.claudeteam/chrome-profile). "
                         + "Sign in there once to the sites threads should read (ServiceNow, Kibana…); the sign-ins stay. "
                         + "It also opens by itself in the background when a thread starts. Nothing to allow each time.")
                        .scaledFont(size: 10)
                        .foregroundStyle(.secondary)
                }
                Text("Reading tools run without asking; clicking, typing and running scripts show an approval card. "
                     + "Applies to threads started after you change it.")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
            }
            .onAppear { npxPath = ChromeDevToolsConfig.findNpx() }
            Section("Code of other teams") {
                TextEditor(text: $otherCode)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 70)
                Text("One per line: a repository folder or URL (“Orders: ~/code/orders”), or for a system with many repositories the folder "
                     + "that holds them or its organization URL (“Billing: ~/code/billing-all” or “Billing: https://github.example.com/billing”). "
                     + "Investigations pick the repository named like the service in the logs (e.g. billing-invoice-service); a URL is cloned when needed. "
                     + "Missing one? Threads ask you. Projects can add their own in Project Settings.")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
            }
            Section("Incident labels (KPI)") {
                TextEditor(text: $incidentScheme)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 90)
                Text("One group per line: “label-prefix (Plain title): value = what it means, value = what it means”. Close Out picks one value per group; the Jira label is prefix-value (e.g. incident-src-partner). "
                     + "Sidebar ▸ Incidents ▸ Export for KPI writes a CSV with these columns.")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
                Button("Reset to Default Labels") { incidentScheme = IncidentScheme.defaultText }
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
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
                Toggle("Resume interrupted threads when the app opens", isOn: $autoResume)
                Toggle("Notify when a thread needs me, is ready or failed", isOn: $notifications)
            }
            Section("Appearance") {
                Picker("Text size", selection: Binding(get: { (textScale * 10).rounded() / 10 },
                                                       set: { TextScale.set($0) })) {
                    ForEach([0.9, 1.0, 1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.8, 2.0], id: \.self) { v in
                        Text("\(Int((v * 100).rounded()))%").tag(v)
                    }
                }
                Text("Also ⌘+ / ⌘- / ⌘0 anywhere in the app. The code editor and the terminal have their own font sizes.")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
            }
            Section("Terminal") {
                Picker("Font", selection: $terminalFont) {
                    Text("Automatic (\(TerminalFont.automaticFamily() ?? "System Mono"))").tag("")
                    ForEach(monoFamilies, id: \.self) { Text($0).tag($0) }
                }
                Stepper("Size \(Int(terminalFontSize)) pt", value: $terminalFontSize, in: 9...24, step: 1)
                Text("Automatic picks an installed Nerd Font (Meslo first) so oh-my-posh and Powerline icons show; "
                     + "otherwise the system monospaced font.")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
            }
            .onAppear { if monoFamilies.isEmpty { monoFamilies = TerminalFont.monospacedFamilies() } }
            .onChange(of: terminalFont) { _, _ in app.terminals.applyFont() }
            .onChange(of: terminalFontSize) { _, _ in app.terminals.applyFont() }
            Section("Orchestrator") {
                Picker("Start a fresh session above", selection: $handoffTokens) {
                    Text("100k tokens").tag(100_000)
                    Text("150k tokens").tag(150_000)
                    Text("300k tokens").tag(300_000)
                    Text("600k tokens").tag(600_000)
                }
                Text("When the context passes this size, the old session writes a summary (kept in the project's daily notes) and the new one starts from it.")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: maxThreads) { _, _ in app.applyThreadSettings() }
        .onChange(of: idleMinutes) { _, _ in app.applyThreadSettings() }
        .onChange(of: handoffTokens) { _, _ in app.applyThreadSettings() }
    }
}

/// Estimated cost per project, from the stored turns.
struct UsageSettings: View {
    @ObservedObject var app: AppModel
    private struct Row: Identifiable {
        let project: Project
        let totals: UsageTotals
        var id: String { project.id }
    }
    @State private var rows: [Row] = []

    var body: some View {
        Form {
            Section {
                if rows.isEmpty {
                    Text("No usage recorded yet.").foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    let p = row.project, u = row.totals
                    LabeledContent {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(u.costText).font(.system(.body, design: .monospaced))
                            Text(detail(u)).scaledFont(size: 10).foregroundStyle(.secondary)
                        }
                    } label: {
                        Text(p.name)
                    }
                }
                if rows.count > 1 {
                    LabeledContent("All projects") {
                        Text(rows.map(\.totals).reduce(UsageTotals(), +).costText)
                            .font(.system(.body, design: .monospaced))
                    }
                }
            } footer: {
                Text("Estimates from claude's total_cost_usd, recorded since this version of the app. Your real bill may differ (proxy, plan, pricing changes). A cache hit under 50% after a few turns usually means the model changed or the proxy drops cache_control.")
                    .scaledFont(size: 10)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: reload)
    }

    private func detail(_ u: UsageTotals) -> String {
        var s = "\(u.turns) turns · \(u.tokens.totalInput.formatted()) in · \(u.tokens.outputTokens.formatted()) out"
        if let r = u.tokens.cacheHitRatio { s += " · cache \(Int((r * 100).rounded()))%" }
        return s
    }

    private func reload() {
        let all = app.usageByProject()
        rows = app.projectList.compactMap { p in all[p.id].map { Row(project: p, totals: $0) } }
            .sorted { $0.totals.costUSD > $1.totals.costUSD }
    }
}

/// Check system + diagnostic bundle.
struct DiagnosticsSettings: View {
    @ObservedObject var app: AppModel
    @State private var checks: [Diagnostics.Check] = []
    @State private var running = false
    @State private var liveTurn = true

    var body: some View {
        Form {
            Section {
                Toggle("Include a short claude turn (checks sign-in and proxy, costs a few tokens)", isOn: $liveTurn)
                HStack {
                    Button(running ? "Checking…" : "Check System") { run() }
                        .disabled(running)
                    if running { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Create Diagnostic Bundle…") { app.writeDiagnosticBundle(checks: checks) }
                        .disabled(running)
                        .help("A zip on your Desktop with these results, the app log and settings. Secrets are masked; no chat content.")
                }
            } footer: {
                Text("Version \(AppModel.versionString)").scaledFont(size: 10).foregroundStyle(.secondary)
            }
            if !checks.isEmpty {
                Section("Results") {
                    ForEach(checks) { c in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: icon(c.status))
                                .foregroundStyle(color(c.status))
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).scaledFont(size: 12, weight: .semibold)
                                Text(c.detail).scaledFont(size: 10).foregroundStyle(.secondary).textSelection(.enabled)
                                if !c.fix.isEmpty {
                                    Text(c.fix).scaledFont(size: 10).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 360)
    }

    private func run() {
        running = true
        let ctx = app.diagnosticsContext(liveTurn: liveTurn)
        Task { @MainActor in
            checks = await Task.detached(priority: .userInitiated) { Diagnostics.run(ctx) }.value
            running = false
        }
    }

    private func icon(_ s: Diagnostics.Status) -> String {
        switch s {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        }
    }

    private func color(_ s: Diagnostics.Status) -> Color {
        switch s {
        case .ok: return .green
        case .warning: return .orange
        case .failed: return .red
        }
    }
}

/// Jira: server, team filter for the sprint board, sign-out. Each team sets its own values.
struct JiraSettings: View {
    @ObservedObject var store: JiraStore
    @State private var server = ""
    @State private var serverError: String?
    @State private var teamFilter = ""
    @AppStorage(JiraStore.pointsFieldKey) private var pointsField = ""
    @AppStorage(JiraStore.byPointsKey) private var byPoints = true
    @State private var detecting = false

    var body: some View {
        Form {
            Section("Server") {
                TextField("Jira MCP server", text: $server, prompt: Text("https://mcp.jira.example.com/mcp"))
                    .onSubmit { saveServer() }
                HStack {
                    Text(serverError ?? "The address of your company's Jira MCP server. Ask your team for it.")
                        .scaledFont(size: 10).foregroundStyle(serverError == nil ? Color.secondary : Color.red)
                    Spacer()
                    Button("Save") { saveServer() }
                        .disabled(server.trimmingCharacters(in: .whitespacesAndNewlines) == store.serverAddress)
                }
                LabeledContent("Signed in") { Text(store.signedIn ? "Yes" : "No").foregroundStyle(.secondary) }
                if store.signedIn { Button("Sign Out of Jira") { store.signOut() } }
                LabeledContent("Jira web (avatars)") {
                    if store.webSignedIn {
                        Button("Sign Out") { store.signOutWeb() }
                    } else {
                        Button("Sign In…") { store.signInWeb() }
                    }
                }
                Text("Avatars come from Jira's web site, which needs its own SSO sign-in. Issues still come from the MCP server.")
                    .scaledFont(size: 10).foregroundStyle(.secondary)
            }
            Section("Sprint board") {
                TextField("Team filter (JQL)", text: $teamFilter, prompt: Text("component in (Team_A)"))
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit { store.setBoardJQL(teamFilter) }
                HStack {
                    Text("Added to the active sprint's issues, so the board, Health and Changes show only your team's part.")
                        .scaledFont(size: 10).foregroundStyle(.secondary)
                    Spacer()
                    Button("Apply") { store.setBoardJQL(teamFilter) }
                        .disabled(teamFilter.trimmingCharacters(in: .whitespacesAndNewlines) == store.boardJQL)
                }
                LabeledContent("Board") { Text(store.board?.name ?? "not chosen").foregroundStyle(.secondary) }
                Toggle("Burndown and progress by story points", isOn: $byPoints)
                HStack {
                    TextField("Story points field", text: $pointsField, prompt: Text("customfield_…"))
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit { store.setPointsField(pointsField) }
                    Button(detecting ? "Detecting…" : "Detect") {
                        detecting = true
                        Task {
                            _ = await store.detectPointsField()
                            pointsField = UserDefaults.standard.string(forKey: JiraStore.pointsFieldKey) ?? ""
                            detecting = false
                        }
                    }
                    .disabled(detecting || !store.signedIn)
                }
                Text("Found by name (\"Story Points\") the first time the board loads. Issues without points count as 0.")
                    .scaledFont(size: 10).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            teamFilter = store.boardJQL
            server = store.serverAddress
        }
    }

    private func saveServer() {
        serverError = store.setServer(server) ? nil : "This is not a web address. It starts with https://."
        if serverError == nil { server = store.serverAddress }
    }
}
