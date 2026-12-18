import Foundation

/// One angle of the automatic code review of a work thread's changes. Each lens has a criteria note the user can
/// edit (`review/<lens>.md` in the project's notes); the app seeds it with `defaultCriteria`.
public enum ReviewLens: String, Codable, CaseIterable, Sendable {
    case correctness, performance, security, usability

    /// Short label for the badge line.
    public var label: String {
        switch self {
        case .correctness: return "Correct"
        case .performance: return "Perf"
        case .security: return "Sec"
        case .usability: return "UX"
        }
    }

    public var title: String {
        switch self {
        case .correctness: return "Correctness and edge cases"
        case .performance: return "Performance"
        case .security: return "Security"
        case .usability: return "Usability (UI)"
        }
    }

    /// Note path in the project's memory folder.
    public var notePath: String { "review/\(rawValue).md" }

    public static func parse(_ s: String?) -> ReviewLens? {
        switch s?.lowercased().trimmingCharacters(in: .whitespaces) {
        case "correctness", "correct", "edge", "edge_cases", "bugs": return .correctness
        case "performance", "perf": return .performance
        case "security", "sec": return .security
        case "usability", "ux", "ui": return .usability
        default: return nil
        }
    }

    /// Starting criteria, one per line. The user edits the note; lines grow from incidents and review feedback.
    public var defaultCriteria: String {
        switch self {
        case .correctness:
            return """
            # Review criteria: correctness and edge cases
            One criterion per line. Edit freely: the review reads this file each time.

            - Empty, null, missing and default values (empty list, empty string, 0, missing field in a payload).
            - Boundaries: first and last item, exactly at a limit, one past it, very large input.
            - Running twice: retry, duplicate message or request, job restarted half way (is it idempotent?).
            - Running at the same time: two requests or jobs on the same record, races between read and write.
            - Partial failure: a call in the middle fails; what is left half written, is it rolled back or retried.
            - Time: time zones, end of month or year, daylight saving, clocks on different servers.
            - Text: non-ASCII (Vietnamese, German) names, very long text, special characters.
            - Old data: records created before this change, other tenants' data in older formats.
            - Error paths: is every error reported with enough context, or swallowed.
            """
        case .performance:
            return """
            # Review criteria: performance
            Count, do not time: run the code at two data sizes and see how each count grows.

            - Queries per unit of work: a query inside a loop (N+1) grows with the data.
            - Remote calls per unit of work: calls in a loop that could be batched or run in parallel.
            - Work done while a transaction, lock or connection is held: no network call, file write or slow step inside.
            - Rows and bytes read: select of all columns or rows, no paging, a whole table or file loaded into memory.
            - Repeated work: the same call or computation done again, missing cache, sorting or copying more than needed.
            - Nested loops over growing data (grows with the square of the data).
            - Long jobs (sync, batch): per-record cost times the record count seen in production.
            - Outside calls: missing timeout, retry without backoff or limit, one slow dependency blocking everything.
            - Connection pools and threads: can this exhaust them under load.
            """
        case .security:
            return """
            # Review criteria: security
            Each finding needs the input that gets through, not just "could be unsafe".

            - Tenant isolation: can tenant A read or change tenant B's data (ids taken from the request, missing filter).
            - Permission checks on every new or changed endpoint, job and action.
            - Injection: SQL, query languages, shell commands, paths (../), HTML or script in output.
            - Secrets, tokens and personal data never reach logs, errors, URLs or the client.
            - Input from outside (requests, files, partner systems) is validated: size, type, format.
            - Dependencies or settings changed in this diff: new package, weaker setting, debug flag left on.
            """
        case .usability:
            return """
            # Review criteria: usability (UI changes only)
            Open the screen when you can and show a screenshot as evidence.

            - Empty state: nothing to show yet; does the screen say what to do next.
            - Error state: the call fails; is the message clear and is the user's input kept.
            - Loading and slow network: feedback while waiting, no double submit.
            - Long text and many items: names, translations, lists of hundreds of rows.
            - Keyboard and accessibility: tab order, focus, labels for screen readers, contrast.
            - Consistency with the rest of the app: wording, buttons, layout.
            """
        }
    }

