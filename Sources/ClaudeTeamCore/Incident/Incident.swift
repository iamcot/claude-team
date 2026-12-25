import Foundation

/// An investigation of a production problem (usually a Jira ticket created from a ServiceNow incident).
/// Threads fill it through the `incident_*` tools; the app draws the Incident tab from it.
/// Text fields are written by Claude for the user (in the user's language); labels around them are the app's.
public struct Incident: Equatable, Identifiable, Sendable {
    public var id: String
    public var projectId: String
    /// Jira key (`ABC-19`); the same key opens the same incident again.
    public var jiraKey: String?
    public var title: String
    public var status: IncidentStatus
    /// Removed from the sidebar list (data kept; investigating the same key again brings it back).
    public var hidden: Bool
    public var data: IncidentData
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString.lowercased(), projectId: String, jiraKey: String? = nil, title: String,
                status: IncidentStatus = .investigating, hidden: Bool = false, data: IncidentData = IncidentData(),
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id; self.projectId = projectId; self.jiraKey = jiraKey; self.title = title
        self.status = status; self.hidden = hidden; self.data = data
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    /// Name in the sidebar and the tab: the Jira key when there is one.
    public var shortName: String { jiraKey ?? title }
}

public enum IncidentStatus: String, Codable, CaseIterable, Sendable {
    case investigating, solved
}

/// Everything the threads found, kept as one JSON document in `incidents.data_json`.
public struct IncidentData: Codable, Equatable, Sendable {
    /// Where the ticket came from, e.g. "ServiceNow INC0012345".
    public var source: String?
    public var jiraURL: String?
    /// Request id used to follow the failed request through the logs.
    public var correlationId: String?
    public var rootCause: String?
    /// The root cause in one short sentence, shown big at the top (rootCause has the full explanation).
    public var headline: String?
    /// 0–100.
    public var confidence: Int?
    /// A thread reproduced the failure with a test.
    public var reproduced: Bool?
    /// Short impact text, e.g. "37 customers since 09:30".
    public var impact: String?
    /// From the change to the symptom, each link backed by evidence.
    public var chain: [IncidentChainLink] = []
    /// Path of the failed request (or sync job) through the systems.
    public var steps: [IncidentStep] = []
    public var payloadDiff: IncidentPayloadDiff?
    /// Log sources the threads could not read (e.g. the partner system's logs).
    public var missing: [IncidentMissing] = []
    public var hypotheses: [IncidentHypothesis] = []
    /// Threads started for this incident (spawn_thread incident_id).
    public var threadIds: [String] = []
    /// Evidence the user found and added (a DB query result, logs another team sent, a note).
    public var clues: [IncidentClue] = []
    /// Labels for KPI tracking, field → value of the team's scheme (`IncidentScheme`), e.g. "incident-src": "partner".
    public var classification: [String: String] = [:]
    /// Why these labels (one or two lines, user's language).
    public var classificationNote: String?
    /// Firefighter note written for this incident (path of the file).
    public var notePath: String?
    /// When it was marked solved.
    public var solvedAt: Date?
    /// What a thread did to try to break the root cause before it is posted (Challenge It).
    public var checks: [IncidentCheck] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case source, jiraURL = "jira_url", correlationId = "correlation_id", rootCause = "root_cause", headline, confidence,
             reproduced, impact, chain, steps, payloadDiff = "payload_diff", missing, hypotheses, threadIds = "thread_ids", clues,
             classification, classificationNote = "classification_note", notePath = "note_path", solvedAt = "solved_at", checks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        jiraURL = try c.decodeIfPresent(String.self, forKey: .jiraURL)
        correlationId = try c.decodeIfPresent(String.self, forKey: .correlationId)
        rootCause = try c.decodeIfPresent(String.self, forKey: .rootCause)
        headline = try c.decodeIfPresent(String.self, forKey: .headline)
        confidence = try c.decodeIfPresent(Int.self, forKey: .confidence)
        reproduced = try c.decodeIfPresent(Bool.self, forKey: .reproduced)
        impact = try c.decodeIfPresent(String.self, forKey: .impact)
        chain = try c.decodeIfPresent([IncidentChainLink].self, forKey: .chain) ?? []
        steps = try c.decodeIfPresent([IncidentStep].self, forKey: .steps) ?? []
        payloadDiff = try c.decodeIfPresent(IncidentPayloadDiff.self, forKey: .payloadDiff)
        missing = try c.decodeIfPresent([IncidentMissing].self, forKey: .missing) ?? []
        hypotheses = try c.decodeIfPresent([IncidentHypothesis].self, forKey: .hypotheses) ?? []
        threadIds = try c.decodeIfPresent([String].self, forKey: .threadIds) ?? []
        clues = try c.decodeIfPresent([IncidentClue].self, forKey: .clues) ?? []
        classification = try c.decodeIfPresent([String: String].self, forKey: .classification) ?? [:]
        classificationNote = try c.decodeIfPresent(String.self, forKey: .classificationNote)
        notePath = try c.decodeIfPresent(String.self, forKey: .notePath)
        solvedAt = try c.decodeIfPresent(Date.self, forKey: .solvedAt)
        checks = try c.decodeIfPresent([IncidentCheck].self, forKey: .checks) ?? []
    }
}

