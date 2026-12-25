import XCTest
@testable import ClaudeTeamCore

@MainActor
final class IncidentTests: XCTestCase {
    private func makeManager() throws -> (IncidentManager, IncidentStore, Project) {
        let db = try Database(path: ":memory:")
        try db.migrate(Schema.migrations)
        let p = Project(name: "Orders", folder: "/tmp/orders")
        try ProjectStore(db: db).insert(p)
        let store = IncidentStore(db: db)
        return (IncidentManager(projectId: p.id, store: store), store, p)
    }

    func testOpenReopensSameKeyWithFindings() throws {
        let (m, store, _) = try makeManager()
        let first = m.open(jiraKey: "ABC-19", title: "Sending to Billing fails", source: "ServiceNow INC1")
        XCTAssertFalse(first.reopened)
        _ = m.handle(method: "incident_update", params: ["incident_id": .string(first.incident.id), "root_cause": "Date format", "confidence": 80],
                     caller: "orch:x")
        m.setHidden(first.incident.id, true)
        m.setStatus(first.incident.id, .solved)
        XCTAssertTrue(m.visible.isEmpty)

        let again = m.open(jiraKey: "abc-19", title: "Other title")
        XCTAssertTrue(again.reopened)
        XCTAssertEqual(again.incident.id, first.incident.id)
        XCTAssertFalse(again.incident.hidden)
        XCTAssertEqual(again.incident.status, .investigating)
        XCTAssertEqual(again.incident.data.rootCause, "Date format")
        XCTAssertEqual(try store.get(id: first.incident.id)?.data.confidence, 80)
        XCTAssertEqual(try store.get(id: first.incident.id)?.data.source, "ServiceNow INC1")
    }

    func testStartFreshKeepsOldAsHidden() throws {
        let (m, _, _) = try makeManager()
        let old = m.open(jiraKey: "ABC-1", title: "A").incident
        let new = m.startFresh(jiraKey: "ABC-1", title: "A")
        XCTAssertNotEqual(old.id, new.id)
        XCTAssertEqual(m.incidents.count, 2)
        XCTAssertEqual(m.visible.map(\.id), [new.id])
        XCTAssertEqual(m.existing(jiraKey: "ABC-1")?.id, new.id)
    }

    func testDeleteRemovesForGood() throws {
        let (m, store, _) = try makeManager()
        let i = m.open(jiraKey: "ABC-2", title: "B").incident
        m.delete(i.id)
        XCTAssertNil(try store.get(id: i.id))
        XCTAssertFalse(m.open(jiraKey: "ABC-2", title: "B").reopened)
    }

    func testStepsUpsertSortAndAttachments() throws {
        let (m, _, _) = try makeManager()
        let i = m.open(jiraKey: "ABC-3", title: "C").incident
        m.link(threadId: "t1", incidentId: i.id)
        // A linked thread may leave incident_id out.
        let r = m.handle(method: "incident_step", params: [
            "order": 3, "title": "Call Billing", "status": "failed", "result": "400",
            "attachments": [["kind": "log", "source": "orders-api", "lines": ["→ POST /v3/customers", "← 400"]],
                            ["kind": "code", "file": "src/CustomerMapper.java", "line": 42, "lines": ["x"], "url": "javascript:alert(1)"]],
        ], caller: "t1")
        guard case .success? = r else { return XCTFail("\(String(describing: r))") }
        _ = m.handle(method: "incident_step", params: ["order": 1, "title": "App submits", "status": "ok"], caller: "t1")
        _ = m.handle(method: "incident_step", params: ["order": 3, "status": "not found"], caller: "t1")
        let steps = m.incident(i.id)!.data.steps
        XCTAssertEqual(steps.map(\.order), [1, 3])
        XCTAssertEqual(steps[1].title, "Call Billing")
        XCTAssertEqual(steps[1].status, .notFound)
        XCTAssertEqual(steps[1].attachments.count, 2)
        XCTAssertEqual(steps[1].attachments[1].line, 42)
        XCTAssertNil(steps[1].attachments[1].url, "only http(s) links are kept")
        guard case .failure = m.handle(method: "incident_step", params: ["order": 9], caller: "t1")! else {
            return XCTFail("a new step needs a title")
        }
    }

