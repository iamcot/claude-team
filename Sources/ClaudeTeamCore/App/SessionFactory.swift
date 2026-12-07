import Foundation

/// Những gì mọi phiên cần để nói chuyện với app.
public struct LaunchContext: Sendable {
    public var claudePath: String
    public var mcpBinaryPath: String
    public var socketPath: String
    public var token: String

    public init(claudePath: String, mcpBinaryPath: String, socketPath: String, token: String) {
        self.claudePath = claudePath; self.mcpBinaryPath = mcpBinaryPath
        self.socketPath = socketPath; self.token = token
    }
}

/// Dựng `SessionConfig`. Mọi phiên dùng chung: binary, `--append-system-prompt` (Prompts.team), danh sách tool tĩnh,
/// `--exclude-dynamic-system-prompt-sections`, TTL 1h; chỉ khác cwd, model (nếu người dùng chọn), thread id (trong env của MCP).
public enum SessionFactory {
    public static let permissionPromptTool = "mcp__claudeteam__permission_prompt"

    /// Tool cho phép sẵn (không hỏi). Không ảnh hưởng prefix cache (chỉ là quyền, không bỏ tool khỏi request).
    public static let orchestratorAllowedTools = [
        "mcp__claudeteam", "Read", "Glob", "Grep",
        "Bash(git status:*)", "Bash(git log:*)", "Bash(git diff:*)", "Bash(git show:*)", "Bash(git branch:*)",
    ]

    public static let disallowedTools = ["Agent", "Task"]

    public static func mcpConfigJSON(_ ctx: LaunchContext, threadId: String) -> String {
        let cfg: JSONValue = ["mcpServers": ["claudeteam": [
            "command": .string(ctx.mcpBinaryPath),
            "args": [],
            "env": [
                "CLAUDETEAM_SOCK": .string(ctx.socketPath),
                "CLAUDETEAM_TOKEN": .string(ctx.token),
                "CLAUDETEAM_THREAD_ID": .string(threadId),
            ],
        ]]]
        return cfg.compactString()
    }

    /// Phần chung của mọi phiên.
    public static func base(_ ctx: LaunchContext, cwd: String, threadId: String, model: String?) -> SessionConfig {
        var c = SessionConfig(executable: ctx.claudePath, cwd: cwd)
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

    /// Tools a child thread may use without asking (edits inside a code worktree are allowed by acceptEdits).
    public static let childAllowedTools = [
        "mcp__claudeteam", "Read", "Glob", "Grep",
        "Bash(git status:*)", "Bash(git log:*)", "Bash(git diff:*)", "Bash(git show:*)", "Bash(git branch:*)",
        "Bash(git add:*)", "Bash(git commit:*)",
    ]

    /// `askBeforeEdits` (project setting): work threads ask before each file edit instead of `acceptEdits`.
    public static func child(_ ctx: LaunchContext, project: Project, thread: ChatThread, model: String?,
                             askBeforeEdits: Bool = false) -> SessionConfig {
        var c = base(ctx, cwd: thread.worktreePath ?? project.folder, threadId: thread.id, model: model)
        c.permissionMode = thread.mode == .code && !askBeforeEdits ? "acceptEdits" : "default"
        c.allowedTools = thread.mode == .code ? childAllowedTools : orchestratorAllowedTools
        return c
    }

    public static func orchestrator(_ ctx: LaunchContext, project: Project, model: String?) -> SessionConfig {
        var c = base(ctx, cwd: project.folder, threadId: ThreadIdentity.orchestrator(projectId: project.id), model: model)
        c.permissionMode = "default"
        c.allowedTools = orchestratorAllowedTools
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
}