public enum IncidentCheckVerdict: String, Codable, CaseIterable, Sendable {
    /// The root cause survived this check.
    case holds
    /// This check goes against the root cause.
    case broken
    /// Not settled yet (data missing, still checking).
    case open

    public static func parse(_ s: String?) -> IncidentCheckVerdict {
        switch s?.lowercased().trimmingCharacters(in: .whitespaces) {
        case "holds", "hold", "held", "ok", "pass", "passed", "confirmed": return .holds
        case "broken", "broke", "fail", "failed", "disproved", "contradicts": return .broken
        default: return .open
        }
    }

    /// Label in the app (simple English).
    public var label: String {
        switch self {
        case .holds: return "holds"
        case .broken: return "does not fit"
        case .open: return "still open"
        }
    }
}

/// One attempt to disprove the root cause: what was checked and whether the explanation survived it.
public struct IncidentCheck: Codable, Equatable, Sendable {
    /// What was checked, e.g. "A good request with the same empty field".
    public var claim: String
    public var verdict: IncidentCheckVerdict
    /// The deciding evidence, one line.
    public var evidence: String?

    public init(claim: String, verdict: IncidentCheckVerdict = .open, evidence: String? = nil) {
        self.claim = claim; self.verdict = verdict; self.evidence = evidence
    }
}

/// Kind of evidence the user adds by hand.
public enum IncidentClueKind: String, Codable, CaseIterable, Sendable {
    case query, log, reply, note

    /// Label in the app (simple English).
    public var label: String {
        switch self {
        case .query: return "Query result"
        case .log: return "Log"
        case .reply: return "Reply from another team"
        case .note: return "Note"
        }
    }
}

/// Evidence the user found and pasted into the incident (Add Clue).
public struct IncidentClue: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: IncidentClueKind
    public var title: String?
    /// Where it came from, e.g. "Billing team", "prod DB".
    public var source: String?
    public var text: String
    public var addedAt: Date

    enum CodingKeys: String, CodingKey { case id, kind, title, source, text, addedAt = "added_at" }

    public init(id: String = UUID().uuidString.lowercased(), kind: IncidentClueKind, title: String? = nil,
                source: String? = nil, text: String, addedAt: Date = Date()) {
        self.id = id; self.kind = kind; self.title = title; self.source = source; self.text = text; self.addedAt = addedAt
    }
}

/// One link of "what led to what": commit → code → payload → reply → ticket.
public struct IncidentChainLink: Codable, Equatable, Sendable {
    /// Short label such as commit, code, payload, log, reply, ticket.
    public var kind: String
    public var text: String
    /// Step whose evidence backs this link (clicking the link opens that step).
    public var step: Int?

    public init(kind: String, text: String, step: Int? = nil) { self.kind = kind; self.text = text; self.step = step }
}

public enum IncidentStepStatus: String, Codable, CaseIterable, Sendable {
    case ok, failed, skipped, notFound = "not_found", warning, unknown

    public static func parse(_ s: String?) -> IncidentStepStatus {
        guard let s = s?.lowercased().replacingOccurrences(of: " ", with: "_") else { return .unknown }
        if s == "notfound" || s == "missing" { return .notFound }
        if s == "error" || s == "fail" { return .failed }
        if s == "warn" { return .warning }
        return IncidentStepStatus(rawValue: s) ?? .unknown
    }
}

