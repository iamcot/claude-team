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

    func testShellCommandSplit() {
        XCTAssertEqual(ShellCommand.split("cd /a/b; grep -n \"x;y\" f | head -5 && ls")!.map { $0[0] }, ["cd", "grep", "head", "ls"])
        XCTAssertEqual(ShellCommand.split("grep -rn 'a|b' . 2>/dev/null | head")!.count, 2)
        XCTAssertEqual(ShellCommand.split("cf target 2>&1 | head -8")!.map { $0[0] }, ["cf", "head"])
        XCTAssertEqual(ShellCommand.split("FOO=1 npm test")!, [["npm", "test"]])
        XCTAssertEqual(ShellCommand.split("env | grep -i x | sed 's/=.*/=<set>/'")!.map { $0[0] }, ["env", "grep", "sed"])
        XCTAssertNil(ShellCommand.split("echo $(whoami)"))
        XCTAssertNil(ShellCommand.split("echo `whoami`"))
        XCTAssertNil(ShellCommand.split("echo \"$(whoami)\""))
        XCTAssertNil(ShellCommand.split("ls > out.txt"))
        // Heredoc body is stdin, not commands; a quoted delimiter is not expanded.
        XCTAssertEqual(ShellCommand.split("cd /p && python3 - <<'EOF'\nimport os; os.system('rm -rf x')\n$(whoami)\nEOF\nls")!.map { $0[0] },
                       ["cd", "python3", "ls"])
        XCTAssertEqual(ShellCommand.split("cat <<-EOF\n\thello\n\tEOF")!.map { $0[0] }, ["cat"])
        XCTAssertNil(ShellCommand.split("cat <<EOF\n$(whoami)\nEOF"))
        XCTAssertEqual(ShellCommand.split("grep x <<< 'a b'")!.map { $0[0] }, ["grep"])
        XCTAssertNil(ShellCommand.split("python3 - <<'EOF' > out.txt\nx\nEOF"))
        XCTAssertNil(ShellCommand.split("(cd a && rm x)"))
        XCTAssertNil(ShellCommand.split("echo 'open"))
    }

    func testCompoundBashRules() {
        let ls: JSONValue = ["command": .string("cd /p; ls -a | head -60; git status --short")]
        XCTAssertTrue(ToolRule.allows([], toolName: "Bash", input: ls))
        let npm: JSONValue = ["command": .string("cd /p && npm test 2>&1 | tail -20")]
        XCTAssertFalse(ToolRule.allows([], toolName: "Bash", input: npm))
        XCTAssertEqual(ToolRule.rules(toolName: "Bash", input: npm), [ToolRule(tool: "Bash", commandPrefix: "npm")])
        XCTAssertTrue(ToolRule.allows([ToolRule(tool: "Bash", commandPrefix: "npm")], toolName: "Bash", input: npm))
        let rm: JSONValue = ["command": .string("npm test; rm -rf /")]
        XCTAssertFalse(ToolRule.allows([ToolRule(tool: "Bash", commandPrefix: "npm")], toolName: "Bash", input: rm))
        XCTAssertEqual(ToolRule.label(ToolRule.rules(toolName: "Bash", input: rm)), "Bash(npm, rm …)")
        XCTAssertFalse(ToolRule.allows([], toolName: "Bash", input: ["command": "git push origin x"]))
        XCTAssertFalse(ToolRule.allows([], toolName: "Bash", input: ["command": "sort -o x y"]))
        XCTAssertTrue(ToolRule.allows([], toolName: "Bash", input: ["command": "git -C /p log --oneline | head"]))
        let py: JSONValue = ["command": .string("cd /p && python3 - <<'EOF'\np='a.md'\nprint(open(p).read())\nEOF")]
        XCTAssertEqual(ToolRule.rules(toolName: "Bash", input: py), [ToolRule(tool: "Bash", commandPrefix: "python3")])
        XCTAssertTrue(ToolRule.allows([ToolRule(tool: "Bash", commandPrefix: "python3")], toolName: "Bash", input: py))
    }

    func testRolePolicyDeniesOrchestratorEdits() async {
        let broker = PermissionBroker(policy: { t, n, i in ThreadIdentity.rolePolicy(threadId: t, toolName: n, input: i) })
        let r = await broker.ask(threadId: ThreadIdentity.orchestrator(projectId: "p"), toolName: "Edit", input: [:])
        XCTAssertEqual(r["behavior"]?.stringValue, "deny")
        XCTAssertNil(ThreadIdentity.rolePolicy(threadId: "child-1", toolName: "Edit"))
    }

    func testOrchestratorDelegatesReading() async {
        let orch = ThreadIdentity.orchestrator(projectId: "p")
        let broker = PermissionBroker(policy: { t, n, i in ThreadIdentity.rolePolicy(threadId: t, toolName: n, input: i) },
                                      autoAllow: { _, _, _ in true })
        broker.onAsk = { _ in XCTFail("không được hỏi") }
        for (tool, input) in [("Read", ["file_path": "/p/src/main.swift"]), ("Grep", ["pattern": "x"]),
                              ("Glob", ["pattern": "**/*"]), ("Bash", ["command": "cat a.txt"]),
                              ("WebFetch", ["url": "https://x.y"])] as [(String, JSONValue)] {
            let r = await broker.ask(threadId: orch, toolName: tool, input: input)
            XCTAssertEqual(r["behavior"]?.stringValue, "deny", tool)
            XCTAssertTrue(r["message"]?.stringValue?.contains("spawn_thread") ?? false)
        }
        let att: JSONValue = ["file_path": "/Users/a/.claudeteam/attachments/ab12cd34/spec.pdf"]
        XCTAssertNil(ThreadIdentity.rolePolicy(threadId: orch, toolName: "Read", input: att))
        XCTAssertNotNil(ThreadIdentity.rolePolicy(threadId: orch, toolName: "Read",
                                                  input: ["file_path": "/Users/a/.claudeteam/attachments/../app.db"]))
        XCTAssertNil(ThreadIdentity.rolePolicy(threadId: "child-1", toolName: "Read", input: ["file_path": "/p/a"]))
        XCTAssertNil(ThreadIdentity.rolePolicy(threadId: orch, toolName: "mcp__claudeteam__spawn_thread"))
    }

    func testOrchestratorSettingsAskForReadTools() throws {
        let ctx = LaunchContext(claudePath: "claude", mcpBinaryPath: "mcp", socketPath: "/s", token: "t")
        let c = SessionFactory.orchestrator(ctx, project: Project(id: "p", name: "p", folder: "/p"), model: nil)
        let a = c.arguments()
        let i = try XCTUnwrap(a.firstIndex(of: "--settings"))
        let v = try JSONDecoder().decode(JSONValue.self, from: Data(a[i + 1].utf8))
        XCTAssertEqual(v["permissions"]?["ask"], .array(ThreadIdentity.orchestratorDelegatedTools.map { .string($0) }))
        XCTAssertEqual(c.allowedTools, ["mcp__claudeteam"])
        // Danh sách tool và system prompt giữ giống thread con (cache chung).
        let child = SessionFactory.child(ctx, project: Project(id: "p", name: "p", folder: "/p"),
                                         thread: ChatThread(id: "t1", projectId: "p", title: "x", mode: .research), model: nil)
        XCTAssertEqual(child.disallowedTools, c.disallowedTools)
        XCTAssertEqual(child.appendSystemPrompt, c.appendSystemPrompt)
        XCTAssertNil(child.settingsJSON)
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
