import XCTest
@testable import ClaudeTeamCore

final class SavedRules: @unchecked Sendable {
    private let lock = NSLock()
    private var _rules: [ToolRule] = []
    var rules: [ToolRule] { lock.lock(); defer { lock.unlock() }; return _rules }
    func add(_ r: ToolRule) { lock.lock(); _rules.append(r); lock.unlock() }
}

final class AskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _asks: [PermissionAsk] = []
    var asks: [PermissionAsk] { lock.lock(); defer { lock.unlock() }; return _asks }
    func add(_ a: PermissionAsk) { lock.lock(); _asks.append(a); lock.unlock() }
}

final class PermissionTests: XCTestCase {
    func testToolRulePatternAndMatch() {
        let r = ToolRule.from(toolName: "Bash", input: ["command": "  git status -s"])
        XCTAssertEqual(r.pattern, "Bash(git)")
        XCTAssertEqual(ToolRule(pattern: "Bash(git)"), r)
        XCTAssertEqual(ToolRule(pattern: "Read"), ToolRule(tool: "Read"))
        XCTAssertNil(ToolRule(pattern: "Bash()"))
        XCTAssertTrue(r.matches(toolName: "Bash", input: ["command": "git log"]))
        XCTAssertFalse(r.matches(toolName: "Bash", input: ["command": "git log; rm -rf /"]))
        XCTAssertFalse(r.matches(toolName: "Bash", input: ["command": "gitx"]))
        XCTAssertFalse(r.matches(toolName: "Read", input: ["command": "git"]))
        XCTAssertTrue(ToolRule(tool: "Read").matches(toolName: "Read", input: ["file_path": "/x"]))
    }

    func testRolePolicyDeniesOrchestratorEdits() async {
        let broker = PermissionBroker(policy: { t, n in ThreadIdentity.rolePolicy(threadId: t, toolName: n) })
        let r = await broker.ask(threadId: ThreadIdentity.orchestrator(projectId: "p"), toolName: "Edit", input: [:])
        XCTAssertEqual(r["behavior"]?.stringValue, "deny")
        XCTAssertNil(ThreadIdentity.rolePolicy(threadId: "child-1", toolName: "Edit"))
    }

    func testSavedRuleAllowsWithoutAsking() async {
        let broker = PermissionBroker(rules: { _ in [ToolRule(tool: "Bash", commandPrefix: "ls")] })
        broker.onAsk = { _ in XCTFail("không được hỏi") }
        let r = await broker.ask(threadId: "t", toolName: "Bash", input: ["command": "ls -la"])
        XCTAssertEqual(r["behavior"]?.stringValue, "allow")
        XCTAssertEqual(r["updatedInput"]?["command"]?.stringValue, "ls -la")
    }

    func testAskThenAllowAlwaysSavesRule() async {
        let saved = SavedRules()
        let broker = PermissionBroker(saveRule: { _, rule in saved.add(rule) })
        broker.onAsk = { [weak broker] ask in
            XCTAssertEqual(ask.summary, "npm test")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { broker?.decide(ask.id, .allowAlways) }
        }
        let r = await broker.ask(threadId: "t", toolName: "Bash", input: ["command": "npm test"])
        XCTAssertEqual(r["behavior"]?.stringValue, "allow")
        XCTAssertEqual(saved.rules, [ToolRule(tool: "Bash", commandPrefix: "npm")])
        XCTAssertTrue(broker.pending.isEmpty)
    }

    func testDenyCancelAndTimeout() async {
        let broker = PermissionBroker(timeout: 0.3)
        let asks = AskBox()
        broker.onAsk = { asks.add($0) }

        async let denied = broker.ask(threadId: "a", toolName: "Write", input: ["file_path": "/x"])
        async let cancelled = broker.ask(threadId: "b", toolName: "Bash", input: ["command": "x"])
        try? await Task.sleep(nanoseconds: 100_000_000)
        let first = asks.asks.first { $0.threadId == "a" }
        XCTAssertNotNil(first)
        if let first { broker.decide(first.id, .deny) }
        broker.cancelAll(threadId: "b")
        let d = await denied, c = await cancelled
        XCTAssertEqual(d["behavior"]?.stringValue, "deny")
        XCTAssertEqual(c["behavior"]?.stringValue, "deny")

        let t = await broker.ask(threadId: "c", toolName: "Bash", input: ["command": "y"])
        XCTAssertEqual(t["behavior"]?.stringValue, "deny")
        XCTAssertTrue(broker.pending.isEmpty)
    }

    func testRouterRoles() async {
        let router = AppRouter(broker: PermissionBroker())
        let orch = ThreadIdentity.orchestrator(projectId: "p")
        let ping = await router.handle(method: "ping_app", params: ["note": "x"], threadId: orch)
        XCTAssertEqual(try? ping.get().stringValue, "pong from app: x")
        let spawnByChild = await router.handle(method: "spawn_thread", params: [:], threadId: "child")
        XCTAssertEqual(spawnByChild.failureMessage, "not_allowed_for_role")
        let reportByOrch = await router.handle(method: "report", params: [:], threadId: orch)
        XCTAssertEqual(reportByOrch.failureMessage, "not_allowed_for_role")
        let notYet = await router.handle(method: "spawn_thread", params: [:], threadId: orch)
        XCTAssertTrue(notYet.failureMessage?.contains("not available") ?? false)
        let unknown = await router.handle(method: "nope", params: [:], threadId: orch)
        XCTAssertEqual(unknown.failureMessage, "unknown_method: nope")
    }
}

extension Result where Failure == AppSocketError {
    var failureMessage: String? {
        if case .failure(let e) = self { return e.message }
        return nil
    }
}
