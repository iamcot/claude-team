import AppKit
import SwiftUI
import ClaudeTeamCore

/// Incident tab of the right panel: what the investigating threads found so far, drawn from the incident's data
/// (incident_* tools). Root cause and chain at the top, then the path of the failed request (each step opens its
/// log lines and code), the payload diff, the guesses being tested and the logs nobody could read.
struct IncidentView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var manager: IncidentManager
    let incidentId: String
    @State private var openSteps: Set<Int> = []
    @State private var highlighted: Int?
    /// Add Clue sheet; prefilled kind/source when opened from a "Missing" box.
    @State private var clueDraft: ClueDraft?

    var body: some View {
        if let i = manager.incident(incidentId) {
            GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header(i)
                        rootCause(i, proxy: proxy)
                        if i.data.rootCause != nil || i.status == .solved { wrapUp(i) }
                        if !i.data.steps.isEmpty { steps(i) }
                        if let d = i.data.payloadDiff, !d.fields.isEmpty { payloadDiff(d) }
                        if !i.data.hypotheses.isEmpty { guesses(i) }
                        ForEach(Array(i.data.missing.enumerated()), id: \.offset) { _, m in missing(i, m) }
                        clues(i)
                    }
                    .padding(16)
                    // Exactly the panel's width, so long lines wrap. Not containerRelativeFrame: its container here was
                    // the whole detail column (chat + panel), which made the content as wide as both.
                    .frame(width: geo.size.width, alignment: .leading)
                }
            }
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "trash").scaledFont(size: 22).foregroundStyle(.secondary)
                Text("This incident was deleted.").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func addClue(_ draft: ClueDraft) {
        guard let c = manager.addClue(incidentId, kind: draft.kind, title: draft.title, source: draft.source, text: draft.text),
              let i = manager.incident(incidentId) else { return }
        app.askOrchestrator(IncidentPrompts.newClue(i, c),
                            display: "New clue for \(i.shortName): \(c.title ?? c.kind.label)")
    }

    // MARK: Wrap-up (labels for KPI, firefighter note)

    private func wrapUp(_ i: Incident) -> some View {
        let scheme = AppModel.incidentScheme
        let labels = scheme.labels(i.data.classification)
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Wrap-up")
            if !scheme.isEmpty {
                Text("Labels for the team's incident KPI. Close Out fills them in and writes a note for next time; click a label to change it.")
                    .scaledFont(size: 11)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(scheme.fields, id: \.name) { f in
                        let value = i.data.classification[f.name]
                        HStack(spacing: 8) {
                            Text(f.displayTitle)
                                .scaledFont(size: 12)
                                .foregroundStyle(.secondary)
                                .frame(width: 150, alignment: .leading)
                            Menu {
                                ForEach(f.values, id: \.self) { v in
                                    Button(f.meaning(v).map { "\($0)  (\(v))" } ?? v) { manager.setLabel(i.id, field: f.name, value: v) }
                                }
                                Divider()
                                Button("Not set") { manager.setLabel(i.id, field: f.name, value: nil) }
                            } label: {
                                Text(value.map { v in f.meaning(v) ?? v } ?? "Not set")
                                    .scaledFont(size: 12, weight: value == nil ? .regular : .medium)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help(value.map { "Jira label: \(f.name)-\($0)" } ?? "Pick a value")
                        }
                    }
                }
                if let n = i.data.classificationNote {
                    Text(n).scaledFont(size: 11).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let path = i.data.notePath {
                HStack(spacing: 6) {
                    Image(systemName: "book.closed").foregroundStyle(.secondary)
                    Text(path).scaledFont(size: 11, design: .monospaced).lineLimit(1).truncationMode(.middle)
                    Button("Open") { app.openNote(path) }.buttonStyle(.link).scaledFont(size: 11)
                }
            }
            HStack(spacing: 8) {
                Button { app.closeOut(i) } label: { Label(i.data.notePath == nil ? "Mark Solved: Fill Labels + Write Note" : "Redo Labels + Note", systemImage: "checkmark.seal") }
                    .disabled(app.session == nil)
                    .help("Mark solved, pick the KPI labels and write a firefighter note so the next one is faster")
                if let key = i.jiraKey, !labels.isEmpty {
                    Button { app.applyLabels(i) } label: { Label("Add Labels to \(key)", systemImage: "tag") }
                        .disabled(app.session == nil)
                        .help(labels.joined(separator: ", "))
                }
            }
        }
    }

    // MARK: Clues from the user

    private func clues(_ i: Incident) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionTitle("Clues you found")
                Spacer()
                Button { clueDraft = ClueDraft() } label: { Label("Add Clue…", systemImage: "plus") }
                    .buttonStyle(.borderless)
                    .help("Paste a query result, a log another team sent, or a note. Claude checks the guesses against it.")
            }
            if i.data.clues.isEmpty {
                Text("Found something yourself (a DB query result, logs another team sent)? Add it here and Claude checks the guesses against it.")
                    .scaledFont(size: 12)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(i.data.clues) { c in
                ClueBox(clue: c) { manager.removeClue(i.id, clueId: c.id) }
            }
        }
        .sheet(item: $clueDraft) { d in
            ClueSheet(draft: d) { done in
                clueDraft = nil
                if let done { addClue(done) }
            }
        }
    }

    // MARK: Header

    private func header(_ i: Incident) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let key = i.jiraKey {
                    Text(key).scaledFont(size: 13, weight: .semibold, design: .monospaced)
                }
                StatusPill(text: i.status == .solved ? "Solved" : "Investigating",
                           color: i.status == .solved ? .green : .orange)
                Spacer(minLength: 8)
                if let url = app.jiraURL(of: i) {
                    Button { NSWorkspace.shared.open(url) } label: { Label("Open in Jira", systemImage: "arrow.up.right.square") }
                        .buttonStyle(.borderless)
                }
                Menu {
                    if i.status == .solved {
                        Button("Reopen") { manager.setStatus(i.id, .investigating) }
                    } else {
                        Button("Mark as Solved") { manager.setStatus(i.id, .solved) }
                    }
                    Button("Remove from List") { app.hideIncident(i) }
                    Button("Delete for Good…") { app.confirmDeleteIncident(i) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            Text(i.title).scaledFont(size: 16, weight: .semibold).textSelection(.enabled)
            let facts = [i.data.source, i.data.correlationId.map { "correlation id \($0)" },
                         "updated " + i.updatedAt.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }
            Text(facts.joined(separator: " · ")).scaledFont(size: 11).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    // MARK: Root cause

    @ViewBuilder
    private func rootCause(_ i: Incident, proxy: ScrollViewProxy) -> some View {
        if let cause = i.data.rootCause {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("ROOT CAUSE" + (i.data.confidence.map { " · \($0)% SURE" } ?? ""))
                        .scaledFont(size: 10, weight: .bold)
                        .foregroundStyle(.secondary)
                    if i.data.reproduced == true {
                        Label("Reproduced by a test", systemImage: "checkmark.seal.fill")
                            .scaledFont(size: 10, weight: .semibold)
                            .foregroundStyle(.green)
                    }
                    Spacer(minLength: 0)
                }
                if let impact = i.data.impact {
                    Label(impact, systemImage: "person.2.fill")
                        .scaledFont(size: 12, weight: .semibold)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Text(cause).scaledFont(size: 14, weight: .medium).textSelection(.enabled)
                if !i.data.chain.isEmpty {
                    ChainView(chain: i.data.chain) { step in
                        openSteps.insert(step)
                        highlighted = step
                        withAnimation { proxy.scrollTo(step, anchor: .top) }
                    }
                }
                HStack(spacing: 8) {
                    Button {
                        app.askOrchestrator(IncidentPrompts.fixIt(i), display: "Fix \(i.shortName) and add a test")
                    } label: { Label("Fix It + Add Test", systemImage: "hammer") }
                    .buttonStyle(.borderedProminent)
                    .disabled(app.session == nil)
                    .help("A work thread writes a test that fails like production, then fixes the code")
                    if let key = i.jiraKey {
                        Button {
                            app.askOrchestrator(IncidentPrompts.postRCA(i), display: "Post the root cause analysis to \(key)")
                        } label: { Label("Post RCA to \(key)", systemImage: "text.bubble") }
                        .disabled(app.session == nil)
                        .help("The orchestrator writes the analysis and adds it as a Jira comment")
                    }
                }
                .padding(.top, 2)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.35)))
        } else {
            HStack(alignment: .top, spacing: 10) {
                if i.status == .investigating { ProgressView().controlSize(.small) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(i.status == .investigating ? "Looking for the root cause…" : "No root cause recorded")
                        .scaledFont(size: 13, weight: .semibold)
                    Text(i.data.hypotheses.isEmpty
                         ? "The orchestrator reads the ticket and starts threads to test the likely causes. What they find shows here."
                         : "Threads are testing the guesses below. Steps, logs and code show here as they find them.")
                        .scaledFont(size: 12)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
        }
    }

    // MARK: Steps

    private func steps(_ i: Incident) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Path of the failed request")
            VStack(spacing: 0) {
                ForEach(i.data.steps) { s in
                    StepRow(app: app, step: s, expanded: openSteps.contains(s.order), highlighted: highlighted == s.order) {
                        if openSteps.contains(s.order) { openSteps.remove(s.order) } else { openSteps.insert(s.order) }
                        highlighted = nil
                    }
                    .id(s.order)
                    if s.id != i.data.steps.last?.id { Divider() }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        }
    }

    // MARK: Payload diff

    private func payloadDiff(_ d: IncidentPayloadDiff) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Failed payload vs last good one")
            if let note = d.note { Text(note).scaledFont(size: 12).foregroundStyle(.secondary).textSelection(.enabled) }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(d.fields.enumerated()), id: \.offset) { n, f in
                    if n > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f.field).scaledFont(size: 12, weight: .semibold, design: .monospaced)
                        diffLine(d.goodLabel ?? "Last good", f.good, color: .secondary, bold: false)
                        diffLine(d.badLabel ?? "Failed", f.bad, color: f.key == true ? .red : .primary, bold: f.key == true)
                        if let n = f.note { Text(n).scaledFont(size: 11).foregroundStyle(.secondary) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        }
    }

    private func diffLine(_ label: String, _ value: String?, color: Color, bold: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).scaledFont(size: 10, weight: .semibold).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            Text(value ?? "—")
                .scaledFont(size: 12, weight: bold ? .semibold : .regular, design: .monospaced)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Guesses

    private func guesses(_ i: Incident) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Guesses being tested")
            VStack(spacing: 0) {
                ForEach(i.data.hypotheses) { h in
                    GuessRow(app: app, guess: h)
                    if h.id != i.data.hypotheses.last?.id { Divider() }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        }
    }

    // MARK: Missing logs

    private func missing(_ i: Incident, _ m: IncidentMissing) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Missing: \(m.source)", systemImage: "eye.slash")
                .scaledFont(size: 13, weight: .semibold)
                .foregroundStyle(.orange)
            if let why = m.why { Text(why).scaledFont(size: 12).textSelection(.enabled) }
            if let r = m.request {
                Text(r)
                    .scaledFont(size: 11, design: .monospaced)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
            }
            HStack(spacing: 8) {
                Button {
                    app.askOrchestrator(IncidentPrompts.draftRequest(i, m), display: "Draft a log request to the \(m.source) team")
                } label: { Label("Draft a Request", systemImage: "envelope") }
                .disabled(app.session == nil)
                .help("Claude writes a message in English for the \(m.source) team, ready to copy")
                Button {
                    clueDraft = ClueDraft(kind: .reply, source: m.source)
                } label: { Label("Add Their Reply…", systemImage: "tray.and.arrow.down") }
                .disabled(app.session == nil)
                .help("Paste what the \(m.source) team sent back; Claude checks the guesses against it")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 3])))
    }
}

