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
  --append-system-prompt <prompt CHUNG, giống hệt ở mọi phiên>
  --exclude-dynamic-system-prompt-sections
env: ENABLE_TOOL_SEARCH=false, CLAUDE_CODE_PROMPT_CACHE_TTL=1h, CLAUDETEAM_* ; không dùng --bare (xem DECISIONS)
```

### Tool MCP

| Tool | Ai dùng | Việc |
| --- | --- | --- |
| `spawn_thread(title, prompt, mode, base_branch?, model?)` | orchestrator | Tạo thread con. `mode`: `code` (worktree + branch riêng, được sửa, commit, push branch) hoặc `research` (chỉ đọc, chạy trong folder project) |
| `list_threads(status?)` | orchestrator | Liệt kê thread + trạng thái |
| `message_thread(thread_id, text)` | orchestrator | Gửi thêm chỉ dẫn. Idle → gửi; bận → xếp hàng; chờ quyền → từ chối |
| `read_thread(thread_id, last_n?)` | orchestrator | Kết quả cuối của thread, cắt ngắn |
| `close_thread(thread_id, note?)` | orchestrator | Mark done |
| `report(summary, status)` | thread con | Báo chủ động (bị chặn, cần quyết định) |
| `memory_read` / `memory_write` | cả hai (con chỉ đọc) | Ghi chú dài hạn của project |
| `permission_prompt` | cả hai | Đích của `--permission-prompt-tool` |
| `incident_open(jira_key?, title, source?)` | orchestrator | Mở incident (điều tra root cause) hoặc mở lại incident cũ cùng key |
| `incident_update` / `incident_step` / `incident_hypothesis` / `incident_read` | cả hai | Ghi kết quả điều tra có cấu trúc (root cause, chuỗi nguyên nhân, các bước của request lỗi kèm log/code, so sánh payload, giả thuyết, log còn thiếu) cho tab Incident. Thread gắn với incident qua `spawn_thread(incident_id)` |

Mọi phiên thấy **cùng một danh sách tool, cùng thứ tự** (xem mục Prompt caching). App kiểm tra quyền theo `thread_id` khi tool được gọi: thread con gọi tool của orchestrator thì nhận lỗi `not_allowed_for_role`. Thread con không tạo thread con khác.

### Luồng chính

1. Người dùng gõ vào orchestrator; app thêm dòng đầu `[now 2026-12-07T19:53:00+07:00 Mon Asia/Ho_Chi_Minh]`.
2. Orchestrator gọi `spawn_thread` → app `git worktree add <project>/.claude-team/worktrees/<slug> -b claude-team/<slug>`, tạo hàng `threads`, mở SessionHost con với `cwd` = worktree, gửi prompt đầu.
3. Con xong lượt (event `result` + idle) → thread sang `review_ready`.
4. App gửi vào orchestrator `[thread-report id=… title=… status=…]\n<kết quả cuối, ≤1500 ký tự>`. UI hiện thành thẻ báo cáo. Orchestrator bận → gộp nhiều báo cáo vào một lượt.
5. Người dùng mở thread con ở cột phải để chat thẳng, hoặc Done / Reopen.

### Tài nguyên

- Tối đa 3 thread chạy cùng lúc (Settings), dư thì xếp hàng.
- Thread idle 30 phút → dừng process, giữ `session_id`; tin kế tiếp tự `--resume`.
- Orchestrator: tool chỉ đọc (Read, Grep, Glob, `git log/status/diff`) + tool app. Khi context quá ngưỡng token: xin tóm tắt → phiên mới → gửi `[handoff]` kèm danh sách thread đang mở.

### Prompt caching

Cache của API khớp theo **tiền tố** (prefix) của request, không theo session: hai phiên khác nhau dùng chung cache nếu phần đầu request giống hệt nhau, cùng model, cùng tốc độ, trong cùng tổ chức ([docs](https://code.claude.com/docs/en/prompt-caching)). Request của Claude Code xếp theo thứ tự: system prompt (hướng dẫn lõi + định nghĩa tool) → project context (CLAUDE.md, memory) → hội thoại. Thư mục làm việc, OS, git status nằm trong hội thoại, không nằm trong system prompt; đường dẫn auto memory nằm trong system prompt trừ khi dùng `--exclude-dynamic-system-prompt-sections`.

Ba tầng dùng lại cache trong ClaudeTeam:

1. **Trong một phiên** (lớn nhất): mỗi lượt đọc lại toàn bộ lịch sử từ cache. Giữ phiên sống lâu (orchestrator dài hạn, thread con resume thay vì mở mới), không đổi model/effort/tool giữa chừng, TTL 1 giờ (`CLAUDE_CODE_PROMPT_CACHE_TTL=1h`) vì orchestrator và thread chờ review hay ngồi im quá 5 phút. API key/gateway mặc định chỉ 5 phút.
2. **Giữa các phiên** (orchestrator ↔ thread con ↔ thread con): phần system prompt + tool (hàng chục nghìn token) dùng chung được nếu mọi phiên giống hệt nhau ở: phiên bản `claude`, model, effort, danh sách tool MCP và built-in, nội dung `--append-system-prompt`, và có `--exclude-dynamic-system-prompt-sections`. Vì vậy:
   - Một prompt chung `Resources/team_prompt.md` cho mọi phiên; vai trò (orchestrator/thread) và nội dung task nằm ở **tin người dùng đầu tiên**, không nằm trong system prompt.
   - Một danh sách tool tĩnh cho mọi phiên; giới hạn theo vai trò làm ở app và bằng permission rule có phạm vi (ví dụ `Bash(rm *)`), **không** dùng `--disallowedTools` tên trần khác nhau giữa các phiên (tên trần xoá định nghĩa tool khỏi request khi tool search tắt).
   - Thread con mặc định dùng cùng model với orchestrator của project. Chọn model khác cho một thread thì thread đó không dùng chung cache giữa các phiên (cache trong phiên vẫn có).

   - Thread `research` chạy trong chính folder project nên dùng chung được cả phần CLAUDE.md đầu hội thoại; thread `code` ở worktree khác thư mục nên chỉ chung phần system prompt + tool.
3. **Fork**: thread cần toàn bộ ngữ cảnh của orchestrator (bàn tiếp một chủ đề) có thể tạo bằng `--resume <orchestrator> --fork-session`, lượt đầu đọc gần hết cache của orchestrator. Chỉ dùng cho thread `research` cùng thư mục; spike test `cache` đo trường hợp này.

Đo đạc: mỗi event `result` có `usage.cache_read_input_tokens`, `cache_creation_input_tokens`, `cache_creation.ephemeral_1h_input_tokens`. App cộng theo thread và project, hiện **tỉ lệ cache hit** = đọc cache / tổng đầu vào. Proxy/gateway công ty phải chuyển nguyên `cache_control` và header `anthropic-beta` (cho TTL 1h); nếu bỏ đi thì mọi lượt tính như đầu vào thường. Spike test `cache` kiểm tra điều này.

### Chọn model (giống deskbuddy)

- Danh sách: Haiku (nhanh nhất), Sonnet (cân bằng), Opus (giỏi nhất), Fable (sáng tạo), dùng alias của `claude --model`; thêm ô nhập tên model đầy đủ cho model riêng của proxy.
- Mỗi project có model mặc định (chọn khi tạo project, đổi trong Settings), dùng cho orchestrator và thread con.
- Header của mỗi thread (kể cả orchestrator) có badge tên model, bấm vào mở menu đổi model. Đổi model thì app dừng phiên rồi chạy lại `--resume <session> --model <mới>`; lịch sử giữ nguyên, lượt kế tiếp đọc lại toàn bộ lịch sử không có cache (ghi chú nhỏ ngay dưới menu).
- Orchestrator chọn model cho từng thread con qua tham số `model` của `spawn_thread` (việc đơn giản giao Sonnet, việc khó giao Opus). Người dùng vẫn đổi được sau đó.
- Model của từng thread lưu trong cột `threads.model`; thanh trạng thái hiện model đang chạy lấy từ event `system/init`.

## 3. UI

Bố cục theo giao diện project của Claude trên web (người dùng gửi ảnh mẫu 2026-12-07), ba cột cân đối:

- **Trái (sidebar):** danh sách project (Pinned, Recents), nút New project; dưới cùng là trạng thái `claude` (đường dẫn, phiên bản). Bấm project → đổi chat giữa và cột phải.
- **Giữa (project chat):** header tên project + menu (Change folder, Reveal in Finder, Open in VS Code). Chat với orchestrator; thẻ báo cáo của thread con nằm trong dòng chat, có link mở thread. Ô nhập bo tròn "Ask the orchestrator…", nút gửi/dừng ở góc phải ô; dưới ô là model picker, chi phí, cache, spinner khi đang chạy.
- **Phải (inspector, bật/tắt được):** hai tab **Threads** và **Context**. Threads: danh sách thread con theo nhóm Running / Needs you / Ready for review / Done; bấm một thread → mở chat của thread đó ngay trong cột phải (nút ‹ quay lại danh sách, nút ✓ Mark done, menu ⋯: Reopen, Open in Terminal, Open in VS Code, View code / diff), có ô nhập riêng "Steer this thread…" và model picker riêng. Context: folder, branch, session id, model, tổng chi phí và cache, quy tắc "Always allow" (xoá được), memory của project.
- Nút phóng to cột phải (thread chiếm cả cửa sổ) và nút ẩn/hiện cột phải trên toolbar.
- **Jira (2026-12-10):** sidebar có mục Jira ("My Issues") nằm giữa Projects và Changes; bấm vào mở tab Jira ở cột phải: đăng nhập Jira công ty (MCP server `https://mcp.jira.tools.sap/mcp`) và danh sách issue được giao cho mình, nhóm theo project. Chỉ đọc. Chi tiết ở `docs/DECISIONS.md`.
- **Incident (2026-12-16):** Jira có nút **Investigate**: app mở incident (bảng `incidents`), orchestrator mở 2–3 thread kiểm từng giả thuyết, các thread ghi kết quả bằng tool `incident_*`. Tab **Incident** ở cột phải vẽ từ dữ liệu đó: root cause + % chắc chắn + chuỗi nguyên nhân (bấm để mở bước), đường đi của request lỗi (mỗi bước mở log/code, "Open in editor" nhảy đúng dòng trong Monaco), payload lỗi so với lần thành công gần nhất, các giả thuyết đang kiểm, log còn thiếu (soạn sẵn yêu cầu gửi team đối tác); nút Fix it + add test, Post RCA lên Jira. Sidebar có nhóm Incidents (thu gọn, ẩn incident đã xong, Remove from list, Delete for good). Chi tiết ở `docs/DECISIONS.md`.

