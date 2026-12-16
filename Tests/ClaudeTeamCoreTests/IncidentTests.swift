import XCTest
@testable import ClaudeTeamCore

@MainActor
final class IncidentTests: XCTestCase {
    private func makeManager() throws -> (IncidentManager, IncidentStore, Project) {
        let db = try Database(path: ":memory:")
        try db.migrate(Schema.migrations)
        let p = Project(name: "SDF", folder: "/tmp/sdf")
        try ProjectStore(db: db).insert(p)
        let store = IncidentStore(db: db)
        return (IncidentManager(projectId: p.id, store: store), store, p)
    }

    func testOpenReopensSameKeyWithFindings() throws {
        let (m, store, _) = try makeManager()
        let first = m.open(jiraKey: "SDF-1932", title: "Sending to SCT fails", source: "ServiceNow INC1")
        XCTAssertFalse(first.reopened)
        _ = m.handle(method: "incident_update", params: ["incident_id": .string(first.incident.id), "root_cause": "Date format", "confidence": 80],
                     caller: "orch:x")
        m.setHidden(first.incident.id, true)
        m.setStatus(first.incident.id, .solved)
        XCTAssertTrue(m.visible.isEmpty)

        let again = m.open(jiraKey: "sdf-1932", title: "Other title")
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
        let old = m.open(jiraKey: "SDF-1", title: "A").incident
        let new = m.startFresh(jiraKey: "SDF-1", title: "A")
        XCTAssertNotEqual(old.id, new.id)
        XCTAssertEqual(m.incidents.count, 2)
        XCTAssertEqual(m.visible.map(\.id), [new.id])
        XCTAssertEqual(m.existing(jiraKey: "SDF-1")?.id, new.id)
    }

    func testDeleteRemovesForGood() throws {
        let (m, store, _) = try makeManager()
        let i = m.open(jiraKey: "SDF-2", title: "B").incident
        m.delete(i.id)
        XCTAssertNil(try store.get(id: i.id))
        XCTAssertFalse(m.open(jiraKey: "SDF-2", title: "B").reopened)
    }

    func testStepsUpsertSortAndAttachments() throws {
        let (m, _, _) = try makeManager()
        let i = m.open(jiraKey: "SDF-3", title: "C").incident
        m.link(threadId: "t1", incidentId: i.id)
        // A linked thread may leave incident_id out.
        let r = m.handle(method: "incident_step", params: [
            "order": 3, "title": "Call SCT", "status": "failed", "result": "400",
            "attachments": [["kind": "log", "source": "sdf-api", "lines": ["→ POST /v3/customers", "← 400"]],
                            ["kind": "code", "file": "src/CustomerMapper.java", "line": 42, "lines": ["x"], "url": "javascript:alert(1)"]],
        ], caller: "t1")
        guard case .success? = r else { return XCTFail("\(String(describing: r))") }
        _ = m.handle(method: "incident_step", params: ["order": 1, "title": "App submits", "status": "ok"], caller: "t1")
        _ = m.handle(method: "incident_step", params: ["order": 3, "status": "not found"], caller: "t1")
        let steps = m.incident(i.id)!.data.steps
        XCTAssertEqual(steps.map(\.order), [1, 3])
        XCTAssertEqual(steps[1].title, "Call SCT")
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
        let i = m.open(jiraKey: "SDF-4", title: "D").incident
        m.link(threadId: "t2", incidentId: i.id)
        _ = m.handle(method: "incident_hypothesis", params: ["label": "H2", "title": "SCT changed validation", "confidence": 30], caller: "t2")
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
            "missing": [["source": "SCT logs", "why": "see validation", "request": "Please check 9b2e41c7"]],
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
        let r = m.handle(method: "incident_open", params: ["jira_key": "SDF-5", "title": "E", "correlation_id": "9b2e"], caller: "orch:p")
        guard case .success(let v)? = r, let id = v["incident_id"]?.stringValue else { return XCTFail() }
        XCTAssertEqual(v["reopened"]?.boolValue, false)
        guard case .success(let read)? = m.handle(method: "incident_read", params: ["incident_id": .string(id)], caller: "orch:p") else {
            return XCTFail()
        }
        XCTAssertEqual(read["findings"]?["correlation_id"]?.stringValue, "9b2e")
    }

