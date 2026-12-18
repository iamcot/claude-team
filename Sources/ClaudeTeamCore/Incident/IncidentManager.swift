import Foundation
import Combine

/// Incidents of every project (one list for the whole app, so switching projects keeps them): lifecycle (open from Jira, reopen by key, hide, delete) and the `incident_*` tools
/// the orchestrator and its threads call to record findings.
@MainActor
public final class IncidentManager: ObservableObject {
    @Published public private(set) var incidents: [Incident] = []

    /// Project new incidents belong to when the caller names none (the project they were investigated from).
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
    /// Raw log documents are kept whole, so another team can search for them.
    static let maxRawLines = 40
    static let maxRawLength = 8000
    static let maxAttachments = 10
    static let maxSteps = 30
    static let maxHypotheses = 8
    static let maxChain = 10
    static let maxDiffFields = 40
    static let maxMissing = 6
    static let maxChecks = 10

    public init(projectId: String, store: IncidentStore) {
        self.projectId = projectId
        self.store = store
        reload()
    }

    public func reload() {
        incidents = (try? store.listAll()) ?? []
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
    public func open(jiraKey: String?, title: String, source: String? = nil, jiraURL: String? = nil,
                     projectId: String? = nil) -> (incident: Incident, reopened: Bool) {
        let key = Self.clean(jiraKey)
        if let key, var i = existing(jiraKey: key) {
            i.hidden = false
            i.status = .investigating
            if i.data.source == nil { i.data.source = Self.clean(source) }
            if i.data.jiraURL == nil { i.data.jiraURL = Self.clean(jiraURL) }
            save(i)
            return (incident(i.id) ?? i, true)
        }
        return (create(jiraKey: key, title: title, source: source, jiraURL: jiraURL, projectId: projectId), false)
    }

    /// A new investigation of the same key: earlier ones stay in the database (hidden), as history.
    @discardableResult
    public func startFresh(jiraKey: String?, title: String, source: String? = nil, jiraURL: String? = nil,
                           projectId: String? = nil) -> Incident {
        if let key = Self.clean(jiraKey) {
            for var old in incidents where old.jiraKey?.caseInsensitiveCompare(key) == .orderedSame && !old.hidden {
                old.hidden = true
                save(old)
            }
        }
        return create(jiraKey: Self.clean(jiraKey), title: title, source: source, jiraURL: jiraURL, projectId: projectId)
    }

    private func create(jiraKey: String?, title: String, source: String?, jiraURL: String?, projectId: String?) -> Incident {
        var data = IncidentData()
        data.source = Self.clean(source)
        data.jiraURL = Self.clean(jiraURL)
        let t = Self.clean(title) ?? jiraKey ?? "Incident"
        let i = Incident(projectId: projectId ?? self.projectId, jiraKey: jiraKey, title: Self.cut(t, 300), data: data)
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

    /// Removes the clue and the path steps made from it.
    public func removeClue(_ id: String, clueId: String) {
        change(id) { i in
            i.data.clues.removeAll { $0.id == clueId }
            for s in i.data.steps.filter({ $0.clueId == clueId }).sorted(by: { $0.order > $1.order }) {
                Self.removeStep(&i.data, order: s.order)
            }
        }
    }

    /// "Add to path": the clue becomes a step right after step `after` (0 = first); later steps move down one.
    @discardableResult
    public func addClueToPath(_ id: String, clueId: String, after: Int) -> Int? {
        guard let i = incident(id), let c = i.data.clues.first(where: { $0.id == clueId }) else { return nil }
        if let s = i.data.steps.first(where: { $0.clueId == clueId }) { return s.order }
        let order = max(1, min(after + 1, (i.data.steps.map(\.order).max() ?? 0) + 1))
        let title = c.title ?? c.source.map { "Reply from \($0)" } ?? c.kind.label
        var step = IncidentStep(order: order, title: Self.cut(title, 300), clueId: c.id, team: c.source)
        step.label = Self.cut(c.title ?? c.source ?? c.kind.label, 24)
        change(id) { inc in
            Self.insertStep(&inc.data, step)
        }
        return order
    }

    /// "Remove from path": the step goes, later steps move up one, the clue stays.
    public func removeStep(_ id: String, order: Int) {
        change(id) { Self.removeStep(&$0.data, order: order) }
    }

    /// Puts the step at its order, moving that step and the ones after it down one (chain links follow).
    static func insertStep(_ d: inout IncidentData, _ step: IncidentStep) {
        for k in d.steps.indices where d.steps[k].order >= step.order { d.steps[k].order += 1 }
        for k in d.chain.indices { if let s = d.chain[k].step, s >= step.order { d.chain[k].step = s + 1 } }
        d.steps.append(step)
        d.steps.sort { $0.order < $1.order }
        if d.steps.count > maxSteps { d.steps = Array(d.steps.prefix(maxSteps)) }
    }

    static func removeStep(_ d: inout IncidentData, order: Int) {
        guard d.steps.contains(where: { $0.order == order }) else { return }
        d.steps.removeAll { $0.order == order }
        for k in d.steps.indices where d.steps[k].order > order { d.steps[k].order -= 1 }
        for k in d.chain.indices {
            guard let s = d.chain[k].step else { continue }
            d.chain[k].step = s == order ? nil : (s > order ? s - 1 : s)
        }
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
    /// `projectId`: the caller's project (new incidents belong to it; a call without incident_id only guesses among its incidents).
    public func handle(method: String, params: JSONValue, caller: String, projectId: String? = nil) -> Result<JSONValue, AppSocketError>? {
        guard Self.toolNames.contains(method) else { return nil }
        if method == "incident_open" { return openTool(params, projectId: projectId) }
        guard let id = target(params, caller: caller, projectId: projectId) else {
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
    private func target(_ params: JSONValue, caller: String, projectId: String?) -> String? {
        if let id = Self.clean(params["incident_id"]?.stringValue) { return id }
        if let i = incident(forThread: caller) { return i.id }
        let pid = projectId ?? self.projectId
        let open = incidents.filter { $0.status == .investigating && !$0.hidden && $0.projectId == pid }
        return open.count == 1 ? open[0].id : nil
    }

    private func openTool(_ params: JSONValue, projectId: String?) -> Result<JSONValue, AppSocketError> {
        let key = Self.clean(params["jira_key"]?.stringValue)
        guard let title = Self.clean(params["title"]?.stringValue) ?? key else {
            return .failure(AppSocketError("title or jira_key is required"))
        }
        let r = open(jiraKey: key, title: title, source: params["source"]?.stringValue, projectId: projectId)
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
            if let arr = p["checks"]?.arrayValue {
                i.data.checks = arr.prefix(Self.maxChecks).compactMap { c in
                    guard let claim = Self.clean(c["claim"]?.stringValue) else { return nil }
                    return IncidentCheck(claim: Self.cut(claim, 300),
                                         verdict: IncidentCheckVerdict.parse(c["verdict"]?.stringValue),
                                         evidence: Self.clean(c["evidence"]?.stringValue).map { Self.cut($0, 400) })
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
        if p["remove"]?.boolValue == true {
            removeStep(id, order: order)
            return true
        }
        guard let i = incident(id) else { return false }
        let insert = p["insert"]?.boolValue == true
        let clue = Self.clean(p["clue_id"]?.stringValue).flatMap { cid in i.data.clues.first { $0.id == cid } }
        let existing = insert ? nil : i.data.steps.first { $0.order == order }
        guard let title = Self.clean(p["title"]?.stringValue) ?? existing?.title ?? clue?.title else { return false }
        var s = existing ?? IncidentStep(order: order, title: title)
        if let clue {
            s.clueId = clue.id
            if s.team == nil { s.team = clue.source.map { Self.cut($0, 40) } }
        }
        if let v = p["team"]?.stringValue { s.team = Self.clean(v).map { Self.cut($0, 40) } }
        s.title = Self.cut(title, 300)
        if let v = p["time"]?.stringValue { s.time = Self.clean(v).map { Self.cut($0, 40) } }
        if let v = p["label"]?.stringValue { s.label = Self.clean(v).map { Self.cut($0, 40) } }
        if let v = p["status"]?.stringValue { s.status = IncidentStepStatus.parse(v) }
        if let v = p["result"]?.stringValue { s.result = Self.clean(v).map { Self.cut($0, 60) } }
        if let v = p["detail"]?.stringValue { s.detail = Self.clean(v).map { Self.cut($0, Self.maxText) } }
        if let v = p["started_at"]?.stringValue { s.startedAt = Self.clean(v).map { Self.cut($0, 40) } }
        if let v = p["ended_at"]?.stringValue { s.endedAt = Self.clean(v).map { Self.cut($0, 40) } }
        if let c = p["compare"] { s.compare = c.isNull ? nil : Self.compare(c) }
        if let t = p["toggle"] {
            if t.isNull {
                s.toggle = nil
            } else if let name = Self.clean(t["name"]?.stringValue) {
                func field(_ k: String, _ n: Int) -> String? {
                    Self.clean(t[k]?.stringValue ?? t[k]?.boolValue.map { $0 ? "true" : "false" }).map { Self.cut($0, n) }
                }
                s.toggle = IncidentToggle(name: Self.cut(name, 120), value: field("value", 60), previous: field("previous", 60),
                                          scope: field("scope", 120), repo: field("repo", 120), commit: field("commit", 80),
                                          author: field("author", 80))
                // The time of the change is the toggle's `at` when the call has no started_at of its own.
                if p["started_at"] == nil, let at = field("at", 40) { s.startedAt = at }
                if s.label == nil, let tg = s.toggle { s.label = Self.cut("\(tg.name) \(tg.badge)", 40) }
            }
        }
        if let arr = p["attachments"]?.arrayValue {
            let new = arr.compactMap(Self.attachment)
            s.attachments = Array(((p["append"]?.boolValue == true ? s.attachments : []) + new).prefix(Self.maxAttachments))
        }
        if insert {
            change(id) { Self.insertStep(&$0.data, s) }
            return true
        }
        change(id) { inc in
            inc.data.steps.removeAll { $0.order == order }
            inc.data.steps.append(s)
            inc.data.steps.sort { $0.order < $1.order }
            if inc.data.steps.count > Self.maxSteps { inc.data.steps = Array(inc.data.steps.prefix(Self.maxSteps)) }
        }
        return true
    }

    /// Lines of one side of a log comparison: a list, or one text with a line per entry.
    static func logLines(_ v: JSONValue?) -> [String] {
        var lines: [String] = []
        if let arr = v?.arrayValue {
            lines = arr.compactMap { $0.stringValue ?? ($0.isNull ? nil : $0.compactString()) }
        } else if let s = v?.stringValue {
            lines = s.components(separatedBy: "\n")
        }
        return lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(maxLines).map { cut($0, maxLineLength) }
    }

    static func compare(_ c: JSONValue) -> IncidentLogCompare? {
        let good = logLines(c["good"]), bad = logLines(c["bad"])
        guard !good.isEmpty || !bad.isEmpty else { return nil }
        return IncidentLogCompare(goodLabel: clean(c["good_label"]?.stringValue).map { cut($0, 120) },
                                  badLabel: clean(c["bad_label"]?.stringValue).map { cut($0, 120) },
                                  good: good, bad: bad,
                                  note: clean(c["note"]?.stringValue).map { cut($0, maxText) })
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
        var raw: [String] = []
        if let arr = a["raw"]?.arrayValue {
            raw = arr.compactMap { $0.stringValue ?? ($0.isNull ? nil : $0.compactString()) }
        } else if let s = a["raw"]?.stringValue {
            raw = s.components(separatedBy: "\n")
        }
        raw = raw.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(maxRawLines).map { cut($0, maxRawLength) }
        guard !lines.isEmpty || !raw.isEmpty || file != nil || clean(a["note"]?.stringValue) != nil else { return nil }
        var url = clean(a["url"]?.stringValue)
        if let u = url, !(u.lowercased().hasPrefix("https://") || u.lowercased().hasPrefix("http://")) { url = nil }
        var att = IncidentAttachment(kind: cut(kind, 20), source: clean(a["source"]?.stringValue).map { cut($0, 200) },
                                     lines: lines, file: file, line: a["line"]?.intValue,
                                     url: url, note: clean(a["note"]?.stringValue).map { cut($0, maxText) })
        att.startLine = a["start_line"]?.intValue
        if !raw.isEmpty { att.raw = raw }
        var ids: [String: String] = [:]
        for (k, v) in (a["ids"]?.objectValue ?? [:]).prefix(10) {
            if let key = clean(k), let val = clean(v.stringValue ?? (v.isNull ? nil : v.compactString())) { ids[cut(key, 40)] = cut(val, 200) }
        }
        // Ids the thread did not list but the log lines carry (correlation id, trace id…).
        if kind == "log" { for (k, v) in LogIds.extract(raw.isEmpty ? lines : raw) where ids[k] == nil { ids[k] = cut(v, 200) } }
        if !ids.isEmpty { att.ids = ids }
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