### Xem và sửa code trong app

- **Monaco Editor** (lõi của VS Code) nhúng trong `WKWebView`, đóng gói sẵn trong app (không tải từ CDN). Cây file của worktree (hoặc folder project) bên trái, editor có tab, lưu (⌘S) ghi thẳng xuống đĩa qua cầu nối Swift ↔ JS (`WKScriptMessageHandler`), cảnh báo khi file đổi trên đĩa (thread con vừa sửa).
- **Diff** cạnh nhau (Monaco diff editor) giữa worktree và base branch, theo file, sửa được ở cột phải.
- **Ngôn ngữ**: MVP dùng sẵn của Monaco: tô màu khoảng 80 ngôn ngữ (Java, Kotlin, Go, Python, SQL, YAML, Dockerfile…), gợi ý và kiểm lỗi cho JS/TS/HTML/CSS/JSON. Bước sau: LSP thật qua `monaco-languageclient`, app chạy language server local (`typescript-language-server` cho Node/TS, `jdtls` cho Java, có thể thêm `pyright`, `gopls`) và nối stdio của server với WebView.
- **Mở trong VS Code**: nút mở worktree bằng CLI `code` (hoặc URL `vscode://file/<path>`), cho việc nặng (debug, extension của công ty).
- Không dùng code-server: nặng, cần chạy server Node riêng.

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