    static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "c", "cc", "cpp", "h", "hpp", "cs", "java", "kt", "kts", "scala", "go", "rs", "rb", "py",
        "php", "js", "mjs", "cjs", "ts", "tsx", "jsx", "vue", "svelte", "html", "htm", "css", "scss", "less",
        "sql", "cds", "sh", "bash", "zsh", "xml", "dart", "lua", "pl", "groovy", "gradle",
    ]
    static let uiExtensions: Set<String> = ["tsx", "jsx", "vue", "svelte", "html", "htm", "css", "scss", "less"]
    static let uiFolders: Set<String> = [
        "view", "views", "ui", "component", "components", "page", "pages", "screen", "screens", "webapp", "frontend",
    ]

    public static func isCode(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        // Build and config files are not reviewed as code.
        if name == "package.xml" || name == "pom.xml" || name.hasSuffix(".plist") { return false }
        return codeExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    public static func isUI(_ path: String) -> Bool {
        let lower = path.lowercased()
        let ext = (lower as NSString).pathExtension
        if uiExtensions.contains(ext) { return true }
        // SAPUI5 views and fragments.
        if lower.hasSuffix(".view.xml") || lower.hasSuffix(".fragment.xml") { return true }
        guard isCode(path) else { return false }
        let parts = (lower as NSString).pathComponents.dropLast()
        if parts.contains(where: { uiFolders.contains($0) }) { return true }
        let base = ((lower as NSString).lastPathComponent as NSString).deletingPathExtension
        return ext == "swift" && base.hasSuffix("view")
    }

    /// Lenses for a set of changed files: none when no code changed (documents, data), usability only for UI files.
    public static func pick(paths: [String]) -> [ReviewLens] {
        let code = paths.filter(isCode)
        guard !code.isEmpty else { return [] }
        var out: [ReviewLens] = [.correctness, .performance, .security]
        if code.contains(where: isUI) { out.append(.usability) }
        return out
    }
}

/// One finding of the review. Same verdicts as the incident checks: holds (checked, fine), broken (a real problem,
/// with proof), open (not settled).
public struct ReviewCheck: Codable, Equatable, Sendable {
    public var lens: ReviewLens
    public var claim: String
    public var verdict: IncidentCheckVerdict
    public var evidence: String?
    /// Absolute path of the file the finding is about, and its line.
    public var file: String?
    public var line: Int?
    /// Test code or command that shows the problem (the writer thread adds the test, it must fail before the fix).
    public var proof: String?

    public init(lens: ReviewLens, claim: String, verdict: IncidentCheckVerdict = .open, evidence: String? = nil,
                file: String? = nil, line: Int? = nil, proof: String? = nil) {
        self.lens = lens; self.claim = claim; self.verdict = verdict; self.evidence = evidence
        self.file = file; self.line = line; self.proof = proof
    }

    static let maxChecks = 24
    static let maxText = 400
    static let maxProof = 3000

    private static func text(_ v: JSONValue?, _ limit: Int) -> String? {
        guard let s = v?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s.count > limit ? String(s.prefix(limit)) + "…" : s
    }

    /// `checks` argument of `review_checks`: the whole list. Unknown lenses fall back to correctness; entries
    /// without a claim are dropped.
    public static func parse(_ value: JSONValue?) -> [ReviewCheck] {
        guard case .array(let items)? = value else { return [] }
        var out: [ReviewCheck] = []
        for item in items {
            guard let claim = text(item["claim"], maxText) else { continue }
            let lens = ReviewLens.parse(item["lens"]?.stringValue) ?? .correctness
            var line = item["line"]?.intValue
            if line == nil, let s = item["line"]?.stringValue { line = Int(s) }
            out.append(ReviewCheck(lens: lens, claim: claim,
                                   verdict: IncidentCheckVerdict.parse(item["verdict"]?.stringValue),
                                   evidence: text(item["evidence"], maxText), file: text(item["file"], 1000),
                                   line: line, proof: text(item["proof"], maxProof)))
            if out.count >= maxChecks { break }
        }
        return out
    }
}

public enum ReviewStatus: String, Codable, Sendable {
    case running, done, failed
}

/// What a check run does. `review`: another model reads the changes against the criteria (read-only).
/// `mutation`: in a copy of the project, small bugs are put into the changed lines to see whether the tests notice.
/// `ticket`: in a copy from before the change, another model writes tests from the requirement without seeing the
/// code, then the changes are added and the tests run against them.
public enum ReviewKind: String, Codable, CaseIterable, Sendable {
    case review, mutation, ticket

