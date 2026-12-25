import Foundation

/// Những gì mọi phiên cần để nói chuyện với app.
public struct LaunchContext: Sendable {
    public var claudePath: String
    public var mcpBinaryPath: String
    public var socketPath: String
    public var token: String
    /// `codex` binary for threads run with Codex; nil = not installed.
    public var codexPath: String?
    /// Chrome DevTools MCP for claude sessions; nil = off (Settings).
    public var chrome: ChromeDevToolsConfig?

    public init(claudePath: String, mcpBinaryPath: String, socketPath: String, token: String, codexPath: String? = nil,
                chrome: ChromeDevToolsConfig? = nil) {
        self.claudePath = claudePath; self.mcpBinaryPath = mcpBinaryPath
        self.socketPath = socketPath; self.token = token; self.codexPath = codexPath; self.chrome = chrome
    }
}

/// Dựng `SessionConfig`. Mọi phiên dùng chung: binary, `--append-system-prompt` (Prompts.team), danh sách tool tĩnh,
/// `--exclude-dynamic-system-prompt-sections`, TTL 1h; chỉ khác cwd, model (nếu người dùng chọn), thread id (trong env của MCP).
public enum SessionFactory {
    public static let permissionPromptTool = "mcp__claudeteam__permission_prompt"

    /// Tool cho phép sẵn (không hỏi). Không ảnh hưởng prefix cache (chỉ là quyền, không bỏ tool khỏi request).
    /// Orchestrator chỉ điều phối: đọc/tìm/lệnh/web đều giao thread (`orchestratorSettings`, `ThreadIdentity.rolePolicy`).
    public static let orchestratorAllowedTools = ["mcp__claudeteam"]

    /// `--settings` của orchestrator: rule `ask` (không phải `deny` tên trần, vì deny bỏ tool khỏi request và làm lệch
    /// cache chung với thread con) cho các tool đọc, để cả lần đọc trong thư mục project cũng hỏi `permission_prompt`.
    public static var orchestratorSettings: String {
        let ask = ThreadIdentity.orchestratorDelegatedTools.map { JSONValue.string($0) }
        let v: JSONValue = ["permissions": ["ask": .array(ask)]]
        return v.compactString()
    }

    /// Research threads: read freely, plus read-only git.
    public static let researchAllowedTools = [
        "mcp__claudeteam", "Read", "Glob", "Grep",
        "Bash(git status:*)", "Bash(git log:*)", "Bash(git diff:*)", "Bash(git show:*)", "Bash(git branch:*)",
    ]

    public static let disallowedTools = ["Agent", "Task"]

    public static func mcpConfigJSON(_ ctx: LaunchContext, threadId: String) -> String {
        var servers: [String: JSONValue] = ["claudeteam": [
            "command": .string(ctx.mcpBinaryPath),
            "args": [],
            "env": [
                "CLAUDETEAM_SOCK": .string(ctx.socketPath),
                "CLAUDETEAM_TOKEN": .string(ctx.token),
                "CLAUDETEAM_THREAD_ID": .string(threadId),
            ],
        ]]
        if let chrome = ctx.chrome { servers[ChromeDevToolsConfig.serverName] = chrome.serverJSON }
        return JSONValue.object(["mcpServers": .object(servers)]).compactString()
    }

    /// Phần chung của mọi phiên.
    public static func base(_ ctx: LaunchContext, cwd: String, threadId: String, model: String?) -> SessionConfig {
        var c = SessionConfig(executable: ctx.claudePath, cwd: cwd)
        c.pidTag = threadId
        c.model = model
        c.mcpConfig = mcpConfigJSON(ctx, threadId: threadId)
        c.strictMCPConfig = true
        c.permissionPromptTool = permissionPromptTool
        c.appendSystemPrompt = Prompts.team
        c.excludeDynamicSystemPromptSections = true
        c.promptCacheTTL = "1h"
        c.sendWhileBusy = true
        // Same for every session (keeps the shared cache prefix): threads are real app threads, not subagents.
        c.disallowedTools = disallowedTools
        return c
    }

    /// Read-only Chrome tools join the allowed list of child threads when Chrome DevTools MCP is on.
    static func chromeAllowed(_ ctx: LaunchContext) -> [String] { ctx.chrome == nil ? [] : ChromeDevToolsConfig.readOnlyTools }

    /// Tools a child thread may use without asking (edits inside a code worktree are allowed by acceptEdits).
    public static let childAllowedTools = [
        "mcp__claudeteam", "Read", "Glob", "Grep",
        "Bash(git status:*)", "Bash(git log:*)", "Bash(git diff:*)", "Bash(git show:*)", "Bash(git branch:*)",
    ]

    /// `askBeforeEdits` (project setting): work threads ask before each file edit instead of `acceptEdits`.
    public static func child(_ ctx: LaunchContext, project: Project, thread: ChatThread, model: String?,
                             askBeforeEdits: Bool = false) -> SessionConfig {
        var c = base(ctx, cwd: thread.worktreePath ?? project.folder, threadId: thread.id, model: model)
        c.permissionMode = thread.mode == .code && !askBeforeEdits ? "acceptEdits" : "default"
        c.allowedTools = (thread.mode == .code ? childAllowedTools : researchAllowedTools) + chromeAllowed(ctx)
        return c
    }