/// One hop of the failed request: app → our API → partner system → workflow engine → hook back.
public struct IncidentStep: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { order }
    /// Position in the path (1, 2, 3…); the same order replaces the step.
    public var order: Int
    public var title: String
    /// 1-3 words for the node of the path diagram, e.g. "Billing validate".
    public var label: String?
    public var time: String?
    public var status: IncidentStepStatus
    /// Short result shown next to the status, e.g. "400", "201 · 84 ms".
    public var result: String?
    public var detail: String?
    public var attachments: [IncidentAttachment] = []
    /// The step comes from a clue the user added (usually another team's reply): the step shows its text word for word.
    public var clueId: String?
    /// Who gave this step (e.g. "Workflow team"); set for steps that come from outside. Drawn as a dashed node with a badge.
    public var team: String?
    /// Time of the step's first and last log line (ISO 8601), for the timeline. Without them the app reads the times
    /// of the step's log lines.
    public var startedAt: String?
    public var endedAt: String?
    /// The logs of this request next to those of a good request of the same kind, to see where they part.
    public var compare: IncidentLogCompare?
    /// The step is a feature toggle or config change at a point in time (from the landscape / product config repos).
    public var toggle: IncidentToggle?

    public init(order: Int, title: String, time: String? = nil, status: IncidentStepStatus = .unknown,
                result: String? = nil, detail: String? = nil, attachments: [IncidentAttachment] = [],
                clueId: String? = nil, team: String? = nil) {
        self.order = order; self.title = title; self.time = time; self.status = status
        self.result = result; self.detail = detail; self.attachments = attachments
        self.clueId = clueId; self.team = team
    }

    /// From outside our own logs and code (another team's reply).
    public var isExternal: Bool { clueId != nil || team != nil }

    enum CodingKeys: String, CodingKey {
        case order, title, label, time, status, result, detail, attachments, clueId = "clue_id", team,
             startedAt = "started_at", endedAt = "ended_at", compare, toggle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        order = try c.decode(Int.self, forKey: .order)
        title = try c.decode(String.self, forKey: .title)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        time = try c.decodeIfPresent(String.self, forKey: .time)
        status = try c.decodeIfPresent(IncidentStepStatus.self, forKey: .status) ?? .unknown
        result = try c.decodeIfPresent(String.self, forKey: .result)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        attachments = try c.decodeIfPresent([IncidentAttachment].self, forKey: .attachments) ?? []
        clueId = try c.decodeIfPresent(String.self, forKey: .clueId)
        team = try c.decodeIfPresent(String.self, forKey: .team)
        startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(String.self, forKey: .endedAt)
        compare = try c.decodeIfPresent(IncidentLogCompare.self, forKey: .compare)
        toggle = try c.decodeIfPresent(IncidentToggle.self, forKey: .toggle)
    }
}

/// A feature toggle (or other config value) that was switched at a point in time: often the moment a bug starts.
/// Found in the git history of the landscape / product config repositories and matched against the code and the bug.
/// The time itself is the step's `started_at`.
public struct IncidentToggle: Codable, Equatable, Sendable {
    /// Name of the toggle / config key, e.g. "new_pricing".
    public var name: String
    /// New value as written in the config: "ON", "OFF", "true", "2"…
    public var value: String?
    public var previous: String?
    /// Where it applies: landscape, tenant, solution, e.g. "eu1 / all tenants".
    public var scope: String?
    /// Repository and commit that changed it, with its author.
    public var repo: String?
    public var commit: String?
    public var author: String?

    public init(name: String, value: String? = nil, previous: String? = nil, scope: String? = nil,
                repo: String? = nil, commit: String? = nil, author: String? = nil) {
        self.name = name; self.value = value; self.previous = previous; self.scope = scope
        self.repo = repo; self.commit = commit; self.author = author
    }

    /// true / false when the new value reads as on or off (ON, true, enabled, 1, yes / OFF, false, disabled, 0, no).
    public var isOn: Bool? {
        guard let v = value?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        if ["on", "true", "enabled", "enable", "1", "yes", "active"].contains(v) { return true }
        if ["off", "false", "disabled", "disable", "0", "no", "inactive", "removed"].contains(v) { return false }
        return nil
    }

    /// "ON", "OFF" or the raw value (shortened) for the node badge.
    public var badge: String {
        if let on = isOn { return on ? "ON" : "OFF" }
        let v = value ?? "changed"
        return v.count > 8 ? String(v.prefix(7)) + "…" : v
    }
}

/// Log lines of the failed request and of a good request of the same kind, each in time order. The app lines them up
/// (`LogDiff`) and marks the first place they part, usually the branch the failed request took.
public struct IncidentLogCompare: Codable, Equatable, Sendable {
    /// Which request each side is, e.g. "Good: 10:12, tenant B".
    public var goodLabel: String?
    public var badLabel: String?
    public var good: [String] = []
    public var bad: [String] = []
    /// The thread's reading: where they part and what decided it, one line.
    public var note: String?

    enum CodingKeys: String, CodingKey { case goodLabel = "good_label", badLabel = "bad_label", good, bad, note }

