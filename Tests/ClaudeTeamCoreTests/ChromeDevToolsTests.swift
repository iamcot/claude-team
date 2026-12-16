import XCTest
@testable import ClaudeTeamCore

final class ChromeDevToolsTests: XCTestCase {
    func testAutoConnectArgsAndConfig() {
        let c = ChromeDevToolsConfig(npxPath: "/opt/homebrew/bin/npx")
        XCTAssertTrue(c.args.contains("--autoConnect"))
        XCTAssertFalse(c.args.contains("--browserUrl"))
        let ctx = LaunchContext(claudePath: "/bin/claude", mcpBinaryPath: "/app/claudeteam-mcp", socketPath: "/s.sock",
                                token: "t", chrome: c)
        let json = SessionFactory.mcpConfigJSON(ctx, threadId: "x")
        XCTAssertTrue(json.contains("chrome-devtools-mcp@latest"))
        XCTAssertTrue(json.hasPrefix("{\"mcpServers\""))
        XCTAssertTrue(json.contains("claudeteam"))
    }

    func testBrowserURLAndOffByDefault() {
        let c = ChromeDevToolsConfig(npxPath: "/usr/local/bin/npx", browserURL: "http://127.0.0.1:9222")
        XCTAssertEqual(Array(c.args.suffix(2)), ["--browserUrl", "http://127.0.0.1:9222"])
        let ctx = LaunchContext(claudePath: "/bin/claude", mcpBinaryPath: "/m", socketPath: "/s", token: "t")
        let off = SessionFactory.mcpConfigJSON(ctx, threadId: "x")
        XCTAssertTrue(off.hasPrefix("{\"mcpServers\""))
        XCTAssertFalse(off.contains("chrome-devtools"))
        XCTAssertNotNil(ThreadIdentity.rolePolicy(threadId: "orch:p", toolName: "mcp__chrome-devtools__take_snapshot"))
        XCTAssertNil(ThreadIdentity.rolePolicy(threadId: "t1", toolName: "mcp__chrome-devtools__take_snapshot"))
    }
}