    /// A child thread run by `codex app-server` (`CodexHost`, one process per thread). The app's MCP server is added with
    /// `-c mcp_servers.claudeteam.*` (its tools auto-approved), the team prompt goes in `developerInstructions`.
    /// Sandbox: work threads write inside their folder (`workspace-write`, network on), research threads are read-only.
    /// `approvalPolicy=untrusted`: commands codex does not know to be safe come to the app as approval requests and go
    /// through `PermissionBroker` like claude's (saved rules, "Run commands without asking", otherwise a card).
    public static func codexChild(_ ctx: LaunchContext, codexPath: String, project: Project, thread: ChatThread,
                                  model: String?) -> SessionConfig {
        var c = SessionConfig(executable: codexPath, cwd: thread.worktreePath ?? project.folder)
        c.engine = .codex
        c.pidTag = thread.id
        c.model = model
        c.promptCacheTTL = nil
        c.codexSandbox = thread.mode == .code ? "workspace-write" : "read-only"
        c.codexApprovalPolicy = "untrusted"
        c.codexDeveloperInstructions = Prompts.codexTeam
        var o: [(key: String, value: String)] = [
            ("mcp_servers.claudeteam.command", TOML.string(ctx.mcpBinaryPath)),
            ("mcp_servers.claudeteam.args", TOML.array([])),
            ("mcp_servers.claudeteam.env.CLAUDETEAM_SOCK", TOML.string(ctx.socketPath)),
            ("mcp_servers.claudeteam.env.CLAUDETEAM_TOKEN", TOML.string(ctx.token)),
            ("mcp_servers.claudeteam.env.CLAUDETEAM_THREAD_ID", TOML.string(thread.id)),
            ("mcp_servers.claudeteam.default_tools_approval_mode", TOML.string("approve")),
            // A wiki answer (wiki_read) can take minutes; codex gives a tool one minute otherwise.
            ("mcp_servers.claudeteam.tool_timeout_sec", "600"),
        ]
        if thread.mode == .code { o.append(("sandbox_workspace_write.network_access", "true")) }
        c.codexOverrides = o
        return c
    }

    public static func orchestrator(_ ctx: LaunchContext, project: Project, model: String?) -> SessionConfig {
        var c = base(ctx, cwd: project.folder, threadId: ThreadIdentity.orchestrator(projectId: project.id), model: model)
        c.permissionMode = "default"
        c.allowedTools = orchestratorAllowedTools
        c.settingsJSON = orchestratorSettings
        return c
    }
}

extension SessionFactory {
    /// Steps one question may take before claude stops (an answer with many lookups took 15).
    static let wikiMaxTurns = 40

    /// A conversation of the wiki window. It uses the wiki server (`WikiConfig`) of the user's own Claude Code (so no strict MCP
    /// config) and only its reading tools: no built-in tools, the sandbox tools are taken out, and with no permission
    /// tool `claude -p` refuses every other call.
    public static func wiki(claudePath: String, conversationId: String, folder: String, model: String?) -> SessionConfig {
        var c = SessionConfig(executable: claudePath, cwd: folder)
        c.pidTag = conversationId
        c.model = model
        c.permissionMode = "default"
        c.allowedTools = WikiTools.allowed
        c.disallowedTools = WikiTools.blocked
        c.appendSystemPrompt = Prompts.wikiRole
        c.sendWhileBusy = true
        c.extraArguments = ["--tools", "", "--max-turns", "\(wikiMaxTurns)"]
        return c
    }

    /// One search for the result list (`WikiSearch`): the cheapest model, only the tools a search needs, nothing saved.
    public static func wikiSearch(claudePath: String, folder: String) -> SessionConfig {
        var c = wiki(claudePath: claudePath, conversationId: ThreadIdentity.wikiPrefix + "search", folder: folder, model: "haiku")
        c.allowedTools = [WikiTools.newSession, WikiTools.search]
        c.appendSystemPrompt = nil
        c.includePartialMessages = false
        c.promptCacheTTL = "5m"
        c.extraArguments = ["--tools", "", "--max-turns", "6", "--no-session-persistence"]
        return c
    }
}

/// Model chọn được trên badge (alias của `claude --model`).
public struct ModelChoice: Equatable, Sendable, Identifiable {
    public let alias: String
    public let label: String
    public var id: String { alias }

    public static let builtIn: [ModelChoice] = [
        ModelChoice(alias: "haiku", label: "Haiku (fastest)"),
        ModelChoice(alias: "sonnet", label: "Sonnet (balanced)"),
        ModelChoice(alias: "opus", label: "Opus (most capable)"),
        ModelChoice(alias: "fable", label: "Fable (creative)"),
    ]

    /// Model mặc định cho project mới (giống deskbuddy: rẻ, đủ cho điều phối).
    public static let defaultAlias = "sonnet"

    /// Choices on the badge of a Codex thread (`codex --model`); nil = the model in the user's codex config.
    /// From the Codex models page (2026-12); "Other model…" takes any name.
    public static let codex: [ModelChoice] = [
        ModelChoice(alias: "gpt-6.2-sol", label: "gpt-6.2-sol"),
        ModelChoice(alias: "gpt-6.2-astra", label: "gpt-6.2-astra"),
        ModelChoice(alias: "gpt-6.1-sol", label: "gpt-6.1-sol"),
    ]
}
