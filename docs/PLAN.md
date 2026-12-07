# PLAN: ClaudeTeam

> Bản đầy đủ có sơ đồ: doc "Plan: ClaudeTeam" (claude.ai artifact 89vHAmpfRuS3P8uF9XaDwX). File này là bản làm việc trong repo; khi lệch nhau thì file này thắng.

## 1. Mục tiêu

Công ty không cho dùng Claude Code cloud, chỉ dùng `claude` CLI local qua proxy. Mở nhiều terminal hoặc VS Code extension thì không có luồng điều phối chung. ClaudeTeam cho trải nghiệm giống project trên cloud:

- Navigator nhiều project, mỗi project gắn một folder/repo.
- Mỗi project một **thread orchestrator** dài hạn. Yêu cầu mới → orchestrator tự tạo **thread con**.
- Thread con xong lượt → tự báo về orchestrator; người dùng mở thread con ở cột phải để bàn thêm, hoặc Mark done.
- Duyệt quyền (Bash, sửa file ngoài phạm vi) bằng thẻ trong đúng thread.
- Phát cho cả team dùng (ký Developer ID, notarize).

## 2. Kiến trúc

```
Proxy công ty → Claude API
        ▲ HTTPS (env trong ~/.claude/settings.json)
claude -p (orchestrator)   claude -p (thread A)   claude -p (thread B)
 cwd: folder project        cwd: worktree A         cwd: worktree B
        ▲ stream-json stdin/stdout      │ claudeteam-mcp (stdio) → app.sock
ClaudeTeam.app (SwiftUI): UI · SessionHost × N · Socket server · SQLite
```

- **SessionHost** bọc một process `claude`: spawn, ghi stdin stream-json, đọc stdout từng dòng, parse event (`system/init`, `assistant`, `stream_event`, `user`, `result`, `system/api_retry`), trạng thái `starting | busy | idle | waitingPermission | stopped | failed`, hàng đợi tin gửi, resume khi process chết. Orchestrator và thread con dùng chung lớp này.
- **claudeteam-mcp**: executable stdio nhỏ, `claude` chạy nó qua `--mcp-config` (`--strict-mcp-config`). Mỗi `tools/call` chuyển sang app qua Unix socket, JSON từng dòng `{id, token, method, params, thread_id}` → `{id, ok, result|error}`. Env `CLAUDETEAM_SOCK`, `CLAUDETEAM_TOKEN`, `CLAUDETEAM_THREAD_ID`. Bản thử: `spike/claudeteam_mcp.py`.
- **SQLite** `~/.claudeteam/app.db`: `projects`, `threads`, `thread_events`, `permissions`, `schema_version`. Nội dung chat đọc từ `~/.claude/projects/<cwd-mã-hoá>/<session_id>.jsonl`.

### Cờ khi chạy `claude`

```
claude -p --input-format stream-json --output-format stream-json --verbose
  --include-partial-messages --replay-user-messages
  [--resume <id> | --session-id <uuid>] --model <model>
  --strict-mcp-config --mcp-config <json>
  --permission-prompt-tool mcp__claudeteam__permission_prompt
  --permission-mode <default|acceptEdits>
  --allowedTools <...> --disallowedTools <...>
  --append-system-prompt <vai trò>
env: ENABLE_TOOL_SEARCH=false, CLAUDETEAM_* ; không dùng --bare (xem DECISIONS)
```

### Tool MCP

| Tool | Ai dùng | Việc |
| --- | --- | --- |
| `spawn_thread(title, prompt, mode, base_branch?)` | orchestrator | Tạo thread con. `mode`: `code` (worktree + branch riêng, được sửa, commit, push branch) hoặc `research` (chỉ đọc, chạy trong folder project) |
| `list_threads(status?)` | orchestrator | Liệt kê thread + trạng thái |
| `message_thread(thread_id, text)` | orchestrator | Gửi thêm chỉ dẫn. Idle → gửi; bận → xếp hàng; chờ quyền → từ chối |
| `read_thread(thread_id, last_n?)` | orchestrator | Kết quả cuối của thread, cắt ngắn |
| `close_thread(thread_id, note?)` | orchestrator | Mark done |
| `report(summary, status)` | thread con | Báo chủ động (bị chặn, cần quyết định) |
| `memory_read` / `memory_write` | cả hai (con chỉ đọc) | Ghi chú dài hạn của project |
| `permission_prompt` | cả hai | Đích của `--permission-prompt-tool` |