    func testHypothesisLabelsAndThreadLink() throws {
        let (m, _, _) = try makeManager()
        let i = m.open(jiraKey: "ABC-4", title: "D").incident
        m.link(threadId: "t2", incidentId: i.id)
        _ = m.handle(method: "incident_hypothesis", params: ["label": "H2", "title": "Billing changed validation", "confidence": 30], caller: "t2")
        _ = m.handle(method: "incident_hypothesis", params: ["label": "Guess 2", "status": "ruled_out", "confidence": 150], caller: "t2")
        _ = m.handle(method: "incident_hypothesis", params: ["incident_id": .string(i.id), "label": "1", "title": "Our mapper"], caller: "orch:p")
        let hs = m.incident(i.id)!.data.hypotheses
        XCTAssertEqual(hs.map(\.label), ["1", "2"])
        XCTAssertEqual(hs[1].status, .ruledOut)
        XCTAssertEqual(hs[1].confidence, 100)
        XCTAssertEqual(hs[1].threadId, "t2")
        XCTAssertNil(hs[0].threadId)
    }

    func testUpdateFieldsAndDiff() throws {
        let (m, store, _) = try makeManager()
        let i = m.open(jiraKey: nil, title: "Sync job").incident
        // Only one incident under investigation: the orchestrator may leave the id out.
        _ = m.handle(method: "incident_update", params: [
            "reproduced": true, "impact": "37 customers",
            "chain": [["kind": "commit", "text": "a3f9c1", "step": 3], ["kind": "", "text": ""]],
            "payload_diff": ["good_label": "09:12", "bad_label": "10:41",
                             "fields": [["field": "dob", "good": "1985-04-02", "bad": "16/12/1990", "key": true],
                                        ["field": "channel", "good": .null, "bad": 5]]],
            "missing": [["source": "Billing logs", "why": "see validation", "request": "Please check 9b2e41c7"]],
        ], caller: "orch:p")
        let d = try XCTUnwrap(try store.get(id: i.id)).data
        XCTAssertEqual(d.reproduced, true)
        XCTAssertEqual(d.chain.count, 1)
        XCTAssertEqual(d.chain[0].step, 3)
        XCTAssertEqual(d.payloadDiff?.fields.map(\.field), ["dob", "channel"])
        XCTAssertEqual(d.payloadDiff?.fields[0].key, true)
        XCTAssertEqual(d.payloadDiff?.fields[1].good, "(none)")
        XCTAssertEqual(d.payloadDiff?.fields[1].bad, "5")
        XCTAssertEqual(d.missing.first?.request, "Please check 9b2e41c7")
    }

    func testNoTargetWithTwoOpenIncidents() throws {
        let (m, _, _) = try makeManager()
        _ = m.open(jiraKey: "A-1", title: "A")
        _ = m.open(jiraKey: "B-1", title: "B")
        guard case .failure = m.handle(method: "incident_update", params: ["impact": "x"], caller: "orch:p")! else {
            return XCTFail("ambiguous incident")
        }
        XCTAssertNil(m.handle(method: "spawn_thread", params: [:], caller: "orch:p"))
    }

    func testOpenToolAndReadReturnFindings() throws {
        let (m, _, _) = try makeManager()
        let r = m.handle(method: "incident_open", params: ["jira_key": "ABC-5", "title": "E", "correlation_id": "9b2e"], caller: "orch:p")
        guard case .success(let v)? = r, let id = v["incident_id"]?.stringValue else { return XCTFail() }
        XCTAssertEqual(v["reopened"]?.boolValue, false)
        guard case .success(let read)? = m.handle(method: "incident_read", params: ["incident_id": .string(id)], caller: "orch:p") else {
            return XCTFail()
        }
        XCTAssertEqual(read["findings"]?["correlation_id"]?.stringValue, "9b2e")
    }

    func testRequestReviewIsOrchestratorOnly() async {
        let router = AppRouter(broker: PermissionBroker())
        let r = await router.handle(method: "request_review", params: [:], threadId: "child-1")
        guard case .failure(let e) = r else { return XCTFail() }
        XCTAssertEqual(e.message, "not_allowed_for_role")
    }