// MARK: - Pieces

struct ClueDraft: Identifiable {
    let id = UUID()
    var kind: IncidentClueKind = .query
    var title = ""
    var source = ""
    var text = ""
}

/// Add Clue: kind, a short title, where it came from, and the pasted text.
private struct ClueSheet: View {
    @State var draft: ClueDraft
    let done: (ClueDraft?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a Clue").scaledFont(size: 15, weight: .semibold)
            Picker("Kind", selection: $draft.kind) {
                ForEach(IncidentClueKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            TextField("Title", text: $draft.title, prompt: Text("e.g. form_instance rows for the 3 forms"))
            TextField("From", text: $draft.source, prompt: Text("e.g. prod DB, SCT team"))
            Text("Paste it here").scaledFont(size: 11).foregroundStyle(.secondary)
            TextEditor(text: $draft.text)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            Text("Saved with the incident and sent to the orchestrator. Mask personal data first.")
                .scaledFont(size: 10)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Add and Send to Claude") { done(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}

private struct ClueBox: View {
    let clue: IncidentClue
    let remove: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: clue.kind == .query ? "cylinder.split.1x2" : clue.kind == .note ? "note.text" : "doc.text")
                    .foregroundStyle(.secondary)
                Text(([clue.title ?? clue.kind.label] + [clue.source.map { "from \($0)" }].compactMap { $0 }).joined(separator: " · "))
                    .scaledFont(size: 12, weight: .medium)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(clue.addedAt.formatted(date: .omitted, time: .shortened)).scaledFont(size: 10).foregroundStyle(.secondary)
                Menu {
                    Button(expanded ? "Show Less" : "Show All") { expanded.toggle() }
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(clue.text, forType: .string)
                    }
                    Button("Remove") { remove() }
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(expanded ? clue.text : clue.text.split(separator: "\n", omittingEmptySubsequences: false).prefix(6).joined(separator: "\n"))
                    .scaledFont(size: 11, design: .monospaced)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
    }
}

extension IncidentStepStatus {
    var color: Color {
        switch self {
        case .ok: return .green
        case .failed: return .red
        case .notFound: return .orange
        case .warning: return .yellow
        case .skipped, .unknown: return .secondary
        }
    }

    var icon: String {
        switch self {
        case .ok: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .notFound: return "questionmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .skipped: return "minus.circle"
        case .unknown: return "circle.dotted"
        }
    }

    var label: String {
        switch self {
        case .ok: return "ok"
        case .failed: return "failed"
        case .notFound: return "not found"
        case .warning: return "warning"
        case .skipped: return "skipped"
        case .unknown: return "not checked"
        }
    }
}

/// "What led to what": chips joined by arrows; a chip backed by a step opens it.
private struct ChainView: View {
    let chain: [IncidentChainLink]
    let open: (Int) -> Void

    private static func icon(_ kind: String) -> String {
        switch kind.lowercased() {
        case "commit": return "arrow.triangle.branch"
        case "code": return "chevron.left.forwardslash.chevron.right"
        case "config", "mapping": return "slider.horizontal.3"
        case "payload", "data": return "shippingbox"
        case "log": return "doc.text.magnifyingglass"
        case "reply", "response", "error": return "exclamationmark.bubble"
        case "hook", "call": return "bolt.horizontal"
        case "ticket": return "ticket"
        default: return "circle.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(chain.enumerated()), id: \.offset) { n, link in
                if n > 0 {
                    Image(systemName: "arrow.down").scaledFont(size: 9).foregroundStyle(.secondary).padding(.leading, 12)
                }
                row(link)
            }
        }
    }

    @ViewBuilder
    private func row(_ link: IncidentChainLink) -> some View {
        let content = HStack(alignment: .top, spacing: 8) {
            Image(systemName: Self.icon(link.kind)).scaledFont(size: 11).foregroundStyle(.secondary).frame(width: 16)
            Text(link.kind.uppercased())
                .scaledFont(size: 9, weight: .bold)
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
                .padding(.top, 2)
            Text(link.text)
                .scaledFont(size: 12)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if link.step != nil {
                Image(systemName: "chevron.right").scaledFont(size: 9, weight: .semibold).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
        if let step = link.step {
            // Tap gesture, not Button: on macOS a button's label does not wrap, so a long link widened the panel.
            content
                .contentShape(Rectangle())
                .onTapGesture { open(step) }
                .accessibilityAddTraits(.isButton)
                .help("Show step \(step)")
        } else {
            content
        }
    }
}

private struct StepRow: View {
    @ObservedObject var app: AppModel
    let step: IncidentStep
    let expanded: Bool
    let highlighted: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Tap gesture, not Button: a macOS button's label does not wrap (long titles widened the panel).
            HStack(alignment: .top, spacing: 8) {
                    Image(systemName: step.status.icon).foregroundStyle(step.status.color).scaledFont(size: 13)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("\(step.order). \(step.title)").scaledFont(size: 13, weight: .medium)
                            Spacer(minLength: 4)
                            if let t = step.time { Text(t).scaledFont(size: 11, design: .monospaced).foregroundStyle(.secondary) }
                        }
                        HStack(spacing: 6) {
                            Text(step.status.label).scaledFont(size: 11, weight: .semibold).foregroundStyle(step.status.color)
                            if let r = step.result { Text(r).scaledFont(size: 11).foregroundStyle(.secondary).lineLimit(expanded ? nil : 1) }
                        }
                    }
                    if !step.attachments.isEmpty || step.detail != nil {
                        Image(systemName: "chevron.right")
                            .scaledFont(size: 10, weight: .semibold)
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
                .accessibilityAddTraits(.isButton)
            if expanded {
                if let d = step.detail { Text(d).scaledFont(size: 12).textSelection(.enabled).padding(.leading, 22) }
                ForEach(Array(step.attachments.enumerated()), id: \.offset) { _, a in
                    AttachmentBox(app: app, attachment: a).padding(.leading, 22)
                }
            }
        }
        .padding(10)
        .background(highlighted ? Color.accentColor.opacity(0.1) : Color.clear)
    }
}

/// Log lines, code or a commit that backs a step, with links to open it.
private struct AttachmentBox: View {
    @ObservedObject var app: AppModel
    let attachment: IncidentAttachment

