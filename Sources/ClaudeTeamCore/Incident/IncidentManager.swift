import Foundation
import Combine

/// Incidents of one project: lifecycle (open from Jira, reopen by key, hide, delete) and the `incident_*` tools
/// the orchestrator and its threads call to record findings.
@MainActor
public final class IncidentManager: ObservableObject {
    @Published public private(set) var incidents: [Incident] = []

    public let projectId: String
    private let store: IncidentStore

    /// Tool names handled here (all sessions; `incident_open` is orchestrator only, checked by `AppRouter`).
    public static let toolNames: Set<String> = [
        "incident_open", "incident_update", "incident_step", "incident_hypothesis", "incident_read",
    ]

    // Limits so one call cannot flood the database or the panel.
    static let maxText = 2000
    static let maxLines = 60
    static let maxLineLength = 500
    static let maxAttachments = 10
    static let maxSteps = 30
    static let maxHypotheses = 8
    static let maxChain = 10
    static let maxDiffFields = 40
    static let maxMissing = 6

    public init(projectId: String, store: IncidentStore) {
        self.projectId = projectId
        self.store = store
        reload()
    }

    public func reload() {
        incidents = (try? store.list(projectId: projectId)) ?? []
    }

    public func incident(_ id: String) -> Incident? { incidents.first { $0.id == id } }

    /// Incident a thread was started for (spawn_thread incident_id).
    public func incident(forThread threadId: String) -> Incident? {
        incidents.first { $0.data.threadIds.contains(threadId) }
    }

    /// Shown in the sidebar: not removed from the list, newest first.
    public var visible: [Incident] { incidents.filter { !$0.hidden } }

    // MARK: - Lifecycle

    /// Latest incident of a Jira key, hidden or not.
    public func existing(jiraKey: String) -> Incident? {
        incidents.filter { $0.jiraKey?.caseInsensitiveCompare(jiraKey) == .orderedSame }
            .max { $0.createdAt < $1.createdAt }
    }

    /// Open the incident of this key, or a new one. An existing one comes back to the list and to "investigating",
    /// with everything found before. `reopened` is true when it existed.
    @discardableResult
    public func open(jiraKey: String?, title: String, source: String? = nil, jiraURL: String? = nil) -> (incident: Incident, reopened: Bool) {
        let key = Self.clean(jiraKey)
        if let key, var i = existing(jiraKey: key) {
            i.hidden = false
            i.status = .investigating
            if i.data.source == nil { i.data.source = Self.clean(source) }
            if i.data.jiraURL == nil { i.data.jiraURL = Self.clean(jiraURL) }
            save(i)
            return (incident(i.id) ?? i, true)
        }
        return (create(jiraKey: key, title: title, source: source, jiraURL: jiraURL), false)
    }

    /// A new investigation of the same key: earlier ones stay in the database (hidden), as history.
    @discardableResult
    public func startFresh(jiraKey: String?, title: String, source: String? = nil, jiraURL: String? = nil) -> Incident {
        if let key = Self.clean(jiraKey) {
            for var old in incidents where old.jiraKey?.caseInsensitiveCompare(key) == .orderedSame && !old.hidden {
                old.hidden = true
                save(old)
            }
        }
        return create(jiraKey: Self.clean(jiraKey), title: title, source: source, jiraURL: jiraURL)
    }

    private func create(jiraKey: String?, title: String, source: String?, jiraURL: String?) -> Incident {
        var data = IncidentData()
        data.source = Self.clean(source)
        data.jiraURL = Self.clean(jiraURL)
        let t = Self.clean(title) ?? jiraKey ?? "Incident"
        let i = Incident(projectId: projectId, jiraKey: jiraKey, title: Self.cut(t, 300), data: data)
        try? store.insert(i)
        incidents.insert(i, at: 0)
        return i
    }

    public func setHidden(_ id: String, _ hidden: Bool) { change(id) { $0.hidden = hidden } }

    public func setStatus(_ id: String, _ status: IncidentStatus) {
        change(id) { i in
            if status == .solved && i.status != .solved { i.data.solvedAt = Date() }
            i.status = status
        }
    }

    /// One label picked in the Incident tab; nil value clears the field.
    public func setLabel(_ id: String, field: String, value: String?) {
        change(id) { i in
            if let v = Self.clean(value) { i.data.classification[field] = Self.cut(v, 60) } else { i.data.classification[field] = nil }
        }
    }

    /// Deletes it for good (the database row).
    public func delete(_ id: String) {
        try? store.delete(id: id)
        incidents.removeAll { $0.id == id }
    }