    public init(goodLabel: String? = nil, badLabel: String? = nil, good: [String] = [], bad: [String] = [], note: String? = nil) {
        self.goodLabel = goodLabel; self.badLabel = badLabel; self.good = good; self.bad = bad; self.note = note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goodLabel = try c.decodeIfPresent(String.self, forKey: .goodLabel)
        badLabel = try c.decodeIfPresent(String.self, forKey: .badLabel)
        good = try c.decodeIfPresent([String].self, forKey: .good) ?? []
        bad = try c.decodeIfPresent([String].self, forKey: .bad) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}

/// Log lines, a code excerpt or a search that backs a step.
public struct IncidentAttachment: Codable, Equatable, Sendable {
    /// log, code, search or note.
    public var kind: String
    /// Where it came from: "orders-api · BillingClient · 10:41:03", "CustomerMapper.java (commit a3f9c1)".
    public var source: String?
    public var lines: [String] = []
    /// Code: path of the file (relative to the project folder, or absolute) and the line to open it at.
    public var file: String?
    public var line: Int?
    /// Code: line number of the first entry of `lines` (for line numbers and to mark `line`).
    public var startLine: Int?
    /// Link to the log search (Kibana) or another page.
    public var url: String?
    public var note: String?
    /// Logs: the original log documents exactly as the log search returned them (all fields), to send to another team.
    public var raw: [String]?
    /// Logs: ids to quote to another team, e.g. correlation_id, trace_id, request_id, tenant.
    public var ids: [String: String]?

    public init(kind: String, source: String? = nil, lines: [String] = [], file: String? = nil, line: Int? = nil,
                url: String? = nil, note: String? = nil) {
        self.kind = kind; self.source = source; self.lines = lines; self.file = file; self.line = line
        self.url = url; self.note = note
    }

    enum CodingKeys: String, CodingKey { case kind, source, lines, file, line, startLine = "start_line", url, note, raw, ids }
}

/// The failed payload next to the last good one of the same kind, field by field.
public struct IncidentPayloadDiff: Codable, Equatable, Sendable {
    public var goodLabel: String?
    public var badLabel: String?
    public var note: String?
    public var fields: [IncidentDiffField] = []

    enum CodingKeys: String, CodingKey { case goodLabel = "good_label", badLabel = "bad_label", note, fields }

    public init(goodLabel: String? = nil, badLabel: String? = nil, note: String? = nil, fields: [IncidentDiffField] = []) {
        self.goodLabel = goodLabel; self.badLabel = badLabel; self.note = note; self.fields = fields
    }
}

public struct IncidentDiffField: Codable, Equatable, Sendable {
    public var field: String
    public var good: String?
    public var bad: String?
    public var note: String?
    /// The difference matters for the failure (highlighted).
    public var key: Bool?

    public init(field: String, good: String? = nil, bad: String? = nil, note: String? = nil, key: Bool? = nil) {
        self.field = field; self.good = good; self.bad = bad; self.note = note; self.key = key
    }
}

/// A log source nobody could read yet, what it would settle, and a ready request for its owners.
public struct IncidentMissing: Codable, Equatable, Sendable {
    public var source: String
    public var why: String?
    public var request: String?

    public init(source: String, why: String? = nil, request: String? = nil) {
        self.source = source; self.why = why; self.request = request
    }
}

public enum IncidentHypothesisStatus: String, Codable, CaseIterable, Sendable {
    case testing, leading, confirmed, needsData = "needs_data", ruledOut = "ruled_out"

    public static func parse(_ s: String?) -> IncidentHypothesisStatus {
        guard let s = s?.lowercased().replacingOccurrences(of: " ", with: "_") else { return .testing }
        return IncidentHypothesisStatus(rawValue: s) ?? .testing
    }

    /// Label in the app (simple English).
    public var label: String {
        switch self {
        case .testing: return "testing"
        case .leading: return "leading"
        case .confirmed: return "confirmed"
        case .needsData: return "needs more data"
        case .ruledOut: return "ruled out"
        }
    }
}

/// A guess about the cause, tested by one thread.
public struct IncidentHypothesis: Codable, Equatable, Identifiable, Sendable {
    public var id: String { label }
    /// "1", "2", "3"… (shown as Guess 1); the same label replaces the guess.
    public var label: String
    public var title: String
    /// 0–100.
    public var confidence: Int
    public var status: IncidentHypothesisStatus
    /// What the thread is doing or found last.
    public var note: String?
    public var threadId: String?

    enum CodingKeys: String, CodingKey { case label, title, confidence, status, note, threadId = "thread_id" }

    public init(label: String, title: String, confidence: Int = 0, status: IncidentHypothesisStatus = .testing,
                note: String? = nil, threadId: String? = nil) {
        self.label = label; self.title = title; self.confidence = confidence; self.status = status
        self.note = note; self.threadId = threadId
    }
}