    func testIncidentOpenIsOrchestratorOnly() async {
        let router = AppRouter(broker: PermissionBroker())
        let r = await router.handle(method: "incident_open", params: ["title": "x"], threadId: "child-1")
        guard case .failure(let e) = r else { return XCTFail() }
        XCTAssertEqual(e.message, "not_allowed_for_role")
    }

    func testCluesAreSavedAndSentToClaude() throws {
        let (m, store, _) = try makeManager()
        let i = m.open(jiraKey: "ABC-7", title: "Sync misses rows").incident
        XCTAssertNil(m.addClue(i.id, kind: .note, title: nil, source: nil, text: "   "))
        let c = try XCTUnwrap(m.addClue(i.id, kind: .reply, title: "validationResults", source: "Billing team", text: "status FAILED, errorCount 3"))
        XCTAssertEqual(try store.get(id: i.id)?.data.clues.first?.text, "status FAILED, errorCount 3")
        XCTAssertEqual(try store.get(id: i.id)?.data.clues.first?.kind, .reply)
        let prompt = IncidentPrompts.newClue(m.incident(i.id)!, c)
        XCTAssertTrue(prompt.contains("errorCount 3"))
        XCTAssertTrue(prompt.contains("from Billing team"))
        m.removeClue(i.id, clueId: c.id)
        XCTAssertTrue(m.incident(i.id)!.data.clues.isEmpty)
    }

    func testClueOnPathInsertsAndRemovesSteps() throws {
        let (m, _, _) = try makeManager()
        let i = m.open(jiraKey: "ABC-102", title: "Edit address fails").incident
        for n in 1...3 {
            _ = m.handle(method: "incident_step", params: ["incident_id": .string(i.id), "order": .number(Double(n)), "title": .string("Step \(n)")], caller: "orch:x")
        }
        _ = m.handle(method: "incident_update", params: ["incident_id": .string(i.id), "chain": [["kind": "log", "text": "a", "step": 3]]], caller: "orch:x")
        let c = try XCTUnwrap(m.addClue(i.id, kind: .reply, title: "Task cancelled", source: "Workflow team", text: "cleanup job cancelled it"))
        XCTAssertEqual(m.addClueToPath(i.id, clueId: c.id, after: 2), 3)
        var d = m.incident(i.id)!.data
        XCTAssertEqual(d.steps.map(\.title), ["Step 1", "Step 2", "Task cancelled", "Step 3"])
        XCTAssertEqual(d.steps.map(\.order), [1, 2, 3, 4])
        XCTAssertEqual(d.steps[2].team, "Workflow team")
        XCTAssertTrue(d.steps[2].isExternal)
        XCTAssertEqual(d.chain.first?.step, 4)
        // Adding again keeps one step.
        XCTAssertEqual(m.addClueToPath(i.id, clueId: c.id, after: 0), 3)
        m.removeStep(i.id, order: 3)
        d = m.incident(i.id)!.data
        XCTAssertEqual(d.steps.map(\.title), ["Step 1", "Step 2", "Step 3"])
        XCTAssertEqual(d.chain.first?.step, 3)
        XCTAssertEqual(d.clues.count, 1)

        // Claude inserts it with the tool; removing the clue removes its step.
        _ = m.handle(method: "incident_step", params: ["incident_id": .string(i.id), "order": 1, "insert": true,
                                                       "clue_id": .string(c.id), "label": "Cancelled", "status": "failed"], caller: "orch:x")
        d = m.incident(i.id)!.data
        XCTAssertEqual(d.steps.first?.title, "Task cancelled")
        XCTAssertEqual(d.steps.first?.team, "Workflow team")
        XCTAssertEqual(d.steps.count, 4)
        m.removeClue(i.id, clueId: c.id)
        XCTAssertEqual(m.incident(i.id)!.data.steps.map(\.title), ["Step 1", "Step 2", "Step 3"])
    }

    func testIncidentsAreListedForEveryProject() throws {
        let (m, store, p) = try makeManager()
        let a = m.open(jiraKey: "ABC-1", title: "A").incident
        let b = m.open(jiraKey: "ABC-2", title: "B", projectId: "other").incident
        XCTAssertEqual(a.projectId, p.id)
        XCTAssertEqual(b.projectId, "other")
        // A new manager (another project's view) sees both.
        let m2 = IncidentManager(projectId: "other", store: store)
        XCTAssertEqual(Set(m2.incidents.map(\.id)), [a.id, b.id])
        // Without incident_id a call only guesses among its own project's open incidents.
        let r = m.handle(method: "incident_update", params: ["headline": "x"], caller: "orch:x", projectId: "other")
        if case .failure = r! { XCTFail("expected the other project's only incident") }
        XCTAssertEqual(m.incident(b.id)?.data.headline, "x")
        XCTAssertNil(m.incident(a.id)?.data.headline)
    }