    /// A thread was started for this incident: its calls default to it.
    /// Max characters of one clue (a query result or a log excerpt pasted by the user).
    public static let maxClueText = 30_000
    static let maxClues = 30

    /// Evidence the user adds by hand. nil when the text is empty or the incident is gone.
    @discardableResult
    public func addClue(_ id: String, kind: IncidentClueKind, title: String?, source: String?, text: String) -> IncidentClue? {
        guard incident(id) != nil, let t = Self.clean(text) else { return nil }
        let clue = IncidentClue(kind: kind, title: Self.clean(title).map { Self.cut($0, 200) },
                                source: Self.clean(source).map { Self.cut($0, 100) }, text: Self.cut(t, Self.maxClueText))
        change(id) { i in
            i.data.clues.append(clue)
            if i.data.clues.count > Self.maxClues { i.data.clues.removeFirst(i.data.clues.count - Self.maxClues) }
        }
        return clue
    }

    public func removeClue(_ id: String, clueId: String) {
        change(id) { $0.data.clues.removeAll { $0.id == clueId } }
    }

    public func link(threadId: String, incidentId: String) {
        change(incidentId) { if !$0.data.threadIds.contains(threadId) { $0.data.threadIds.append(threadId) } }
    }

    private func change(_ id: String, _ body: (inout Incident) -> Void) {
        guard var i = incident(id) else { return }
        body(&i)
        save(i)
    }

    private func save(_ i: Incident) {
        var i = i
        i.updatedAt = Date()
        try? store.save(i)
        if let k = incidents.firstIndex(where: { $0.id == i.id }) { incidents[k] = i } else { incidents.insert(i, at: 0) }
    }

    // MARK: - Tools

    /// Handles an `incident_*` call. nil = not an incident tool.
    public func handle(method: String, params: JSONValue, caller: String) -> Result<JSONValue, AppSocketError>? {
        guard Self.toolNames.contains(method) else { return nil }
        if method == "incident_open" { return openTool(params) }
        guard let id = target(params, caller: caller) else {
            return .failure(AppSocketError("No incident for this call: pass incident_id (the orchestrator gets it from incident_open or the [incident …] message)."))
        }
        guard incident(id) != nil else { return .failure(AppSocketError("unknown incident_id \(id)")) }
        switch method {
        case "incident_update": update(id, params)
        case "incident_step":
            guard let order = params["order"]?.intValue, order > 0 else {
                return .failure(AppSocketError("order (1, 2, 3… along the path) is required"))
            }
            guard step(id, order: order, params) else { return .failure(AppSocketError("title is required for a new step")) }
        case "incident_hypothesis":
            guard let label = Self.clean(params["label"]?.stringValue) else {
                return .failure(AppSocketError("label (1, 2, 3…) is required"))
            }
            guard hypothesis(id, label: label, params, caller: caller) else {
                return .failure(AppSocketError("title is required for a new guess"))
            }
        default: break
        }
        return .success(snapshot(incident(id)!, full: method == "incident_read"))
    }

    /// incident_id of the call; else the caller's incident (a thread), else the only incident under investigation.
    private func target(_ params: JSONValue, caller: String) -> String? {
        if let id = Self.clean(params["incident_id"]?.stringValue) { return id }
        if let i = incident(forThread: caller) { return i.id }
        let open = incidents.filter { $0.status == .investigating && !$0.hidden }
        return open.count == 1 ? open[0].id : nil
    }

    private func openTool(_ params: JSONValue) -> Result<JSONValue, AppSocketError> {
        let key = Self.clean(params["jira_key"]?.stringValue)
        guard let title = Self.clean(params["title"]?.stringValue) ?? key else {
            return .failure(AppSocketError("title or jira_key is required"))
        }
        let r = open(jiraKey: key, title: title, source: params["source"]?.stringValue)
        if let c = Self.clean(params["correlation_id"]?.stringValue) { change(r.incident.id) { $0.data.correlationId = c } }
        var out = snapshot(incident(r.incident.id) ?? r.incident, full: r.reopened).objectValue ?? [:]
        out["reopened"] = .bool(r.reopened)
        return .success(.object(out))
    }