Thread con không tạo thread con khác.

### Luồng chính

1. Người dùng gõ vào orchestrator; app thêm dòng đầu `[now 2026-12-07T19:53:00+07:00 Mon Asia/Ho_Chi_Minh]`.
2. Orchestrator gọi `spawn_thread` → app `git worktree add <project>/.claude-team/worktrees/<slug> -b claude-team/<slug>`, tạo hàng `threads`, mở SessionHost con với `cwd` = worktree, gửi prompt đầu.
3. Con xong lượt (event `result` + idle) → thread sang `review_ready`.
4. App gửi vào orchestrator `[thread-report id=… title=… status=…]\n<kết quả cuối, ≤1500 ký tự>`. UI hiện thành thẻ báo cáo. Orchestrator bận → gộp nhiều báo cáo vào một lượt.
5. Người dùng mở thread con ở cột phải để chat thẳng, hoặc Done / Reopen.

### Tài nguyên

- Tối đa 3 thread chạy cùng lúc (Settings), dư thì xếp hàng.
- Thread idle 30 phút → dừng process, giữ `session_id`; tin kế tiếp tự `--resume`.
- Orchestrator: tool chỉ đọc (Read, Grep, Glob, `git log/status/diff`) + tool app. Khi quá ngưỡng token hoặc sang ngày mới: xin tóm tắt → phiên mới → gửi `[handoff]` kèm danh sách thread đang mở.

## 3. UI

Ba cột: navigator (project → thread theo nhóm Đang chạy / Cần bạn / Chờ review / Xong), orchestrator ở giữa, thread con ở phải (split view). Header thread con: Done, Reopen, Mở trong Terminal (`claude --resume <id>` trong worktree), Xem diff.

| Trạng thái | Khi nào |
| --- | --- |
| `running` | Đang xử lý lượt |
| `needs_you` | Chờ duyệt quyền hoặc hỏi lại |
| `review_ready` | Xong lượt, đã báo orchestrator |
| `done` | Người dùng/orchestrator đánh dấu xong |
| `failed` | Process chết, lỗi API; nút Thử lại |
| `queued` | Chờ slot chạy |

## 4. Proxy

Biến mạng (`HTTPS_PROXY`, `NO_PROXY`, `NODE_EXTRA_CA_CERTS`, mTLS, `ANTHROPIC_BASE_URL`…) phải nằm trong khối `env` của `~/.claude/settings.json` hoặc managed settings, vì app mở từ Finder không có env của shell. Spike test `clean_env` kiểm tra điều này. App được dùng mạng bình thường (người dùng bỏ quy tắc cấm mạng, 2026-12-07).

## 5. Các mốc

- **M0 Spike** (`spike/`): chạy trên máy công ty, gửi báo cáo. ← đang ở đây
- **M1** Orchestrator một project: package Swift + CI macOS, SessionHost, socket + claudeteam-mcp, SQLite, cửa sổ chat, thẻ quyền.
- **M2** Thread con: spawn_thread, worktree, báo cáo về orchestrator, navigator theo trạng thái, giới hạn song song.
- **M3** Split view, Done/Reopen, idle stop + auto resume, khôi phục sau khi mở lại app, thông báo macOS, Mở trong Terminal.
- **M4** Nhiều project, memory và hướng dẫn theo project, handoff orchestrator, Settings theo project.
- **M5** Phát cho team (ký, notarize, DMG), xem diff + commit/push, chi phí theo thread, chẩn đoán.

Sau mỗi mốc dừng cho người dùng test. Chi tiết task: `docs/TASKS.md`.