    func testIncidentOpenIsOrchestratorOnly() async {
        let router = AppRouter(broker: PermissionBroker())
        let r = await router.handle(method: "incident_open", params: ["title": "x"], threadId: "child-1")
        guard case .failure(let e) = r else { return XCTFail() }
        XCTAssertEqual(e.message, "not_allowed_for_role")
    }

    func testCluesAreSavedAndSentToClaude() throws {
        let (m, store, _) = try makeManager()
        let i = m.open(jiraKey: "SDF-7", title: "Sync misses rows").incident
        XCTAssertNil(m.addClue(i.id, kind: .note, title: nil, source: nil, text: "   "))
        let c = try XCTUnwrap(m.addClue(i.id, kind: .reply, title: "validationResults", source: "SCT team", text: "status FAILED, errorCount 3"))
        XCTAssertEqual(try store.get(id: i.id)?.data.clues.first?.text, "status FAILED, errorCount 3")
        XCTAssertEqual(try store.get(id: i.id)?.data.clues.first?.kind, .reply)
        let prompt = IncidentPrompts.newClue(m.incident(i.id)!, c)
        XCTAssertTrue(prompt.contains("errorCount 3"))
        XCTAssertTrue(prompt.contains("from SCT team"))
        m.removeClue(i.id, clueId: c.id)
        XCTAssertTrue(m.incident(i.id)!.data.clues.isEmpty)
    }

    func testSchemeLabelsAndCSV() throws {
        let scheme = IncidentScheme(text: IncidentScheme.defaultText + "\n# comment: x\nbroken line")
        XCTAssertEqual(scheme.fields.map(\.name), ["zeros-src", "zeros-silent", "zeros-det", "zeros-cause", "zeros-left"])
        let (m, _, _) = try makeManager()
        let i = m.open(jiraKey: "SDFENG-6262", title: "Approve, form Failed").incident
        _ = m.handle(method: "incident_update", params: [
            "incident_id": .string(i.id), "status": "solved",
            "classification": ["zeros-src": "sct-submit", "zeros-cause": "3rdparty", "zeros-left": "made-up"],
            "note_path": "docs/firefighter/SDFENG-6262-sct-failed.md",
        ], caller: "orch:x")
        m.setLabel(i.id, field: "zeros-det", value: "customer")
        let now = m.incident(i.id)!
        XCTAssertNotNil(now.data.solvedAt)
        XCTAssertEqual(scheme.labels(now.data.classification),
                       ["zeros-src-sct-submit", "zeros-det-customer", "zeros-cause-3rdparty"])
        let csv = scheme.csv([now])
        XCTAssertTrue(csv.hasPrefix("jira_key,title,status,created,solved"))
        XCTAssertTrue(csv.contains("SDFENG-6262,\"Approve, form Failed\",solved"))
        XCTAssertTrue(csv.contains(",sct-submit,,customer,3rdparty,made-up,"))
        XCTAssertTrue(IncidentPrompts.closeOut(now, scheme: scheme, notesFolder: "/n").contains("zeros-src (Where it broke): sbpa = SBPA workflow or inbox | sct-submit"))
        XCTAssertEqual(scheme.fields[1].meaning("s3"), "User was told it worked")
        XCTAssertEqual(IncidentScheme(text: "x: a, b").fields[0].displayTitle, "x")
    }

    func testPromptsMentionIncident() {
        var i = Incident(projectId: "p", jiraKey: "SDF-9", title: "T")
        i.data.steps = [IncidentStep(order: 1, title: "Call", status: .failed, result: "400")]
        XCTAssertTrue(IncidentPrompts.fixIt(i).contains("[incident id=\(i.id) jira=SDF-9]"))
        XCTAssertTrue(IncidentPrompts.summary(i).contains("Step 1 [failed] Call → 400"))
        XCTAssertTrue(IncidentPrompts.threadBrief(incidentId: "abc").contains("[incident abc]"))
    }
}