    private func update(_ id: String, _ p: JSONValue) {
        change(id) { i in
            if let t = Self.clean(p["title"]?.stringValue) { i.title = Self.cut(t, 300) }
            if let s = p["status"]?.stringValue, let st = IncidentStatus(rawValue: s) {
                if st == .solved && i.status != .solved { i.data.solvedAt = Date() }
                i.status = st
            }
            if let o = p["classification"]?.objectValue {
                for (k, v) in o.prefix(20) {
                    guard let field = Self.clean(k) else { continue }
                    i.data.classification[Self.cut(field, 60)] = Self.clean(v.stringValue).map { Self.cut($0, 60) }
                }
            }
            if let v = p["classification_note"]?.stringValue { i.data.classificationNote = Self.clean(v).map { Self.cut($0, 1000) } }
            if let v = p["note_path"]?.stringValue { i.data.notePath = Self.clean(v).map { Self.cut($0, 500) } }
            if let v = p["root_cause"]?.stringValue { i.data.rootCause = Self.clean(v).map { Self.cut($0, Self.maxText) } }
            if let v = p["headline"]?.stringValue { i.data.headline = Self.clean(v).map { Self.cut($0, 200) } }
            if let v = p["confidence"]?.intValue { i.data.confidence = min(100, max(0, v)) }
            if let v = p["reproduced"]?.boolValue { i.data.reproduced = v }
            if let v = p["impact"]?.stringValue { i.data.impact = Self.clean(v).map { Self.cut($0, 200) } }
            if let v = p["source"]?.stringValue { i.data.source = Self.clean(v) }
            if let v = p["correlation_id"]?.stringValue { i.data.correlationId = Self.clean(v) }
            if let arr = p["chain"]?.arrayValue {
                i.data.chain = arr.prefix(Self.maxChain).compactMap { l in
                    guard let text = Self.clean(l["text"]?.stringValue) else { return nil }
                    return IncidentChainLink(kind: Self.cut(Self.clean(l["kind"]?.stringValue) ?? "", 20),
                                             text: Self.cut(text, 200), step: l["step"]?.intValue)
                }
            }
            if let d = p["payload_diff"] {
                if d.isNull {
                    i.data.payloadDiff = nil
                } else {
                    let fields: [IncidentDiffField] = (d["fields"]?.arrayValue ?? []).prefix(Self.maxDiffFields).compactMap { f in
                        guard let name = Self.clean(f["field"]?.stringValue) else { return nil }
                        return IncidentDiffField(field: Self.cut(name, 120), good: Self.value(f["good"]), bad: Self.value(f["bad"]),
                                                 note: Self.clean(f["note"]?.stringValue).map { Self.cut($0, 300) },
                                                 key: f["key"]?.boolValue)
                    }
                    i.data.payloadDiff = IncidentPayloadDiff(goodLabel: Self.clean(d["good_label"]?.stringValue),
                                                             badLabel: Self.clean(d["bad_label"]?.stringValue),
                                                             note: Self.clean(d["note"]?.stringValue).map { Self.cut($0, Self.maxText) },
                                                             fields: fields)
                }
            }
            if let arr = p["missing"]?.arrayValue {
                i.data.missing = arr.prefix(Self.maxMissing).compactMap { m in
                    guard let s = Self.clean(m["source"]?.stringValue) else { return nil }
                    return IncidentMissing(source: Self.cut(s, 200),
                                           why: Self.clean(m["why"]?.stringValue).map { Self.cut($0, Self.maxText) },
                                           request: Self.clean(m["request"]?.stringValue).map { Self.cut($0, 4000) })
                }
            }
        }
    }

    private func step(_ id: String, order: Int, _ p: JSONValue) -> Bool {
        guard let i = incident(id) else { return false }
        let existing = i.data.steps.first { $0.order == order }
        guard let title = Self.clean(p["title"]?.stringValue) ?? existing?.title else { return false }
        var s = existing ?? IncidentStep(order: order, title: title)
        s.title = Self.cut(title, 300)
        if let v = p["time"]?.stringValue { s.time = Self.clean(v).map { Self.cut($0, 40) } }
        if let v = p["label"]?.stringValue { s.label = Self.clean(v).map { Self.cut($0, 40) } }
        if let v = p["status"]?.stringValue { s.status = IncidentStepStatus.parse(v) }
        if let v = p["result"]?.stringValue { s.result = Self.clean(v).map { Self.cut($0, 60) } }
        if let v = p["detail"]?.stringValue { s.detail = Self.clean(v).map { Self.cut($0, Self.maxText) } }
        if let arr = p["attachments"]?.arrayValue {
            let new = arr.compactMap(Self.attachment)
            s.attachments = Array(((p["append"]?.boolValue == true ? s.attachments : []) + new).prefix(Self.maxAttachments))
        }
        change(id) { inc in
            inc.data.steps.removeAll { $0.order == order }
            inc.data.steps.append(s)
            inc.data.steps.sort { $0.order < $1.order }
            if inc.data.steps.count > Self.maxSteps { inc.data.steps = Array(inc.data.steps.prefix(Self.maxSteps)) }
        }
        return true
    }