    func testRawLogsAndIdsAreKept() throws {
        let (m, _, _) = try makeManager()
        let i = m.open(jiraKey: "ABC-9", title: "Raw").incident
        _ = m.handle(method: "incident_step", params: [
            "incident_id": .string(i.id), "order": 1, "title": "Workflow tasks",
            "attachments": [["kind": "log", "lines": ["getAllTasks → 0 tasks"],
                             "raw": [#"{"msg":"getAllTasks","correlation_id":"c-1","tenant":"t1"}"#],
                             "ids": ["trace_id": "tr-1"]]],
        ], caller: "orch:x")
        let a = try XCTUnwrap(m.incident(i.id)?.data.steps.first?.attachments.first)
        XCTAssertEqual(a.raw?.count, 1)
        XCTAssertEqual(a.ids?["trace_id"], "tr-1")
        XCTAssertEqual(a.ids?["correlation_id"], "c-1")
        XCTAssertEqual(a.ids?["tenant"], "t1")
        XCTAssertTrue(IncidentPrompts.rawLogs(m.incident(i.id)!, step: m.incident(i.id)!.data.steps[0]).contains("order 1"))
    }

    func testToggleStepKeepsTimeAndBadge() throws {
        let (m, _, _) = try makeManager()
        let i = m.open(jiraKey: "ABC-102", title: "Toggle").incident
        for n in 1...2 {
            _ = m.handle(method: "incident_step", params: ["incident_id": .string(i.id), "order": .number(Double(n)), "title": .string("Step \(n)"),
                                                           "started_at": .string("2026-12-15T08:4\(n):00Z")], caller: "orch:x")
        }
        _ = m.handle(method: "incident_step", params: [
            "incident_id": .string(i.id), "order": 2, "insert": true, "title": "new_pricing switched OFF in eu1", "status": "warning",
            "toggle": ["name": "new_pricing", "value": "OFF", "previous": "ON", "scope": "eu1 / all tenants",
                       "repo": "landscape-config", "commit": "a1b2c3d", "at": "2026-12-15T08:40:30Z"],
        ], caller: "orch:x")
        let d = m.incident(i.id)!.data
        XCTAssertEqual(d.steps.map(\.order), [1, 2, 3])
        let t = try XCTUnwrap(d.steps[1].toggle)
        XCTAssertEqual(t.name, "new_pricing")
        XCTAssertEqual(t.isOn, false)
        XCTAssertEqual(t.badge, "OFF")
        XCTAssertEqual(d.steps[1].startedAt, "2026-12-15T08:40:30Z")
        XCTAssertEqual(d.steps[1].label, "new_pricing OFF")
        // The timeline places it between the two steps.
        let bars = IncidentTimeline.bars(d.steps)
        XCTAssertEqual(bars.map(\.order), [1, 2, 3])
        XCTAssertTrue(bars[1].start > bars[0].start && bars[1].start < bars[2].start)
        XCTAssertEqual(IncidentToggle(name: "x", value: "2").badge, "2")
        XCTAssertTrue(IncidentPrompts.threadBrief(incidentId: "i").contains("toggle"))
    }

    func testSchemeLabelsAndCSV() throws {
        let scheme = IncidentScheme(text: IncidentScheme.defaultText + "\n# comment: x\nbroken line")
        XCTAssertEqual(scheme.fields.map(\.name), ["incident-src", "incident-silent", "incident-det", "incident-cause", "incident-left"])
        let (m, _, _) = try makeManager()
        let i = m.open(jiraKey: "ABC-101", title: "Approve, order Failed").incident
        _ = m.handle(method: "incident_update", params: [
            "incident_id": .string(i.id), "status": "solved",
            "classification": ["incident-src": "partner", "incident-cause": "3rdparty", "incident-left": "made-up"],
            "note_path": "docs/firefighter/ABC-101-billing-failed.md",
        ], caller: "orch:x")
        m.setLabel(i.id, field: "incident-det", value: "customer")
        let now = m.incident(i.id)!
        XCTAssertNotNil(now.data.solvedAt)
        XCTAssertEqual(scheme.labels(now.data.classification),
                       ["incident-src-partner", "incident-det-customer", "incident-cause-3rdparty"])
        let csv = scheme.csv([now])
        XCTAssertTrue(csv.hasPrefix("jira_key,title,status,created,solved"))
        XCTAssertTrue(csv.contains("ABC-101,\"Approve, order Failed\",solved"))
        XCTAssertTrue(csv.contains(",partner,,customer,3rdparty,made-up,"))
        XCTAssertTrue(IncidentPrompts.closeOut(now, scheme: scheme, notesFolder: "/n").contains("incident-src (Where it broke): app = App screen | api"))
        XCTAssertEqual(scheme.fields[1].meaning("s3"), "User was told it worked")
        XCTAssertEqual(IncidentScheme(text: "x: a, b").fields[0].displayTitle, "x")
    }

    func testCompareTimesAndChecksAreKept() throws {
        let (m, _, _) = try makeManager()
        let i = m.open(jiraKey: "ABC-12", title: "Compare").incident
        m.link(threadId: "t1", incidentId: i.id)
        _ = m.handle(method: "incident_step", params: [
            "order": 2, "title": "Call Billing", "status": "failed", "started_at": "2026-12-15T08:00:00Z",
            "compare": ["good_label": "10:12 tenant B", "good": ["a", "b"], "bad": "a\nc", "note": "parts at c"],
        ], caller: "t1")
        var s = try XCTUnwrap(m.incident(i.id)?.data.steps.first)
        XCTAssertEqual(s.startedAt, "2026-12-15T08:00:00Z")
        XCTAssertEqual(s.compare?.good, ["a", "b"])
        XCTAssertEqual(s.compare?.bad, ["a", "c"])
        XCTAssertEqual(s.compare?.goodLabel, "10:12 tenant B")
        // Changing another field keeps the comparison; null removes it.
        _ = m.handle(method: "incident_step", params: ["order": 2, "result": "400"], caller: "t1")
        XCTAssertNotNil(m.incident(i.id)?.data.steps.first?.compare)
        _ = m.handle(method: "incident_step", params: ["order": 2, "compare": nil], caller: "t1")
        s = try XCTUnwrap(m.incident(i.id)?.data.steps.first)
        XCTAssertNil(s.compare)

        _ = m.handle(method: "incident_update", params: [
            "checks": [["claim": "Good request with the same empty field", "verdict": "holds", "evidence": "none found"],
                       ["claim": "All 37 tenants explained", "verdict": "failed"],
                       ["claim": "Billing change in the same week"],
                       ["verdict": "holds"]],
        ], caller: "t1")
        let checks = try XCTUnwrap(m.incident(i.id)?.data.checks)
        XCTAssertEqual(checks.map(\.verdict), [.holds, .broken, .open])
        // Kept across a reload from the database.
        m.reload()
        XCTAssertEqual(m.incident(i.id)?.data.checks.count, 3)
        let inc = try XCTUnwrap(m.incident(i.id))
        XCTAssertTrue(IncidentPrompts.summary(inc).contains("Check [broken] All 37 tenants explained"))
        XCTAssertTrue(IncidentPrompts.challenge(inc).contains("incident_update checks"))
        XCTAssertTrue(IncidentPrompts.compareLogs(inc, step: inc.data.steps[0]).contains("incident_step order 2"))
    }

    func testPromptsMentionIncident() {
        var i = Incident(projectId: "p", jiraKey: "ABC-9", title: "T")
        i.data.steps = [IncidentStep(order: 1, title: "Call", status: .failed, result: "400")]
        XCTAssertTrue(IncidentPrompts.fixIt(i).contains("[incident id=\(i.id) jira=ABC-9]"))
        XCTAssertTrue(IncidentPrompts.summary(i).contains("Step 1 [failed] Call → 400"))
        XCTAssertTrue(IncidentPrompts.threadBrief(incidentId: "abc").contains("[incident abc]"))
    }
}
