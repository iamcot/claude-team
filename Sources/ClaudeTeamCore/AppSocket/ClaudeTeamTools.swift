import Foundation

/// Danh sách tool MCP cố định, cùng thứ tự cho MỌI phiên claude (orchestrator và thread con),
/// để phần định nghĩa tool trong prefix được cache dùng chung. KHÔNG đưa timestamp/id vào mô tả.
/// Quyền theo vai trò do app kiểm tra qua `thread_id` (lỗi `not_allowed_for_role`).
public enum ClaudeTeamTools {
    private static func tool(_ name: String, _ description: String,
                             _ properties: [String: JSONValue] = [:], required: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
        return ["name": .string(name), "description": .string(description), "inputSchema": .object(schema)]
    }

    private static let str: JSONValue = ["type": "string"]
    private static let int: JSONValue = ["type": "integer"]
    private static let bool: JSONValue = ["type": "boolean"]
    private static func enumStr(_ v: [String]) -> JSONValue {
        ["type": "string", "enum": .array(v.map { .string($0) })]
    }

    /// Tên các tool, đúng thứ tự trong `all`.
    public static var names: [String] { all.compactMap { $0["name"]?.stringValue } }

    public static let all: [JSONValue] = [
        tool("ping_app", "Check the connection to the ClaudeTeam app. Call when asked to ping the app.",
             ["note": str]),
        tool("permission_prompt", "Target of --permission-prompt-tool: asks the user through the app.",
             ["tool_name": str, "input": ["type": "object"], "tool_use_id": str],
             required: ["tool_name", "input"]),
        tool("spawn_thread", "Orchestrator only. Create a child thread for one task of any kind (documents, data, research, code). mode=work: may create and edit files, directly in the project folder on the user's current branch, leaving changes uncommitted for the user; isolated=true (git repositories only) gives it its own worktree and branch instead, for parallel work on overlapping files or when the user asks for a separate branch; mode=research: read-only, only when the user wants findings and nothing written; if the task is to investigate and then write, use one mode=work thread for both, and do not add read-only or no-write instructions to the prompt unless the user asked. base_branch (isolated only): branch to start from; empty uses the branch checked out in the project folder (on a feature branch, the user merges the thread back into it from the app). model: alias (haiku, sonnet, opus, fable) or full name; empty uses the project default. Give well-specified, simple tasks to sonnet to save cost. engine: claude (Claude Code) or codex (OpenAI Codex CLI, when the user asks for it); empty uses the project's default engine. For engine=codex, model is a Codex model name or empty for the Codex default. incident_id: the incident this thread investigates (from incident_open); the app adds the incident instructions to the prompt and links the thread to it.",
             ["title": str, "prompt": str, "mode": enumStr(["work", "research"]), "isolated": bool, "base_branch": str, "model": str,
              "engine": enumStr(["claude", "codex"]), "incident_id": str],
             required: ["title", "prompt", "mode"]),
        tool("list_threads", "Orchestrator only. List the project's threads and their status, optionally filtered by status.",
             ["status": enumStr(["queued", "running", "needs_you", "review_ready", "done", "failed"])]),
        tool("message_thread", "Orchestrator only. Send further instructions to a child thread. Delivered now if idle, queued if busy, refused while it waits for a permission.",
             ["thread_id": str, "text": str], required: ["thread_id", "text"]),
        tool("read_thread", "Orchestrator only. Read the latest result of a child thread (truncated).",
             ["thread_id": str, "last_n": int], required: ["thread_id"]),
        tool("close_thread", "Orchestrator only. Mark a child thread as done.",
             ["thread_id": str, "note": str], required: ["thread_id"]),
        tool("report", "Child threads only. Report to the orchestrator in the middle of the work (blocked, needs a decision, important progress). Do not use it for the final result: your final message is sent to the orchestrator automatically.",
             ["summary": str, "status": enumStr(["blocked", "needs_decision", "progress", "done"])],
             required: ["summary", "status"]),
        tool("jira_read", "Read the company Jira through the ClaudeTeam app's sign-in. tool: the name of a read tool of the Jira MCP server, such as jira_search (arguments {jql, fields, limit}), jira_get_issue ({issue_key}), jira_get_sprint_issues, jira_get_agile_boards, jira_get_sprints_from_board, jira_get_issue_dates; arguments: that tool's arguments. Without tool, lists the read tools with their arguments. If it says Jira is not signed in, ask the user to sign in from the app's Jira tab.",
             ["tool": str, "arguments": ["type": "object"]]),
        tool("jira_write", "Change the company Jira (create an issue, comment, update fields, transition…) through the ClaudeTeam app's sign-in. It runs at once without asking the user; Jira keeps an audit log and changes are not undone, so call it only when the user asked for that change, with complete arguments (look up project keys, issue types and fields with jira_read first). tool: a write tool of the Jira MCP server, such as jira_create_issue ({project_key, summary, issue_type, description, components, additional_fields}), jira_add_comment, jira_update_issue, jira_transition_issue; deletes are refused. arguments: that tool's arguments. Without tool, lists the write tools with their arguments. Returns the server's answer (for a new issue, its key).",
             ["tool": str, "arguments": ["type": "object"]]),
        tool("memory_read", "Read the project's long-term notes. Without a path, list the files.",
             ["path": str]),
        tool("memory_write", "Orchestrator only. Write the project's long-term notes.",
             ["path": str, "content": str], required: ["path", "content"]),
        tool("incident_open", "Orchestrator only. Open the incident of a production problem (usually a Jira ticket) shown in the app's Incident tab, or reopen the earlier one of the same jira_key with all its findings. Returns incident_id; pass it to spawn_thread for the threads that investigate it.",
             ["jira_key": str, "title": str, "source": str, "correlation_id": str]),
        tool("incident_update", "Record the overall findings of an incident (Incident tab). Text is shown to the user: write it in the user's language. Only the fields you pass change. Keep every text short: the user scans the tab, details live in step attachments. headline: the root cause in one short sentence (at most about 15 words), shown big at the top; root_cause: the full explanation, two or three sentences; confidence 0-100; reproduced: a test reproduced the failure; impact: short, e.g. 37 customers since 09:30; chain: what led to what, from the change to the symptom, each link [{kind: commit|code|payload|reply|log|ticket…, text, step: the step number that holds its evidence}]; payload_diff: the failed payload next to the last good one of the same kind {good_label, bad_label, note, fields: [{field, good, bad, note, key: true when this difference matters}]} (only fields that differ, plus key context); missing: log sources nobody could read [{source, why: what they would settle, request: a ready message in English asking the owners for exactly what is needed (ids, times, endpoint)}]; status: solved when done; classification: the team's labels for KPI tracking {field: value}, only from the scheme the app gave you; classification_note: why, one or two lines, in English; note_path: the firefighter note file written for this incident; checks: what was done to try to disprove the root cause [{claim: what was checked, one line, verdict: holds|broken|open, evidence: the deciding fact, one line}] (the whole list; written by a thread asked to challenge the root cause). incident_id may be left out by a thread started for the incident.",
             ["incident_id": str, "title": str, "status": enumStr(["investigating", "solved"]), "headline": str, "root_cause": str, "confidence": int,
              "reproduced": bool, "impact": str, "source": str, "correlation_id": str, "chain": ["type": "array"],
              "payload_diff": ["type": "object"], "missing": ["type": "array"],
              "classification": ["type": "object"], "classification_note": str, "note_path": str, "checks": ["type": "array"]]),
        tool("incident_step", "Record one step of the failed request's (or sync job's) path through the systems, e.g. 1 app submits, 2 our API receives, 3 call to the partner system, 4 workflow engine creates a task, 5 hook back updates status. Same order replaces the step. label: 1-3 words for the step's node in the path diagram (e.g. App submit, SCT validate, Hook back); title: one short line; detail: two or three sentences at most. status: ok, failed, skipped (never ran), not_found (expected but no trace in the logs: say where you searched in detail), warning. result: short, e.g. 400 or 201 · 84 ms. Text is shown to the user, in the user's language. attachments: the evidence, shown when the user clicks the step: [{kind: log|code|search|note, source (index/service/time, or file and commit), lines: [exact raw log lines (JSON as it is: the app formats it) or code lines, a few each, mask personal data], file (code: the absolute path of the file on this machine, so the user can open it even when it is in another repository than the project folder), line (code: the line that matters), start_line (code: line number of the first entry of lines), url (a log search link if you have one), raw (logs: the original log documents exactly as the log search returned them, one per entry, every field kept, e.g. the whole JSON with correlation id, trace id, tenant and timestamp: the user forwards these to other teams), ids (logs: {correlation_id, trace_id, request_id, tenant…} of the request), note}]; append=true adds to the step's attachments instead of replacing them. insert=true puts a new step at this order and moves the later steps down one (chain links follow); remove=true deletes the step at this order and moves the later ones up. A clue the user added (another team's reply, a query result) that changes the story can be a step of its own: insert it with clue_id (the clue's id) and team (who gave it, e.g. SBPA team); the app shows the clue word for word, so no attachments are needed. Keep minor clues off the path. toggle: a feature toggle or config value switched at a point in time (found in the git history of the landscape or product config repository) is a step too: {name, value (ON/OFF or the new value), previous, scope (landscape / tenant / solution), repo, commit, author, at (ISO 8601 time of the commit or deploy)}; insert it at the place its time has among the other steps, with status warning (failed when it is the likely cause) and a title saying what changed and what it means for the bug; null removes it. started_at, ended_at: ISO 8601 time of the step's first and last log line (for the timeline; the app falls back to the log lines' own times). compare (a failed step): the log lines of this request next to those of a good request of the same kind {good_label (which request, e.g. its time and tenant), good: [its log lines in time order], bad_label, bad: [the failed request's log lines in time order], note: where they part and what decided it, one line}; the app lines them up and marks the first line where they differ; null removes it.",
             ["incident_id": str, "order": int, "label": str, "title": str, "time": str,
              "status": enumStr(["ok", "failed", "skipped", "not_found", "warning", "unknown"]), "result": str, "detail": str,
              "attachments": ["type": "array"], "append": bool,
              "insert": bool, "remove": bool, "clue_id": str, "team": str,
              "started_at": str, "ended_at": str, "compare": ["type": "object"], "toggle": ["type": "object"]],
             required: ["order"]),
        tool("incident_hypothesis", "Record a guess about the cause of an incident and how sure you are; each investigating thread keeps its own guess up to date as it finds evidence. label: 1, 2, 3…; status: testing, leading, confirmed, needs_data (cannot settle it without data you cannot read), ruled_out; confidence 0-100; note: what you are checking now or the deciding evidence, one short line. Text is shown to the user, in the user's language.",
             ["incident_id": str, "label": str, "title": str, "confidence": int,
              "status": enumStr(["testing", "leading", "confirmed", "needs_data", "ruled_out"]), "note": str, "thread_id": str],
             required: ["label"]),
        tool("incident_read", "Read everything recorded for an incident so far (steps, guesses, root cause…).",
             ["incident_id": str]),
        tool("browser", "Child threads only. Use the ClaudeTeam app's built-in browser (a window the user can see) to test a web app or read a page. One tool, many actions. action: open (url; new_tab=true for a new tab; waits for the page to load; also shows the window), read (visible text of the page or of selector, plus title and url; max_chars default 20000), html (outerHTML of selector, default the whole page), screenshot (PNG file path; read it with the Read tool to see the page; full_page not supported; optional selector to crop to one element), console (console messages and JS errors since the last call; clear=true by default), tabs (list open tabs), select_tab (index), close_tab (index), back, forward, reload, wait (selector appears, or ms; timeout_ms default 10000), click (selector), type (selector, text; submit=true presses Enter after), eval (script: the body of an async JS function, use return to give a value; result is JSON). click, type and eval change the page and ask the user first. The browser shares cookies with the user's own sign-ins in it: never read or send secrets from it. To test code you changed, start the dev server with the terminal tool first, then open its URL.",
             ["action": enumStr(["open", "read", "html", "screenshot", "console", "tabs", "select_tab", "close_tab", "back", "forward", "reload", "wait", "click", "type", "eval"]),
              "url": str, "new_tab": bool, "selector": str, "text": str, "submit": bool, "script": str, "index": int,
              "ms": int, "timeout_ms": int, "max_chars": int, "clear": bool],
             required: ["action"]),
        tool("terminal", "Child threads only. Use the ClaudeTeam app's built-in terminal (a panel the user can see and type in) for commands that keep running, such as a dev server, or that the user may want to watch. action: run (command; opens a new terminal tab in the thread's folder, or in cwd if given, or reuses tab=index to type into a running one; waits wait_ms, default 1500, then returns the last lines of output; asks the user first), read (tab index, lines default 60), list (open tabs), close (tab). Start a dev server with run, check with read that it is up, then use the browser tool on its URL. Do not run a dev server with the Bash tool.",
             ["action": enumStr(["run", "read", "list", "close"]), "command": str, "cwd": str, "tab": int, "lines": int, "wait_ms": int, "title": str],
             required: ["action"]),
        tool("review_checks", "Review threads started by the app only. Record the findings of your code review, shown to the user as one line per check: the whole list each time (it replaces the earlier one), at most 12, most important first. checks: [{lens: correctness|performance|security|usability, claim: what was checked or what is wrong (one short line), verdict: holds (checked, fine) | broken (a real problem, only with proof) | open (not settled), evidence: the deciding fact (one line), file: absolute path, line, proof: failing test code or the command that shows the problem}].",
             ["checks": ["type": "array"]], required: ["checks"]),
        tool("request_review", "Orchestrator only. Start the app's own code review, the same as the shield button in a thread's header: another engine or model reviews the changes against the project's review criteria and the findings come back as a [thread-report] with a [review …] part. With thread_id: review a work thread's changes (kind review, the default; mutation = Mutation Test the Changes; ticket = Write Tests from the Ticket). Without thread_id: review the branch checked out in the project folder against base (default main or master), for code nobody wrote in a thread. Use this whenever the user asks for a code review; do not do it with a plain research thread.",
             ["thread_id": str, "kind": enumStr(["review", "mutation", "ticket"]), "base": str]),
    ]
}
