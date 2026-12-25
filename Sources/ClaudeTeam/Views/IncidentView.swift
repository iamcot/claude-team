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
    /// Step shown under the path diagram; nil = the first failed one.
    @State private var selectedStep: Int?
    @State private var showDetails = false
    @State private var editLabels = false
    /// Steps on a time axis instead of the path diagram.
    @State private var showTimeline = false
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
                        if !i.data.steps.isEmpty { steps(i, width: geo.size.width - 36).id("path") }
                        if !i.data.hypotheses.isEmpty { guesses(i) }
                        if let d = i.data.payloadDiff, !d.fields.isEmpty { payloadDiff(d) }
                        ForEach(Array(i.data.missing.enumerated()), id: \.offset) { _, m in missing(i, m) }
                        clues(i, proxy: proxy)
                        if i.data.rootCause != nil || i.status == .solved { wrapUp(i) }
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
                .help("Labels for the team's incident KPI and a note for next time. Close Out fills them in.")
            if !scheme.isEmpty {
                let picked = scheme.fields.compactMap { f in i.data.classification[f.name].map { f.meaning($0) ?? $0 } }
                if !editLabels && !picked.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "tag").foregroundStyle(.secondary)
                        Text(picked.joined(separator: " · "))
                            .scaledFont(size: 12)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(labels.joined(separator: ", "))
                        Button("Edit") { editLabels = true }.buttonStyle(.link).scaledFont(size: 11)
                    }
                } else {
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
                    if !picked.isEmpty { Button("Done") { editLabels = false }.buttonStyle(.link).scaledFont(size: 11) }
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

    private func clues(_ i: Incident, proxy: ScrollViewProxy) -> some View {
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
                ClueBox(clue: c, steps: i.data.steps, onPath: i.data.steps.first { $0.clueId == c.id }?.order,
                        addToPath: { after in selectedStep = manager.addClueToPath(i.id, clueId: c.id, after: after) },
                        show: { selectedStep = $0; proxy.scrollTo("path", anchor: .top) }) {
                    manager.removeClue(i.id, clueId: c.id)
                }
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

    /// One short sentence: the headline the threads wrote, else the first sentence of the root cause.
    /// Headline and the text under it. Without a `headline` from Claude: the first sentence of the root cause, and the
    /// rest of it below (not the same sentence twice). An "..." inside a shortened id is not the end of a sentence.
    static func headline(_ d: IncidentData) -> (head: String, rest: String?)? {
        guard let r = d.rootCause else { return nil }
        if let h = d.headline { return (h, r) }
        var from = r.startIndex
        while let range = r.range(of: ". ", range: from..<r.endIndex) {
            let before = range.lowerBound > r.startIndex ? r[r.index(before: range.lowerBound)] : " "
            if before != ".", r.distance(from: r.startIndex, to: range.lowerBound) >= 20 {
                let rest = r[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                return (String(r[..<range.lowerBound]) + ".", rest.isEmpty ? nil : rest)
            }
            from = range.upperBound
        }
        return (r, nil)
    }

    @ViewBuilder
    private func rootCause(_ i: Incident, proxy: ScrollViewProxy) -> some View {
        if let cause = i.data.rootCause {
            let parts = Self.headline(i.data) ?? (head: cause, rest: nil)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("ROOT CAUSE").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
                    if let c = i.data.confidence {
                        StatusPill(text: "\(c)% sure", color: c >= 80 ? .green : c >= 50 ? .orange : .secondary)
                    }
                    if i.data.reproduced == true { StatusPill(text: "reproduced by a test", color: .green) }
                    Spacer(minLength: 0)
                }
                SelectableText(text: parts.head, font: .systemFont(ofSize: 16, weight: .semibold), fillWidth: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let impact = i.data.impact {
                    Label(impact, systemImage: "person.2.fill")
                        .scaledFont(size: 12, weight: .medium)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(impact)
                }
                // The explanation always shows (the user wants it at a glance); only the evidence chain folds.
                if let rest = parts.rest {
                    SelectableText(text: rest, font: .systemFont(ofSize: 13), markdown: true, fillWidth: true, color: .secondaryLabelColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !i.data.chain.isEmpty {
                    if showDetails {
                        ChainView(chain: i.data.chain) { step in
                            selectedStep = step
                            withAnimation { proxy.scrollTo("path", anchor: .top) }
                        }
                    }
                    Button { withAnimation(.easeInOut(duration: 0.15)) { showDetails.toggle() } } label: {
                        Label(showDetails ? "Less" : "Why we think so", systemImage: showDetails ? "chevron.up" : "chevron.down")
                            .scaledFont(size: 11)
                    }
                    .buttonStyle(.borderless)
                }
                if !i.data.checks.isEmpty { ChecksList(checks: i.data.checks) }
                FlowLayout(spacing: 8) {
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
                        .help("The orchestrator writes the analysis in English and adds it as a Jira comment")
                    }
                    Button {
                        app.askOrchestrator(IncidentPrompts.challenge(i), display: "Challenge the root cause of \(i.shortName)")
                    } label: { Label(i.data.checks.isEmpty ? "Challenge It" : "Challenge Again", systemImage: "questionmark.diamond") }
                    .disabled(app.session == nil)
                    .help("A thread tries to prove this root cause wrong before you post it")
                }
                let unsettled = i.data.checks.filter { $0.verdict != .holds }.count
                if unsettled > 0 {
                    Text(unsettled == 1 ? "1 check does not fit or is still open. The RCA will say so."
                                        : "\(unsettled) checks do not fit or are still open. The RCA will say so.")
                        .scaledFont(size: 11)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                         ? "Threads are starting to test the likely causes."
                         : "Threads are testing the guesses below.")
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

    /// The step shown: the one picked, else the first that failed (then not found, warning), else the first.
    private func shownStep(_ steps: [IncidentStep]) -> IncidentStep? {
        if let n = selectedStep, let s = steps.first(where: { $0.order == n }) { return s }
        for st in [IncidentStepStatus.failed, .notFound, .warning] {
            if let s = steps.first(where: { $0.status == st }) { return s }
        }
        return steps.first
    }

    /// "Remove from Path" only for steps from outside (a clue on the path).
    private func removeAction(_ i: Incident, _ s: IncidentStep) -> (() -> Void)? {
        guard s.isExternal else { return nil }
        let id = i.id, order = s.order
        return {
            manager.removeStep(id, order: order)
            selectedStep = nil
        }
    }

    /// "Get Raw Log": Claude searches the logs of this step again and saves the original documents.
    private func rawAction(_ i: Incident, _ s: IncidentStep) -> (() -> Void)? {
        guard app.session != nil else { return nil }
        let prompt = IncidentPrompts.rawLogs(i, step: s)
        let display = "Get the raw logs of step \(s.order) of \(i.shortName)"
        return { app.askOrchestrator(prompt, display: display) }
    }

    /// "Compare with a Good Request": Claude lines this step's logs up with those of a request that worked.
    private func compareAction(_ i: Incident, _ s: IncidentStep) -> (() -> Void)? {
        guard app.session != nil, s.compare == nil, s.status == .failed || s.status == .warning else { return nil }
        let prompt = IncidentPrompts.compareLogs(i, step: s)
        let display = "Compare step \(s.order) of \(i.shortName) with a good request"
        return { app.askOrchestrator(prompt, display: display) }
    }

    private func steps(_ i: Incident, width: CGFloat) -> some View {
        let all = i.data.steps
        let shown = shownStep(all)
        let bars = IncidentTimeline.bars(all)
        let canTimeline = bars.count >= 2 || all.contains { $0.toggle != nil } && all.count >= 2
        let timeline = showTimeline && canTimeline
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionTitle("Path of the failed request")
                Spacer(minLength: 4)
                if canTimeline {
                    Picker("", selection: $showTimeline) {
                        Text("Path").tag(false)
                        Text("Timeline").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .fixedSize()
                    .help("Timeline: each step on one time axis, from its first to its last log line")
                }
            }
            if timeline {
                TimelineMap(steps: all, bars: bars, selected: shown?.order, width: width) { selectedStep = $0 }
            } else {
                PathMap(steps: all, selected: shown?.order, width: width) { selectedStep = $0 }
            }
            if let s = shown {
                StepDetail(app: app, step: s, clue: s.clueId.flatMap { cid in i.data.clues.first { $0.id == cid } },
                           removeFromPath: removeAction(i, s),
                           askRaw: rawAction(i, s),
                           askCompare: compareAction(i, s),
                           previous: all.last(where: { $0.order < s.order })?.order,
                           next: all.first(where: { $0.order > s.order })?.order) { selectedStep = $0 }
                    .id(s.order)
            }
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
            TextField("From", text: $draft.source, prompt: Text("e.g. prod DB, Billing team"))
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
    let steps: [IncidentStep]
    /// Order of the path step made from this clue.
    let onPath: Int?
    /// Puts the clue on the path after the given step (0 = first).
    let addToPath: (Int) -> Void
    let show: (Int) -> Void
    let remove: () -> Void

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
                if let n = onPath {
                    Button { show(n) } label: { Label("Step \(n)", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                        .buttonStyle(.borderless)
                        .scaledFont(size: 11)
                        .help("This clue is on the path. Click to see it there.")
                } else {
                    Menu {
                        Button("At the start") { addToPath(0) }
                        ForEach(steps) { s in Button("After \(s.order). \(s.label ?? s.title)") { addToPath(s.order) } }
                    } label: { Text("Add to Path").scaledFont(size: 11) }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Show this clue as a step of the path (for a key fact, e.g. the other team confirms what happened).")
                }
                Menu {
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
            // The whole clue, wrapped: no sideways scrolling, no hidden lines.
            SelectableText(text: clue.text, font: .monospacedSystemFont(ofSize: 11, weight: .regular), fillWidth: true)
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

/// Path of the failed request as nodes joined by arrows (status colour, number, 1-3 words); a node shows its step
/// below. When the steps don't fit one line the path wraps like a snake: → on one row, ↓, ← on the next. No scrolling.
/// Steps from another team (a clue on the path) have a dashed ring and the team's name.
private struct PathMap: View {
    let steps: [IncidentStep]
    let selected: Int?
    let width: CGFloat
    let select: (Int) -> Void

    private static let nodeWidth: CGFloat = 78
    private static let arrowWidth: CGFloat = 22

    private static func label(_ s: IncidentStep) -> String {
        if let l = s.label { return l }
        let words = s.title.split(separator: " ")
        return words.count <= 4 ? s.title : words.prefix(4).joined(separator: " ") + "…"
    }

    private var perRow: Int {
        max(2, Int((width + Self.arrowWidth) / (Self.nodeWidth + Self.arrowWidth)))
    }

    private var rows: [[IncidentStep]] {
        stride(from: 0, to: steps.count, by: perRow).map { Array(steps[$0..<min($0 + perRow, steps.count)]) }
    }

    var body: some View {
        let n = min(perRow, steps.count)
        let total = CGFloat(n) * Self.nodeWidth + CGFloat(max(0, n - 1)) * Self.arrowWidth
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                if r > 0 {
                    // Down arrow under the last node of the row above: right end after a → row, left end after a ← row.
                    Image(systemName: "arrow.down")
                        .scaledFont(size: 11, weight: .semibold)
                        .foregroundStyle(.tertiary)
                        .frame(width: Self.nodeWidth, height: 18)
                        .frame(width: total, alignment: r % 2 == 1 ? .trailing : .leading)
                }
                let back = r % 2 == 1
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array((back ? row.reversed() : row).enumerated()), id: \.element.order) { k, s in
                        if k > 0 {
                            Image(systemName: back ? "arrow.left" : "arrow.right")
                                .scaledFont(size: 11, weight: .semibold)
                                .foregroundStyle(.tertiary)
                                .frame(width: Self.arrowWidth, height: 34)
                        }
                        node(s)
                    }
                }
                .frame(width: total, alignment: back ? .trailing : .leading)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func node(_ s: IncidentStep) -> some View {
        let on = s.order == selected
        let color = s.status.color
        return VStack(spacing: 4) {
            ZStack {
                if s.toggle != nil {
                    // A feature toggle / config switch: a rounded square with a switch icon, not a round step.
                    RoundedRectangle(cornerRadius: 9).fill(Color.purple.opacity(on ? 0.3 : 0.14))
                    RoundedRectangle(cornerRadius: 9).stroke(Color.purple, lineWidth: on ? 2.5 : 1.2)
                    Image(systemName: "switch.2").scaledFont(size: 14).foregroundStyle(Color.purple)
                } else {
                    Circle().fill(color.opacity(on ? 0.3 : 0.14))
                    if s.isExternal {
                        Circle().stroke(color, style: StrokeStyle(lineWidth: on ? 2.5 : 1.5, dash: [4, 3]))
                    } else {
                        Circle().stroke(color, lineWidth: on ? 2.5 : 1.2)
                    }
                }
                if s.toggle != nil {
                    EmptyView()
                } else if s.status == .ok || s.status == .unknown || s.status == .skipped {
                    Text("\(s.order)").scaledFont(size: 12, weight: .semibold).foregroundStyle(color)
                } else {
                    Image(systemName: s.status.icon).scaledFont(size: 14).foregroundStyle(color)
                }
            }
            .frame(width: 34, height: 34)
            Text(Self.label(s))
                .scaledFont(size: 10, weight: on ? .semibold : .regular)
                .foregroundStyle(on ? .primary : .secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(width: Self.nodeWidth)
            if let t = s.toggle {
                Text(t.badge)
                    .scaledFont(size: 9, weight: .bold)
                    .foregroundStyle(t.isOn == false ? Color.orange : t.isOn == true ? Color.green : Color.purple)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 3).fill((t.isOn == false ? Color.orange : t.isOn == true ? Color.green : Color.purple).opacity(0.16)))
                    .frame(maxWidth: Self.nodeWidth)
            } else if let team = s.team {
                Text(team)
                    .scaledFont(size: 9, weight: .bold)
                    .foregroundStyle(Color.purple)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.purple.opacity(0.16)))
                    .frame(maxWidth: Self.nodeWidth)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { select(s.order) }
        .accessibilityAddTraits(.isButton)
        .help("\(s.order). \(s.title) (\(s.status.label))\(s.team.map { " · from \($0)" } ?? "")")
    }
}

/// The selected step: title, result, a short detail and its evidence (formatted logs, highlighted code).
private struct StepDetail: View {
    @ObservedObject var app: AppModel
    let step: IncidentStep
    /// The clue this step was made from (another team's reply): shown word for word.
    var clue: IncidentClue?
    /// "Remove from path" for a step from outside (the clue stays).
    var removeFromPath: (() -> Void)?
    /// "Get Raw Log" on log evidence saved without the original documents.
    var askRaw: (() -> Void)? = nil
    /// "Compare with a Good Request" on a failed step not compared yet.
    var askCompare: (() -> Void)? = nil
    let previous: Int?
    let next: Int?
    let go: (Int) -> Void
    @State private var moreClue = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: step.status.icon).foregroundStyle(step.status.color).scaledFont(size: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(step.order). \(step.title)")
                        .scaledFont(size: 13, weight: .semibold)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(step.status.label).scaledFont(size: 11, weight: .semibold).foregroundStyle(step.status.color)
                        if let r = step.result { Text(r).scaledFont(size: 11).foregroundStyle(.secondary).lineLimit(1) }
                        if let t = step.time { Text(t).scaledFont(size: 10, design: .monospaced).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    Button { if let p = previous { go(p) } } label: { Image(systemName: "chevron.left") }
                        .disabled(previous == nil).help("Previous step")
                    Button { if let n = next { go(n) } } label: { Image(systemName: "chevron.right") }
                        .disabled(next == nil).help("Next step")
                }
                .buttonStyle(.borderless)
            }
            if let d = step.detail {
                VStack(alignment: .leading, spacing: 2) {
                    // Always the whole text: a clamped text cannot be selected and copied.
                    SelectableText(text: d, font: .systemFont(ofSize: 12), markdown: true, fillWidth: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let t = step.toggle { toggleCard(t) }
            if let c = clue { quote(c) } else if step.clueId != nil, let r = removeFromPath {
                HStack {
                    Text("The clue of this step was removed.").scaledFont(size: 11).foregroundStyle(.secondary)
                    Button("Remove from Path", action: r).buttonStyle(.link).scaledFont(size: 11)
                }
            }
            if let c = step.compare {
                LogCompareBox(compare: c)
            } else if let ask = askCompare {
                HStack(spacing: 6) {
                    Text("Not compared with a good request yet.").scaledFont(size: 10).foregroundStyle(.secondary)
                    Button("Compare with a Good Request", action: ask)
                        .buttonStyle(.link)
                        .scaledFont(size: 10)
                        .help("Claude finds a request of the same kind that worked and shows where the two part")
                }
            }
            ForEach(Array(step.attachments.enumerated()), id: \.offset) { _, a in
                AttachmentBox(app: app, attachment: a, askRaw: askRaw)
            }
            if clue == nil, step.clueId == nil, let r = removeFromPath {
                Button("Remove from Path", action: r).buttonStyle(.link).scaledFont(size: 11)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(step.status.color.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
    }
}

extension StepDetail {
    /// A feature toggle / config switch: what changed, where and by which commit.
    fileprivate func toggleCard(_ t: IncidentToggle) -> some View {
        let change = [t.previous, t.value].compactMap { $0 }.joined(separator: " → ")
        var lines: [String] = []
        if let s = t.scope { lines.append("Where: \(s)") }
        if let r = t.repo { lines.append("Repository: \(r)" + (t.commit.map { " @ \($0)" } ?? "")) }
        else if let c = t.commit { lines.append("Commit: \(c)") }
        if let a = t.author { lines.append("By: \(a)") }
        if let at = step.startedAt { lines.append("At: \(at)") }
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "switch.2").foregroundStyle(Color.purple).scaledFont(size: 13)
            VStack(alignment: .leading, spacing: 2) {
                SelectableText(text: t.name + (change.isEmpty ? "" : "  " + change), font: .monospacedSystemFont(ofSize: 12, weight: .semibold), fillWidth: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !lines.isEmpty {
                    SelectableText(text: lines.joined(separator: "\n"), font: .systemFont(ofSize: 11), fillWidth: true, color: .secondaryLabelColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.purple.opacity(0.09)))
    }

    /// Another team's reply, word for word, with who sent it and when.
    fileprivate func quote(_ c: IncidentClue) -> some View {
        let lines = c.text.split(separator: "\n", omittingEmptySubsequences: false)
        return HStack(spacing: 0) {
            Rectangle().fill(Color.purple).frame(width: 3)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left").foregroundStyle(.secondary)
                    Text(([c.source ?? c.kind.label, c.addedAt.formatted(date: .abbreviated, time: .shortened)]).joined(separator: " · "))
                        .scaledFont(size: 10, weight: .semibold)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(c.text, forType: .string)
                    }
                    .buttonStyle(.link)
                    if let r = removeFromPath {
                        Button("Remove from Path", action: r).buttonStyle(.link).help("Take it off the path. The clue stays in Clues.")
                    }
                }
                .scaledFont(size: 11)
                Text(moreClue ? c.text : lines.prefix(8).joined(separator: "\n"))
                    .scaledFont(size: 12)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if lines.count > 8 {
                    Button(moreClue ? "Less" : "Show all (\(lines.count) lines)") { moreClue.toggle() }
                        .buttonStyle(.link).scaledFont(size: 11)
                }
            }
            .padding(8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.purple.opacity(0.07)))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

/// Log lines, code or a note that backs a step, with links to open it.
private struct AttachmentBox: View {
    @ObservedObject var app: AppModel
    let attachment: IncidentAttachment
    /// Asks Claude to fetch the original log documents again (log evidence saved without them).
    var askRaw: (() -> Void)? = nil
    @State private var showRaw = false
    @State private var copied: String?

    private var isCode: Bool { attachment.kind == "code" || (attachment.file != nil && attachment.kind != "log") }
    private var isLog: Bool { !isCode && (attachment.kind == "log" || attachment.kind == "search") }
    private var raw: [String] { attachment.raw ?? [] }

    private var icon: String {
        isCode ? "chevron.left.forwardslash.chevron.right" : attachment.kind == "log" ? "doc.text.magnifyingglass" : "note.text"
    }

    private var title: String {
        var parts: [String] = []
        if let f = attachment.file { parts.append(((f as NSString).lastPathComponent) + (attachment.line.map { ":\($0)" } ?? "")) }
        if let s = attachment.source { parts.append(s) }
        return parts.isEmpty ? attachment.kind.capitalized : parts.joined(separator: " · ")
    }

    private func copy(_ text: String, _ what: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = what
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if copied == what { copied = nil } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).scaledFont(size: 10).foregroundStyle(.secondary)
                Text(title).scaledFont(size: 10, weight: .semibold).foregroundStyle(.secondary).lineLimit(1)
                    .help(attachment.file ?? attachment.source ?? "")
                Spacer(minLength: 4)
                if copied != nil {
                    Text("Copied").scaledFont(size: 10).foregroundStyle(.green)
                }
                if !raw.isEmpty {
                    Picker("", selection: $showRaw) {
                        Text("Formatted").tag(false)
                        Text("Raw").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .fixedSize()
                    .help("Raw: the log documents as the log search returned them, every field")
                    Button { copy(raw.joined(separator: "\n"), "raw") } label: { Label("Copy Raw", systemImage: "doc.on.doc") }
                        .buttonStyle(.borderless)
                        .scaledFont(size: 11)
                        .help("Copy the original log documents (to send to another team)")
                } else if !attachment.lines.isEmpty {
                    Button { copy(attachment.lines.joined(separator: "\n"), "lines") } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).help("Copy")
                }
                if let u = attachment.url.flatMap(URL.init(string:)) {
                    Button("Open Link") { NSWorkspace.shared.open(u) }.buttonStyle(.link).scaledFont(size: 11)
                }
                if let f = attachment.file {
                    Button("Open in Editor") { app.openCodeAt(file: f, line: attachment.line) }
                        .buttonStyle(.link)
                        .scaledFont(size: 11)
                }
            }
            if let ids = attachment.ids, !ids.isEmpty {
                // Ids to quote to another team: click one to copy it.
                FlowLayout(spacing: 4) {
                    ForEach(LogIds.sorted(ids), id: \.key) { id in
                        HStack(spacing: 4) {
                            Text(id.key).scaledFont(size: 9, weight: .bold).foregroundStyle(.secondary)
                            Text(id.value).scaledFont(size: 10, design: .monospaced).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "doc.on.doc").scaledFont(size: 8).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                        .frame(maxWidth: 320, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentShape(Capsule())
                        .onTapGesture { copy(id.value, id.key) }
                        .help("Copy \(id.key): \(id.value)")
                    }
                }
            }
            if showRaw && !raw.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(raw.enumerated()), id: \.offset) { _, r in
                        Text(r)
                            .scaledFont(size: 11, design: .monospaced)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.18)))
            } else if !attachment.lines.isEmpty {
                if isCode {
                    CodeLines(lines: attachment.lines, file: attachment.file, startLine: attachment.startLine, mark: attachment.line)
                } else {
                    LogLines(lines: attachment.lines)
                }
            }
            if isLog && raw.isEmpty {
                HStack(spacing: 6) {
                    Text("Raw log not saved for this evidence.").scaledFont(size: 10).foregroundStyle(.secondary)
                    if let askRaw {
                        Button("Get Raw Log", action: askRaw)
                            .buttonStyle(.link)
                            .scaledFont(size: 10)
                            .help("Claude searches the logs again and saves the original documents with their ids")
                    }
                }
            }
            if let n = attachment.note {
                SelectableText(text: n, font: .systemFont(ofSize: 11), markdown: true, fillWidth: true, color: .secondaryLabelColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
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
            if let n = guess.note {
                SelectableText(text: n, font: .systemFont(ofSize: 12), markdown: true, fillWidth: true, color: .secondaryLabelColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
    }
}