    public var title: String {
        switch self {
        case .review: return "Review"
        case .mutation: return "Mutation test"
        case .ticket: return "Ticket tests"
        }
    }

    /// Menu item that starts it.
    public var actionLabel: String {
        switch self {
        case .review: return "Review with Another Model"
        case .mutation: return "Mutation Test the Changes"
        case .ticket: return "Write Tests from the Ticket"
        }
    }

    public var runningLabel: String {
        switch self {
        case .review: return "Reviewing…"
        case .mutation: return "Mutation testing…"
        case .ticket: return "Writing tests from the ticket…"
        }
    }

    /// Words for holds and broken checks in the badge (review uses the per-lens marks instead).
    var counts: (holds: String, broken: String) {
        switch self {
        case .review: return ("ok", "problem")
        case .mutation: return ("killed", "survived")
        case .ticket: return ("pass", "fail")
        }
    }
}

/// The review of one work thread (the target), done by a hidden research thread (the reviewer) on another engine
/// or model. Kept as a JSON file per target (`ReviewStore`), not in the database.
public struct ThreadReview: Codable, Equatable, Sendable {
    public var kind: ReviewKind
    public var targetId: String
    public var reviewerId: String
    public var reviewerEngine: ThreadEngine
    public var reviewerModel: String?
    public var lenses: [ReviewLens]
    public var status: ReviewStatus
    public var checks: [ReviewCheck]
    /// 1 for the first review, +1 each time the target changed the code again.
    public var round: Int
    public var files: [String]
    public var updatedAt: Date