    private var title: String {
        var parts: [String] = [attachment.kind.uppercased()]
        if let s = attachment.source { parts.append(s) }
        if let f = attachment.file { parts.append(attachment.line.map { "\(f):\($0)" } ?? f) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).scaledFont(size: 10, weight: .semibold).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                if let u = attachment.url.flatMap(URL.init(string:)) {
                    Button("Open Link") { NSWorkspace.shared.open(u) }.buttonStyle(.link).scaledFont(size: 11)
                }
                if let f = attachment.file {
                    Button("Open in Editor") { app.openCodeAt(file: f, line: attachment.line) }
                        .buttonStyle(.link)
                        .scaledFont(size: 11)
                }
            }
            if !attachment.lines.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(attachment.lines.joined(separator: "\n"))
                        .scaledFont(size: 11, design: .monospaced)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let n = attachment.note { Text(n).scaledFont(size: 11).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }
}

private struct GuessRow: View {
    @ObservedObject var app: AppModel
    let guess: IncidentHypothesis

    private var color: Color {
        switch guess.status {
        case .confirmed: return .green
        case .leading: return .accentColor
        case .needsData: return .orange
        case .ruledOut: return .secondary
        case .testing: return .blue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("Guess \(guess.label)").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
                Text(guess.title)
                    .strikethrough(guess.status == .ruledOut)
                    .scaledFont(size: 13, weight: .medium)
                    .foregroundStyle(guess.status == .ruledOut ? .secondary : .primary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                StatusPill(text: guess.status.label, color: color)
            }
            HStack(spacing: 8) {
                ProgressView(value: Double(guess.confidence), total: 100)
                    .tint(color)
                    .frame(maxWidth: 160)
                Text("\(guess.confidence)%").scaledFont(size: 11, design: .monospaced).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let tid = guess.threadId, app.threadManager?.thread(tid) != nil {
                    Button("Open Thread") { app.openThread(tid) }.buttonStyle(.link).scaledFont(size: 11)
                }
            }
            if let n = guess.note { Text(n).scaledFont(size: 12).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(10)
    }
}
