import SwiftUI
import ClaudeTeamCore

/// Checks tab of a work thread: what the review, the mutation test and the ticket tests found, in one place, laid out
/// like the Incident tab (section titles on one background, the verdict in a tinted box). A bar that stays at the top
/// steps through the proven problems (‹ ›, or J and K), filters by verdict and jumps to each section; the evidence of
/// the selected finding opens under its line of code.
struct ChecksView: View {
    let thread: ChatThread
    @ObservedObject var manager: ThreadManager
    @ObservedObject var app: AppModel

    @State private var selected: String?
    @State private var shown: Set<IncidentCheckVerdict> = [.broken, .open]
    /// Text of the marked lines, "<file>:<line>" → the line, read from disk when the tab opens.
    @State private var lineText: [String: String] = [:]
    @State private var sent: Set<String> = []
    @State private var note: String?
    @FocusState private var focused: Bool

    private var board: CheckBoard {
        CheckBoard(reviews: manager.checks(for: thread.id), root: thread.worktreePath ?? manager.project.folder,
                   otherRoots: [manager.project.folder])
    }

    var body: some View {
        let b = board
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                navBar(b, proxy: proxy)
                Divider()
                GeometryReader { geo in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            verdict(b)
                            if !b.files.isEmpty || !b.loose.isEmpty { whereSection(b, proxy: proxy).id(Part.diff) }
                            if b.review(.ticket) != nil { ticketSection(b, proxy: proxy).id(Part.ticket) }
                            if b.review(.mutation) != nil { mutantSection(b, proxy: proxy).id(Part.mutants) }
                            if b.review(.review) != nil { criteriaSection(b, proxy: proxy).id(Part.criteria) }
                        }
                        .padding(16)
                        .frame(width: geo.size.width, alignment: .leading)
                    }
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(characters: CharacterSet(charactersIn: "jk")) { press in
                step(b, press.characters == "j" ? 1 : -1, proxy: proxy)
                return .handled
            }
            .onAppear {
                focused = true
                if selected == nil { selected = b.problems.first?.id }
            }
            .task(id: lineKeys(b)) { loadLines(b) }
        }
        .alert("Check not started", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(note ?? "") }
    }

    private enum Part: Hashable { case diff, ticket, mutants, criteria }

    // MARK: Navigation

    private func navBar(_ b: CheckBoard, proxy: ScrollViewProxy) -> some View {
        let problems = b.problems
        let index = problems.firstIndex { $0.id == selected }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { step(b, -1, proxy: proxy) } label: { Image(systemName: "chevron.left") }
                    .disabled(problems.isEmpty)
                    .help("Previous problem (K)")
                VStack(alignment: .leading, spacing: 1) {
                    Text(problems.isEmpty ? "No proven problems"
                         : index.map { "Problem \($0 + 1) of \(problems.count)" } ?? "\(problems.count) proven problems")
                        .scaledFont(size: 12, weight: .semibold)
                    if let f = b.findings.first(where: { $0.id == selected }) {
                        Text(f.check.claim).scaledFont(size: 11).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { step(b, 1, proxy: proxy) } label: { Image(systemName: "chevron.right") }
                    .disabled(problems.isEmpty)
                    .help("Next problem (J)")
            }
            HStack(spacing: 4) {
                filterChip(.broken, b.problems.count, "proven")
                filterChip(.open, b.open.count, "open")
                filterChip(.holds, b.holds.count, "hold")
                Spacer(minLength: 6)
                if !b.files.isEmpty || !b.loose.isEmpty { jump("Diff", .diff, proxy) }
                if b.review(.ticket) != nil { jump("Ticket", .ticket, proxy) }
                if b.review(.mutation) != nil { jump("Mutants", .mutants, proxy) }
                if b.review(.review) != nil { jump("Criteria", .criteria, proxy) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func filterChip(_ v: IncidentCheckVerdict, _ count: Int, _ word: String) -> some View {
        let on = shown.contains(v)
        let mark = v == .broken ? "✗" : v == .open ? "?" : "✓"
        return Button {
            if on { shown.remove(v) } else { shown.insert(v) }
        } label: {
            Text("\(mark) \(count) \(word)")
                .scaledFont(size: 11, weight: .semibold)
                .foregroundStyle(on ? v.color : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(on ? v.color.opacity(0.15) : Color.secondary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .help(on ? "Hide \(word) findings" : "Show \(word) findings")
    }

    private func jump(_ title: String, _ s: Part, _ proxy: ScrollViewProxy) -> some View {
        Button(title) { withAnimation { proxy.scrollTo(s, anchor: .top) } }
            .buttonStyle(.link)
            .scaledFont(size: 11)
    }

    private func step(_ b: CheckBoard, _ delta: Int, proxy: ScrollViewProxy) {
        let problems = b.problems
        guard !problems.isEmpty else { return }
        let i = problems.firstIndex { $0.id == selected }
        let next = i.map { ($0 + delta + problems.count) % problems.count } ?? (delta > 0 ? 0 : problems.count - 1)
        select(problems[next], in: b, proxy: proxy)
    }

    /// Selects a finding, shows its verdict if it was filtered out, and scrolls to its line.
    private func select(_ f: CheckBoard.Finding, in b: CheckBoard, proxy: ScrollViewProxy) {
        shown.insert(f.verdict)
        selected = f.id
        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(anchor(f), anchor: .center) }
    }

    private func anchor(_ f: CheckBoard.Finding) -> String {
        guard let path = f.path else { return "loose|\(f.id)" }
        return "line|\(path)|" + (f.line.map { String($0) } ?? "-")
    }

    // MARK: Verdict

    private func verdict(_ b: CheckBoard) -> some View {
        let p = b.problems.count
        return VStack(alignment: .leading, spacing: 8) {
            Text("VERDICT").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
            Text(b.verdict)
                .scaledFont(size: 16, weight: .semibold)
                .foregroundStyle(p > 0 ? Color.red : .primary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(b.reviews, id: \.kind) { r in runRow(r) }
            Text("Only findings with proof count as problems: a failing test, an input that breaks it, or a count that grows with the data.")
                .scaledFont(size: 11)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: 8) {
                if p > 0 {
                    let key = "all:" + b.problems.map(\.id).joined(separator: ",")
                    Button(sent.contains(key) ? "Sent" : "Send \(p) Problem\(p == 1 ? "" : "s") to Thread") {
                        var ok = false
                        for kind in ReviewKind.allCases where b.review(kind)?.status == .done && !(b.review(kind)?.broken.isEmpty ?? true) {
                            ok = manager.sendReviewToWriter(kind, thread.id) || ok
                        }
                        if ok { sent.insert(key) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(sent.contains(key))
                    .help("The thread adds each proof as a test, sees it fail, then fixes the code (mutants: adds tests that catch them).")
                }
                Menu {
                    ForEach(ReviewKind.allCases, id: \.self) { kind in
                        Button(b.review(kind) == nil ? kind.actionLabel : "\(kind.title): Run Again") {
                            note = manager.requestCheck(kind, thread.id)
                        }
                        .disabled(!manager.canCheck(kind, thread.id))
                    }
                } label: { Label("Run Checks", systemImage: "checkmark.shield") }
                .fixedSize()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.35)))
    }

    private func runRow(_ r: ThreadReview) -> some View {
        HStack(spacing: 6) {
            Text(r.kind.title + (r.kind == .review && r.round > 1 ? ", round \(r.round)" : ""))
                .scaledFont(size: 12)
            Text("· \(r.reviewerLabel)").scaledFont(size: 11).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            switch r.status {
            case .running:
                ProgressView().controlSize(.mini)
                Text(r.kind.runningLabel).scaledFont(size: 11).foregroundStyle(.secondary)
            case .failed:
                Text("did not finish").scaledFont(size: 11).foregroundStyle(.orange)
            case .done:
                Text(counts(r)).scaledFont(size: 11, design: .monospaced)
                    .foregroundStyle(r.broken.isEmpty ? Color.secondary : .red)
            }
            Button { app.selectedThreadId = r.reviewerId } label: { Image(systemName: "eye") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open the thread that ran this check")
        }
    }

    private func counts(_ r: ThreadReview) -> String {
        let h = r.checks.filter { $0.verdict == .holds }.count
        let o = r.checks.filter { $0.verdict == .open }.count
        let words: (String, String) = r.kind == .mutation ? ("killed", "survived") : r.kind == .ticket ? ("pass", "fail") : ("✓", "✗")
        if r.kind == .review { return "\(r.broken.count) ✗ · \(o) ? · \(h) ✓" }
        return "\(h) \(words.0) · \(r.broken.count) \(words.1)" + (o > 0 ? " · \(o) ?" : "")
    }

    // MARK: Where the problems are (the diff, marked)

    private func whereSection(_ b: CheckBoard, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("WHERE THE PROBLEMS ARE").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
            let files = b.files.filter { f in f.lines.contains { visible($0) } }
            if files.isEmpty && b.loose.filter({ shown.contains($0.verdict) }).isEmpty {
                Text("Nothing to show with these filters.").scaledFont(size: 11).foregroundStyle(.secondary)
            }
            ForEach(files, id: \.path) { file in
                VStack(alignment: .leading, spacing: 0) {
                    fileHeader(file)
                    ForEach(file.lines.filter { visible($0) }, id: \.line) { group in
                        lineRow(file, group, b, proxy: proxy)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            let loose = b.loose.filter { shown.contains($0.verdict) }
            if !loose.isEmpty {
                Text("NOT TIED TO A LINE").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary).padding(.top, 6)
                ForEach(loose) { f in
                    VStack(alignment: .leading, spacing: 0) {
                        findingRow(f, b, proxy: proxy)
                        if selected == f.id { FindingDetail(finding: f, sent: sent.contains(f.id), send: { send(f, b) }, open: open) }
                    }
                    .id(anchor(f))
                }
            }
        }
    }

    private func visible(_ g: CheckBoard.LineGroup) -> Bool {
        g.findings.contains { shown.contains($0.verdict) || $0.id == selected }
    }

    /// File header: the folders dimmed, the file name bold, so the path of every change is plain to see.
    private func fileHeader(_ file: CheckBoard.FileGroup) -> some View {
        let dir = (file.path as NSString).deletingLastPathComponent
        return Button { app.openCodeAt(file: file.openPath, line: nil) } label: {
            HStack(spacing: 0) {
                Image(systemName: "doc.text").scaledFont(size: 10).foregroundStyle(.secondary).padding(.trailing, 5)
                if !dir.isEmpty { Text(dir + "/").foregroundStyle(.secondary) }
                Text((file.path as NSString).lastPathComponent).fontWeight(.semibold)
                Spacer(minLength: 0)
            }
            .scaledFont(size: 11, design: .monospaced)
            .lineLimit(1)
            .truncationMode(.head)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.secondary.opacity(0.08))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(file.path)")
    }

    private func lineRow(_ file: CheckBoard.FileGroup, _ g: CheckBoard.LineGroup, _ b: CheckBoard,
                         proxy: ScrollViewProxy) -> some View {
        let items = g.findings.filter { shown.contains($0.verdict) || $0.id == selected }
        let picked = items.first { $0.id == selected }
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if let f = items.first { select(f, in: b, proxy: proxy) }
            } label: {
                HStack(spacing: 6) {
                    Rectangle().fill(g.worst.color).frame(width: 3)
                    Text(g.line.map { String($0) } ?? "–")
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                    Text(g.line.flatMap { lineText["\(file.openPath):\($0)"] } ?? (g.line == nil ? "whole file" : " "))
                        .foregroundStyle(g.line == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(items) { f in pill(f) }
                }
                .scaledFont(size: 11, design: .monospaced)
                .padding(.trailing, 8)
                .frame(minHeight: 22)
                .background(g.worst.color.opacity(picked != nil ? 0.16 : 0.06))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let f = picked {
                if items.count > 1 {
                    HStack(spacing: 4) {
                        ForEach(items) { other in
                            Button { selected = other.id } label: { pill(other, strong: other.id == f.id) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 46)
                    .padding(.top, 6)
                }
                FindingDetail(finding: f, sent: sent.contains(f.id), send: { send(f, b) }, open: open)
            }
        }
        .id("line|\(file.path)|" + (g.line.map { String($0) } ?? "-"))
    }

    private func findingRow(_ f: CheckBoard.Finding, _ b: CheckBoard, proxy: ScrollViewProxy) -> some View {
        Button { select(f, in: b, proxy: proxy) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: f.verdict.icon).foregroundStyle(f.verdict.color).scaledFont(size: 11)
                Text(f.check.claim).scaledFont(size: 12).frame(maxWidth: .infinity, alignment: .leading)
                pill(f)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected == f.id ? f.verdict.color.opacity(0.12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Short tag on a marked line: "Perf ✗", "Mutant lived", "Ticket ✗".
    private func pill(_ f: CheckBoard.Finding, strong: Bool = false) -> some View {
        Text(Self.tag(f))
            .scaledFont(size: 10, weight: .semibold)
            .foregroundStyle(strong ? Color.white : f.verdict.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(strong ? f.verdict.color : f.verdict.color.opacity(0.15)))
            .lineLimit(1)
            .fixedSize()
    }

    /// Verdict word for code checks (the incident labels speak of a root cause).
    static func word(_ v: IncidentCheckVerdict) -> String {
        switch v {
        case .broken: return "broken"
        case .open: return "open"
        case .holds: return "holds"
        }
    }

    static func tag(_ f: CheckBoard.Finding) -> String {
        let mark = f.verdict == .broken ? "✗" : f.verdict == .open ? "?" : "✓"
        switch f.kind {
        case .review: return "\(f.check.lens.label) \(mark)"
        case .mutation: return f.verdict == .broken ? "Mutant lived" : f.verdict == .holds ? "Killed" : "Mutant ?"
        case .ticket: return "Ticket \(mark)"
        }
    }

    // MARK: Ticket, mutants, criteria

    private func ticketSection(_ b: CheckBoard, proxy: ScrollViewProxy) -> some View {
        let items = b.findings(.ticket)
        return VStack(alignment: .leading, spacing: 6) {
            Text("TICKET → BLIND TEST").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
            Text("Written from the requirement before the checker saw the new code.")
                .scaledFont(size: 11).foregroundStyle(.secondary)
            if items.isEmpty { emptyLine(b.review(.ticket)) }
            ForEach(items) { f in findingRow(f, b, proxy: proxy) }
        }
    }

    private func mutantSection(_ b: CheckBoard, proxy: ScrollViewProxy) -> some View {
        let items = b.findings(.mutation)
        let killed = items.filter { $0.verdict == .holds }.count
        let lived = items.filter { $0.verdict == .broken }
        let other = items.count - killed - lived.count
        return VStack(alignment: .leading, spacing: 6) {
            Text("MUTANTS · \(killed) OF \(items.count) CAUGHT").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
            if items.isEmpty {
                emptyLine(b.review(.mutation))
            } else {
                GeometryReader { geo in
                    let unit = geo.size.width / CGFloat(max(items.count, 1))
                    HStack(spacing: 2) {
                        if killed > 0 { RoundedRectangle(cornerRadius: 3).fill(Color.green).frame(width: max(unit * CGFloat(killed) - 2, 2)) }
                        if !lived.isEmpty { RoundedRectangle(cornerRadius: 3).fill(Color.red).frame(width: max(unit * CGFloat(lived.count) - 2, 2)) }
                        if other > 0 { RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.4)).frame(width: max(unit * CGFloat(other) - 2, 2)) }
                    }
                }
                .frame(height: 8)
                .help("\(killed) caught, \(lived.count) survived" + (other > 0 ? ", \(other) not settled" : ""))
                if lived.isEmpty {
                    Text("Every mutant was caught by a test.").scaledFont(size: 11).foregroundStyle(.secondary)
                }
                ForEach(lived) { f in
                    Button { select(f, in: b, proxy: proxy) } label: {
                        Text((f.path.map { ($0 as NSString).lastPathComponent } ?? "") + (f.line.map { ":\($0)" } ?? "") + "  " + f.check.claim)
                            .scaledFont(size: 11)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }

    private func criteriaSection(_ b: CheckBoard, proxy: ScrollViewProxy) -> some View {
        let items = b.findings(.review).filter { shown.contains($0.verdict) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("CRITERIA FROM YOUR NOTES").scaledFont(size: 10, weight: .bold).foregroundStyle(.secondary)
                Spacer()
                Menu("Edit Criteria") {
                    ForEach(ReviewLens.allCases, id: \.self) { lens in
                        Button(lens.title) { app.openNote(lens.notePath) }
                    }
                }
                .menuStyle(.borderlessButton)
                .scaledFont(size: 11)
                .fixedSize()
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                ForEach(items) { f in
                    GridRow {
                        Text(f.check.claim).scaledFont(size: 12).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        StatusPill(text: ChecksView.word(f.verdict), color: f.verdict.color)
                        if let p = f.path {
                            Button((p as NSString).lastPathComponent + (f.line.map { ":\($0)" } ?? "")) { select(f, in: b, proxy: proxy) }
                                .buttonStyle(.link)
                                .scaledFont(size: 10, design: .monospaced)
                                .lineLimit(1)
                                .help(p)
                        } else {
                            Button(f.check.lens.label) { select(f, in: b, proxy: proxy) }
                                .buttonStyle(.link)
                                .scaledFont(size: 10)
                        }
                    }
                }
                ForEach(b.blindLenses, id: \.self) { lens in
                    GridRow {
                        Text(lens.title).scaledFont(size: 12).foregroundStyle(.secondary)
                        StatusPill(text: "not checked", color: .secondary)
                        Text(lensNote(lens, b)).scaledFont(size: 10).foregroundStyle(.secondary)
                    }
                }
            }
            if !b.blindLenses.isEmpty {
                Text("Gray rows are blind spots: nobody checked them this time.").scaledFont(size: 11).foregroundStyle(.secondary)
            }
        }
    }

    private func lensNote(_ lens: ReviewLens, _ b: CheckBoard) -> String {
        guard let r = b.review(.review) else { return "" }
        if !r.lenses.contains(lens) { return lens == .usability ? "no UI files" : "not picked" }
        return r.status == .running ? "running" : "nothing recorded"
    }

    private func emptyLine(_ r: ThreadReview?) -> some View {
        Text(r?.status == .running ? "Still running." : r?.status == .failed ? "Did not finish." : "Nothing was recorded.")
            .scaledFont(size: 11).foregroundStyle(.secondary)
    }

    // MARK: Actions

    private func open(_ f: CheckBoard.Finding) {
        guard let p = f.openPath else { return }
        app.openCodeAt(file: p, line: f.line)
    }

    private func send(_ f: CheckBoard.Finding, _ b: CheckBoard) {
        if manager.sendChecksToWriter(f.kind, thread.id, [f.check]) { sent.insert(f.id) }
    }

    // MARK: Line text

    private func lineKeys(_ b: CheckBoard) -> [String] {
        b.files.flatMap { f in f.lines.compactMap { $0.line.map { "\(f.openPath):\($0)" } } }
    }

    /// Reads the marked lines from disk (files up to 2 MB), so each row shows its code.
    private func loadLines(_ b: CheckBoard) {
        var out: [String: String] = [:]
        for f in b.files {
            let wanted = f.lines.compactMap(\.line)
            guard !wanted.isEmpty,
                  let size = (try? FileManager.default.attributesOfItem(atPath: f.openPath))?[.size] as? Int, size < 2_000_000,
                  let text = try? String(contentsOfFile: f.openPath, encoding: .utf8) else { continue }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            for l in wanted where l >= 1 && l <= lines.count {
                out["\(f.openPath):\(l)"] = String(lines[l - 1]).replacingOccurrences(of: "\t", with: "    ")
            }
        }
        lineText = out
    }
}

/// Evidence of one finding, opened under its line: claim, evidence, proof, what to do with it.
private struct FindingDetail: View {
    let finding: CheckBoard.Finding
    let sent: Bool
    let send: () -> Void
    let open: (CheckBoard.Finding) -> Void
    @State private var showProof = false

    var body: some View {
        let c = finding.check
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                StatusPill(text: ChecksView.word(c.verdict), color: c.verdict.color)
                Text(finding.kind == .review ? c.lens.title : finding.kind.title)
                    .scaledFont(size: 10).foregroundStyle(.secondary)
            }
            Text(c.claim).scaledFont(size: 13, weight: .semibold).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let e = c.evidence {
                Text(e).scaledFont(size: 12).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let p = c.proof {
                if showProof {
                    ScrollView(.horizontal) {
                        Text(p)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                }
                Button(showProof ? "Hide Proof" : (finding.kind == .mutation ? "Show Mutant and Suggested Test" : "Show Proof")) {
                    showProof.toggle()
                }
                .buttonStyle(.link)
                .scaledFont(size: 11)
            }
            FlowLayout(spacing: 6) {
                if finding.openPath != nil {
                    Button("Open in Editor") { open(finding) }
                }
                if c.verdict == .broken {
                    Button(sent ? "Sent" : "Send to Thread") { send() }
                        .disabled(sent)
                        .help("Only this finding goes to the thread")
                }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        .padding(.leading, 40)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
    }
}