    static func attachment(_ a: JSONValue) -> IncidentAttachment? {
        var lines: [String] = []
        if let arr = a["lines"]?.arrayValue {
            lines = arr.compactMap { $0.stringValue }
        } else if let s = a["lines"]?.stringValue ?? a["text"]?.stringValue {
            lines = s.components(separatedBy: "\n")
        }
        lines = lines.prefix(maxLines).map { cut($0, maxLineLength) }
        let kind = clean(a["kind"]?.stringValue)?.lowercased() ?? (a["file"] != nil ? "code" : "log")
        let file = clean(a["file"]?.stringValue)
        guard !lines.isEmpty || file != nil || clean(a["note"]?.stringValue) != nil else { return nil }
        var url = clean(a["url"]?.stringValue)
        if let u = url, !(u.lowercased().hasPrefix("https://") || u.lowercased().hasPrefix("http://")) { url = nil }
        var att = IncidentAttachment(kind: cut(kind, 20), source: clean(a["source"]?.stringValue).map { cut($0, 200) },
                                     lines: lines, file: file, line: a["line"]?.intValue,
                                     url: url, note: clean(a["note"]?.stringValue).map { cut($0, maxText) })
        att.startLine = a["start_line"]?.intValue
        return att
    }

    private func hypothesis(_ id: String, label: String, _ p: JSONValue, caller: String) -> Bool {
        guard let i = incident(id) else { return false }
        let label = Self.normalizeLabel(label)
        let existing = i.data.hypotheses.first { $0.label == label }
        guard let title = Self.clean(p["title"]?.stringValue) ?? existing?.title else { return false }
        var h = existing ?? IncidentHypothesis(label: label, title: title)
        h.title = Self.cut(title, 300)
        if let v = p["confidence"]?.intValue { h.confidence = min(100, max(0, v)) }
        if let v = p["status"]?.stringValue { h.status = IncidentHypothesisStatus.parse(v) }
        if let v = p["note"]?.stringValue { h.note = Self.clean(v).map { Self.cut($0, 400) } }
        if let t = Self.clean(p["thread_id"]?.stringValue) {
            h.threadId = t
        } else if h.threadId == nil, !ThreadIdentity.isOrchestrator(caller) {
            h.threadId = caller
        }
        change(id) { inc in
            if let k = inc.data.hypotheses.firstIndex(where: { $0.label == label }) {
                inc.data.hypotheses[k] = h
            } else if inc.data.hypotheses.count < Self.maxHypotheses {
                inc.data.hypotheses.append(h)
            }
            inc.data.hypotheses.sort { ($0.label.count, $0.label) < ($1.label.count, $1.label) }
        }
        return true
    }

    /// What a tool call returns: the incident id and state (everything for incident_read / a reopened incident).
    public func snapshot(_ i: Incident, full: Bool) -> JSONValue {
        var o: [String: JSONValue] = [
            "incident_id": .string(i.id), "title": .string(i.title), "status": .string(i.status.rawValue),
        ]
        if let k = i.jiraKey { o["jira_key"] = .string(k) }
        if full {
            if let data = try? JSONEncoder().encode(i.data), let v = try? JSONDecoder().decode(JSONValue.self, from: data) {
                o["findings"] = v
            }
        } else {
            o["steps"] = .number(Double(i.data.steps.count))
            if !i.data.clues.isEmpty { o["clues_from_user"] = .number(Double(i.data.clues.count)) }
            o["guesses"] = .array(i.data.hypotheses.map { h in
                ["label": .string(h.label), "status": .string(h.status.rawValue), "confidence": .number(Double(h.confidence))]
            })
        }
        return .object(o)
    }

    // MARK: - Helpers

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// "Guess 2", "H2", "h2" and "2" are the same guess.
    static func normalizeLabel(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("guess") { t = String(t.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
        if t.count > 1, t.first == "H" || t.first == "h", t.dropFirst().allSatisfy(\.isNumber) { t = String(t.dropFirst()) }
        return cut(t.isEmpty ? s : t, 10)
    }

    static func cut(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }

    /// A diff cell: strings as they are, other JSON compact (numbers, objects), null as "(none)".
    static func value(_ v: JSONValue?) -> String? {
        guard let v else { return nil }
        if v.isNull { return "(none)" }
        if let s = v.stringValue { return cut(s, 300) }
        return cut(v.compactString(), 300)
    }
}