- **M0 Spike** (`spike/`): đã chạy trên máy công ty (2026-12-07), kết quả trong `docs/DECISIONS.md`.
- **M1** Orchestrator một project (← đang chờ người dùng test): package Swift + CI macOS, SessionHost, socket + claudeteam-mcp, SQLite, cửa sổ chat, thẻ quyền.
- **M2** Thread con: spawn_thread, worktree, báo cáo về orchestrator, navigator theo trạng thái, giới hạn song song.
- **M3** Split view, Done/Reopen, idle stop + auto resume, khôi phục sau khi mở lại app, thông báo macOS, Mở trong Terminal / VS Code, xem và sửa code bằng Monaco + diff.
- **M4** Nhiều project, memory và hướng dẫn theo project, handoff orchestrator, Settings theo project.
- **M5** Phát cho team (ký, notarize, DMG), commit/push, chi phí và tỉ lệ cache theo thread, chẩn đoán, LSP cho Java/Node trong Monaco.

Sau mỗi mốc dừng cho người dùng test. Chi tiết task: `docs/TASKS.md`.

## Trình duyệt tích hợp

Cửa sổ Web trong Glass canvas (`Sources/ClaudeTeam/Web/`). Thread con dùng qua tool MCP `browser` (xem DECISIONS 2026-12-18).
