# ClaudeTeam

<img src="Resources/AppIcon.png" width="128" alt="ClaudeTeam">

A macOS app that turns local [Claude Code](https://code.claude.com) into a team. Each project has an **orchestrator**
you chat with. It splits work into **threads**, and each thread is its own `claude` process in its own git worktree,
so several tasks run in parallel without touching each other or your working copy. When a thread finishes, it reports
back to the orchestrator. You can open any thread to steer it, review its changes, then commit, push or mark it done.

Everything runs on your Mac with your own `claude` CLI, so a company proxy or gateway works as it does in the terminal.

## Features

- **Projects**: one orchestrator per repository. Projects keep running when you switch between them.
- **Threads**: `work` threads (own branch and worktree) and `research` threads, with a queue and a limit on how many run at once.
  Steer a thread from the right panel. Mark it done, reopen it, retry it, or open it in Terminal (`claude --resume`).
- **Codex threads (optional)**: a thread can run on the OpenAI Codex CLI instead of Claude Code. Choose it per project
  (Project Settings ▸ "Run new threads with") or ask the orchestrator for a Codex thread. The app drives `codex app-server`:
  replies stream in, messages sent while it works join the running turn, and commands Codex asks about get the same
  approval cards and rules as Claude. Commands run in Codex's sandbox (work: write inside the folder, research: read-only).
- **Permissions**: tool calls that need approval show up as cards (Allow / Always allow / Deny). No `bypassPermissions`.
- **Code editor**: Monaco with syntax highlighting, editing, and diffs of a thread's worktree against the project.
  The sidebar has a file explorer and a list of changed files.
- **Project memory**: the orchestrator keeps notes and daily summaries, follows per-project instructions, and hands off
  to a fresh session when its context grows large.
- **Attachments**: attach or drop any file. Images and files Claude mentions show up as thumbnails and chips.
- **Git**: commit & push a thread's branch, and remove its worktree when you are done.
- **Jira**: the sidebar's "My Issues" row opens a Jira tab listing the issues assigned to you, read from the company
  Jira MCP server (`https://mcp.jira.tools.sap/mcp`). Sign in once in the browser (OAuth); the token is refreshed
  automatically and kept in `~/.claudeteam/jira/auth.json`. Read-only: the app never changes issues.
- **Company wiki (EKX)**: the books icon next to the web browser opens the SAP EKX window. Ask questions in a
  conversation (Claude looks things up and answers with links to its sources; earlier conversations are kept), or
  switch to Search for the plain result list. In any chat, type `/ekx` or `/wiki` and what you look for. It uses the
  `ekx` MCP server of your own Claude Code; the window sets it up and signs in when needed. Read-only.
- **Usage**: estimated cost per project and per thread, with the cache hit rate and a warning when caching stops working.
- **Diagnostics**: a system check (claude, sign-in and proxy, git, app data) and a diagnostic bundle to share.

## Requirements

- macOS 14 (Sonoma) or later
- Claude Code installed and signed in: run `claude` once in Terminal
- git (`xcode-select --install`)
- Optional, for Codex threads: the Codex CLI installed and signed in (run `codex` once in Terminal)

## Install

Download `ClaudeTeam-<version>.dmg`, drag **ClaudeTeam** to **Applications**, and open it.
Then choose **Open Project Folder…** (⌘O) and pick a git repository.

Behind a proxy? Put it in `~/.claude/settings.json`, because apps opened from Finder don't see your shell's environment:

```json
{ "env": { "HTTPS_PROXY": "http://proxy.company.com:8080" } }
```

See [docs/INSTALL.md](docs/INSTALL.md) for setup details and common problems.

## Build from source

Requires Xcode 16 or later (Swift 5.10+).

```bash
scripts/build-app.sh   # release build, installs to ~/Applications/ClaudeTeam.app and opens it
scripts/run.sh         # debug build, logs in the terminal
swift test             # core tests
```

To make a signed and notarized DMG for others, run `scripts/release.sh`. See [docs/RELEASE.md](docs/RELEASE.md).

## Troubleshooting

Open **Settings (⌘,) → Diagnostics → Check System**. Each failed check comes with a suggested fix.
To report a bug, attach the zip from **Create Diagnostic Bundle…** (it contains no chat content) to an
[issue](https://github.com/iamcot/claude-team/issues).

## Credits

Developed by CoT with ❤️. ClaudeTeam is not affiliated with Anthropic.