    public init(kind: ReviewKind = .review, targetId: String, reviewerId: String, reviewerEngine: ThreadEngine,
                reviewerModel: String? = nil, lenses: [ReviewLens], status: ReviewStatus = .running,
                checks: [ReviewCheck] = [], round: Int = 1, files: [String] = [], updatedAt: Date = Date()) {
        self.kind = kind
        self.targetId = targetId; self.reviewerId = reviewerId; self.reviewerEngine = reviewerEngine
        self.reviewerModel = reviewerModel; self.lenses = lenses; self.status = status; self.checks = checks
        self.round = round; self.files = files; self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case kind, targetId, reviewerId, reviewerEngine, reviewerModel, lenses, status, checks, round, files, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(ReviewKind.self, forKey: .kind) ?? .review
        targetId = try c.decode(String.self, forKey: .targetId)
        reviewerId = try c.decode(String.self, forKey: .reviewerId)
        reviewerEngine = try c.decode(ThreadEngine.self, forKey: .reviewerEngine)
        reviewerModel = try c.decodeIfPresent(String.self, forKey: .reviewerModel)
        lenses = try c.decode([ReviewLens].self, forKey: .lenses)
        status = try c.decode(ReviewStatus.self, forKey: .status)
        checks = try c.decodeIfPresent([ReviewCheck].self, forKey: .checks) ?? []
        round = try c.decodeIfPresent(Int.self, forKey: .round) ?? 1
        files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    /// One run of each kind per thread: the store key (the bare thread id for the review, for older files).
    public static func key(_ kind: ReviewKind, _ targetId: String) -> String {
        kind == .review ? targetId : targetId + "." + kind.rawValue
    }
    public var key: String { Self.key(kind, targetId) }

    public func checks(_ lens: ReviewLens) -> [ReviewCheck] { checks.filter { $0.lens == lens } }

    public var broken: [ReviewCheck] { checks.filter { $0.verdict == .broken } }

    /// Who reviewed, e.g. "codex" or "claude opus".
    public var reviewerLabel: String {
        reviewerEngine.rawValue + (reviewerModel.map { " \($0)" } ?? "")
    }

    /// Mark of one lens: "✓" all checks hold, "2✗" broken findings, "1?" only open ones, "–" nothing recorded.
    public func mark(_ lens: ReviewLens) -> String {
        let c = checks(lens)
        guard !c.isEmpty else { return "–" }
        let b = c.filter { $0.verdict == .broken }.count
        if b > 0 { return "\(b)✗" }
        let o = c.filter { $0.verdict == .open }.count
        return o > 0 ? "\(o)?" : "✓"
    }

    /// One line for the thread list and header, e.g. "Correct ✓ · Perf 1✗ · Sec ✓ · UX 2?" for a review,
    /// "Mutation test: 9 killed · 3 survived" or "Ticket tests: 5 pass · 2 fail · 1 ?" for the others.
    public var badge: String {
        guard kind != .review else { return lenses.map { "\($0.label) \(mark($0))" }.joined(separator: " · ") }
        let h = checks.filter { $0.verdict == .holds }.count
        let b = broken.count
        let o = checks.filter { $0.verdict == .open }.count
        var parts = ["\(h) \(kind.counts.holds)", "\(b) \(kind.counts.broken)"]
        if o > 0 { parts.append("\(o) ?") }
        return kind.title + ": " + (checks.isEmpty ? "nothing recorded" : parts.joined(separator: " · "))
    }

    private var reportName: String {
        switch kind {
        case .review: return "review"
        case .mutation: return "mutation test"
        case .ticket: return "ticket tests"
        }
    }

    /// Review part of the report sent to the orchestrator.
    public func reportSection(reviewerText: String? = nil) -> String {
        var lines: [String] = []
        let head = "[\(reportName) by \(reviewerLabel)" + (kind == .review ? ", round \(round)" : "") + "] "
        switch status {
        case .running:
            lines.append(head + "still running.")
        case .failed:
            lines.append(head + "did not finish" + (reviewerText.map { ": " + ThreadReview.oneLine($0, 200) } ?? "."))
        case .done:
            lines.append(head + badge)
            let b = broken
            if b.isEmpty {
                let open = checks.filter { $0.verdict == .open }
                lines.append(open.isEmpty ? "No problems found." : "No proven problems; \(open.count) open point(s).")
            } else {
                switch kind {
                case .review: lines.append("Problems (each with proof; the user decides whether the thread fixes them):")
                case .mutation: lines.append("Mutants no test caught (the tests do not protect these lines; the user decides whether the thread adds tests):")
                case .ticket: lines.append("Behaviour from the requirement that the code does not do (tests written without seeing the code; the user decides):")
                }
                for c in b.prefix(6) {
                    var l = "- [\(c.lens.label)] \(c.claim)"
                    if let f = c.file { l += " (\((f as NSString).lastPathComponent)\(c.line.map { ":\($0)" } ?? ""))" }
                    if let e = c.evidence { l += ": " + e }
                    lines.append(ThreadReview.oneLine(l, 260))
                }
                if b.count > 6 { lines.append("- … \(b.count - 6) more in the thread's review panel.") }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The writer's report with the review after it, within `limit` characters: the writer's part is cut first so
    /// the review is never lost.
    public static func combinedReport(writer: String?, review: String, limit: Int) -> String {
        let w = (writer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return review }
        let room = limit - review.count - 2
        guard room > 80 else { return review }
        let cut = w.count > room ? String(w.prefix(room - 1)) + "…" : w
        return cut + "\n\n" + review
    }

    static func oneLine(_ s: String, _ n: Int) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.count > n ? String(one.prefix(n - 1)) + "…" : one
    }

    /// Message to the writer thread with the broken findings (button "Send Problems to Thread").
    /// Message to the writer thread with the broken findings; `only` narrows it to some of them (one finding sent from
    /// the Checks tab).
    public func fixRequest(only: [ReviewCheck]? = nil) -> String? {
        let b = only.map { o in broken.filter { o.contains($0) } } ?? broken
        guard !b.isEmpty else { return nil }
        var lines: [String]
        switch kind {
        case .review:
            lines = ["A review by another model (\(reviewerLabel)) found these problems in your changes. For each one: "
                + "first add the test or reproduction from its proof (it must fail before the fix), then fix the code so it "
                + "passes. If you are sure a finding is wrong, do not change the code for it; say why in your report."]
        case .mutation:
            lines = ["A mutation test (\(reviewerLabel)) put these small bugs into your changed lines and no test failed, so "
                + "the tests do not protect this behaviour. For each one: add a test (its proof suggests one) that fails "
                + "with the mutant and passes on your code; check both. Do not change the code itself unless a test shows "
                + "a real bug."]
        case .ticket:
            lines = ["Another model (\(reviewerLabel)) wrote tests from the requirement without seeing your code, and "
                + "these fail on your code. For each one: if the requirement really asks for this, add the test from its "
                + "proof to the project and fix the code so it passes. If you think the requirement says otherwise, do "
                + "not change the code for it; say why in your report."]
        }
        for (i, c) in b.enumerated() {
            var l = "\(i + 1). [\(c.lens.title)] \(c.claim)"
            if let f = c.file { l += "\n   Where: \(f)\(c.line.map { ":\($0)" } ?? "")" }
            if let e = c.evidence { l += "\n   Evidence: \(e)" }
            if let p = c.proof { l += "\n   Proof:\n" + p.split(separator: "\n", omittingEmptySubsequences: false).map { "   " + String($0) }.joined(separator: "\n") }
            lines.append(l)
        }
        return lines.joined(separator: "\n\n")
    }
}

/// Reviewer engine and model: another engine when there is one (Claude wrote it → Codex reviews, and the other way),
/// else another Claude model, so the review does not share the writer's blind spots.
public enum ReviewPlan {
    public static func reviewer(writerEngine: ThreadEngine, writerModel: String?, codexAvailable: Bool)
        -> (engine: ThreadEngine, model: String?) {
        switch writerEngine {
        case .codex:
            return (.claude, "opus")
        case .claude:
            if codexAvailable { return (.codex, nil) }
            let m = (writerModel ?? "").lowercased()
            return (.claude, m.contains("opus") ? "sonnet" : "opus")
        }
    }

    /// Files the thread wrote with its edit tools (Edit, Write, MultiEdit, NotebookEdit; Codex file changes are shown
    /// the same way), in order, without duplicates. Cut summaries (ending in …) are skipped.
    public static func touchedPaths(_ items: [ChatItem]) -> [String] {
        let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
        var seen: Set<String> = []
        var out: [String] = []
        for item in items where item.kind == .assistant {
            for call in item.toolCalls where editTools.contains(call.name) && call.status != .error {
                let p = call.summary.trimmingCharacters(in: .whitespaces)
                guard p.hasPrefix("/"), !p.hasSuffix("…"), !seen.contains(p) else { continue }
                seen.insert(p)
                out.append(p)
            }
        }
        return out
    }

    /// Jira keys like SDF-1234 in a text, in order, without duplicates (at most 3).
    public static func jiraKeys(_ text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "\\b[A-Z][A-Z0-9]{1,9}-[0-9]{1,7}\\b") else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let k = ns.substring(with: m.range)
            let prefix = String(k.prefix(while: { $0 != "-" }))
            // Standards and versions that look like keys (UTF-8, ISO-8601, SHA-256…).
            guard !["UTF", "ISO", "SHA", "AES", "RFC", "HTTP", "TLS", "SSL", "MD", "CVE", "ES", "IPV", "X"].contains(prefix) else { continue }
            if !out.contains(k) { out.append(k) }
            if out.count == 3 { break }
        }
        return out
    }

    /// Language the user writes in, from a sample of their text (only what the app can tell for sure).
    public static func languageHint(_ sample: String?) -> String? {
        guard let s = sample?.lowercased(), !s.isEmpty else { return nil }
        let vietnamese = "ăâđêôơưạảấầẩẫậắằẳẵặẹẻẽếềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ"
        return s.contains(where: { vietnamese.contains($0) }) ? "Vietnamese" : nil
    }
}

/// `~/.claudeteam/projects/<id>/reviews/<target thread id>.json`.
public struct ReviewStore: Sendable {
    public let dir: URL

    public init(projectId: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        dir = home.appendingPathComponent(".claudeteam/projects/\(projectId)/reviews", isDirectory: true)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    private func url(_ key: String) -> URL {
        // Thread ids are UUIDs (plus ".kind"); keep only safe characters anyway.
        let safe = key.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }
        return dir.appendingPathComponent(safe + ".json")
    }

    public func save(_ r: ThreadReview) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Self.encoder.encode(r).write(to: url(r.key), options: .atomic)
    }

    public func loadAll() -> [String: ThreadReview] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [:] }
        var out: [String: ThreadReview] = [:]
        for f in files where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f), let r = try? Self.decoder.decode(ThreadReview.self, from: data) else { continue }
            out[r.key] = r
        }
        return out
    }

    public func delete(key: String) {
        try? FileManager.default.removeItem(at: url(key))
    }
}
