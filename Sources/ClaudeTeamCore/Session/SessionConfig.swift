import Foundation

/// Cấu hình để chạy một process `claude -p` stream-json.
public struct SessionConfig: Sendable {
    /// Binary chạy. Thường là đường dẫn `claude`; test dùng `/usr/bin/env` + `launchPrefix`.
    public var executable: String
    /// Tham số đứng trước các cờ của claude (ví dụ `["python3", "fake_claude.py"]`).
    public var launchPrefix: [String] = []
    public var cwd: String
    public var model: String?
    /// Resume phiên cũ. Nếu có thì `sessionId` bị bỏ qua.
    public var resume: String?
    /// UUID đặt trước cho phiên mới.
    public var sessionId: String?
    /// Thread id recorded with the pid (`ProcessRegistry`).
    public var pidTag: String?
    public var forkSession = false
    /// JSON của `--mcp-config`.
    public var mcpConfig: String?
    public var strictMCPConfig = true
    public var permissionPromptTool: String?
    public var permissionMode: String?
    public var allowedTools: [String] = []
    public var disallowedTools: [String] = []
    /// JSON của `--settings` (ví dụ rule `permissions.ask`). Rule quyền không đổi danh sách tool nên không làm lệch cache.
    public var settingsJSON: String?
    /// Phải GIỐNG HỆT nhau ở mọi phiên (orchestrator và thread con) để dùng chung cache.
    /// Hướng dẫn riêng theo vai trò/task đặt ở tin người dùng đầu tiên, không đặt ở đây.
    public var appendSystemPrompt: String?
    /// `--exclude-dynamic-system-prompt-sections`: đưa đường dẫn auto memory (khác nhau theo thư mục)
    /// ra khỏi system prompt, để các phiên ở worktree khác nhau dùng chung cache system prompt.
    public var excludeDynamicSystemPromptSections = true
    /// TTL cache cho cuộc chat chính: "5m" hoặc "1h" (`CLAUDE_CODE_PROMPT_CACHE_TTL`). nil = mặc định của claude.
    public var promptCacheTTL: String? = "1h"
    /// Mức effort. Đổi giữa chừng có thể làm mất cache; giữ cố định theo project.
    public var effort: String?
    public var includePartialMessages = true
    public var replayUserMessages = true
    /// true: tin gửi lúc đang bận được ghi xuống stdin ngay (claude chèn vào lượt đang chạy, như gõ trong CLI).
    /// false: giữ lại, gửi sau event `result`.
    public var sendWhileBusy = false
    public var extraArguments: [String] = []
    /// Biến môi trường thêm (đè lên env của app).
    public var environment: [String: String] = [:]

    // MARK: Codex (`engine == .codex`, see `CodexHost`)

    public var engine: ThreadEngine = .claude
    /// `sandbox` of `thread/start`: read-only, workspace-write or danger-full-access.
    public var codexSandbox: String = "workspace-write"
    /// `approvalPolicy` of `thread/start`: untrusted, on-request or never.
    public var codexApprovalPolicy: String = "untrusted"
    /// `developerInstructions` of `thread/start`.
    public var codexDeveloperInstructions: String?
    /// `-c key=value` overrides for the app-server process, in order. Values must already be TOML (`TOML.string`).
    public var codexOverrides: [(key: String, value: String)] = []

    public init(executable: String, cwd: String) {
        self.executable = executable
        self.cwd = cwd
    }

    /// Cờ cho claude, theo docs/PLAN.md mục "Cờ khi chạy claude". Không dùng `--bare` (xem DECISIONS).
    public func arguments() -> [String] {
        var a = launchPrefix
        a += ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        if includePartialMessages { a.append("--include-partial-messages") }
        if replayUserMessages { a.append("--replay-user-messages") }
        if let resume {
            a += ["--resume", resume]
            if forkSession { a.append("--fork-session") }
        } else if let sessionId {
            a += ["--session-id", sessionId]
        }
        if let model { a += ["--model", model] }
        if let effort { a += ["--effort", effort] }
        if let mcpConfig {
            if strictMCPConfig { a.append("--strict-mcp-config") }
            a += ["--mcp-config", mcpConfig]
        }
        if let permissionPromptTool { a += ["--permission-prompt-tool", permissionPromptTool] }
        if let permissionMode { a += ["--permission-mode", permissionMode] }
        if !allowedTools.isEmpty { a += ["--allowedTools", allowedTools.joined(separator: ",")] }
        if !disallowedTools.isEmpty { a += ["--disallowedTools", disallowedTools.joined(separator: ",")] }
        if let settingsJSON { a += ["--settings", settingsJSON] }
        if let appendSystemPrompt { a += ["--append-system-prompt", appendSystemPrompt] }
        if excludeDynamicSystemPromptSections { a.append("--exclude-dynamic-system-prompt-sections") }
        return a + extraArguments
    }

    /// `codex [-c key=value]… app-server`: JSON-RPC over stdio. Config flags go before the subcommand (root level).
    public func codexAppServerArguments() -> [String] {
        var a = launchPrefix
        for o in codexOverrides { a += ["-c", "\(o.key)=\(o.value)"] }
        a += extraArguments
        a.append("app-server")
        return a
    }

    /// Env cho process: env của app + PATH đủ để `claude` (bản npm cần `node`) chạy khi app mở từ Finder
    /// + `ENABLE_TOOL_SEARCH=false` (nếu không, tool MCP của app bị deferred) + `environment`.
    public func processEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let exeDir = (executable as NSString).deletingLastPathComponent
        var path = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        for extra in [exeDir, "/opt/homebrew/bin", "/usr/local/bin"] where !extra.isEmpty && !path.contains(extra) {
            path.append(extra)
        }
        env["PATH"] = path.joined(separator: ":")
        env["ENABLE_TOOL_SEARCH"] = "false"
        if let promptCacheTTL { env["CLAUDE_CODE_PROMPT_CACHE_TTL"] = promptCacheTTL }
        for (k, v) in environment { env[k] = v }
        return env
    }
}
