# TASKS

Mỗi task là một thread riêng. Model đề xuất: **Opus** cho phần lõi khó (process, đồng thời, giao thức, điều phối), **Sonnet** cho phần rõ đặc tả (khung, UI theo mẫu, script). Mỗi task push thẳng lên `main` của `iamcot/claude-team`.

**Cổng test:** sau mỗi mốc (M1, M2, M3…) dừng để người dùng chạy thử trên Mac thật, rồi mới mở task của mốc sau. Trong một mốc, các task cùng "đợt" chạy song song được.

## Phần chung, dán vào đầu mọi prompt

> Repo `iamcot/claude-team` (nhánh `main`, push thẳng lên main, người dùng đã đồng ý). Đọc `CLAUDE.md`, `docs/PLAN.md`, `docs/DECISIONS.md` trước khi làm. Repo `iamcot/deskbuddy` chỉ để tham khảo cách làm (file cụ thể được nêu trong task), không sửa repo đó. Môi trường cloud không có Swift/macOS: build và test chạy trên GitHub Actions (`.github/workflows/ci.yml`, runner `macos-15`). CI macOS vẫn chạy sau mỗi push nhưng không cần chờ (người dùng quyết định 2026-12-07): push xong là báo; chỉ đọc log CI (`gh api repos/iamcot/claude-team/commits/<sha>/check-runs`) khi người dùng báo lỗi build. Trước khi push: `git fetch origin main && git rebase origin/main` vì có thể có thread khác vừa push. Mọi chữ hiển thị trong app và prompt bằng tiếng Anh; docs và commit tiếng Việt. Có quyết định hoặc bài học mới thì ghi vào `docs/DECISIONS.md`. Xong thì báo: đã làm gì, commit nào, CI xanh chưa, người dùng cần test gì.

## Tiến độ (cập nhật 2026-12-07)

**Giai đoạn hiện tại: sửa lỗi và mở rộng.** Người dùng coi phần lõi của app là xong (quyết định 2026-12-07): không còn mốc M3+ nữa. Việc còn lại là một backlog xếp theo ưu tiên (bên dưới); mỗi mục là một thread riêng, vẫn push thẳng `main`, không chờ CI, dừng cho người dùng test sau mỗi mục hoặc nhóm mục nhỏ.

**Đã xong (mốc cũ, giữ để tra cứu)**
- M0: spike giao thức trên Mac công ty, proxy giữ prompt cache (TTL 1h), ~27k token dùng chung giữa các phiên.
- M1 (T01–T05): cửa sổ orchestrator, thẻ duyệt quyền, chọn model, cây Files + tab file, `scripts/build-app.sh`.
- M2 (T06–T07): `spawn_thread` (worktree riêng, mode `work`/`research`, tối đa 3 thread cùng lúc), báo cáo về orchestrator thành thẻ, tab Threads theo trạng thái, chia đôi màn hình.
- M3 (T08, T09, T15): chat thread ở cột phải, Done/Reopen/idle stop/khôi phục, thông báo macOS, Mở trong Terminal/VS Code, Settings, Monaco (xem/sửa/lưu/diff). Người dùng đã test.
- M4 (T10, T11): nhiều project chạy song song, memory + instructions, handoff orchestrator, Project Settings.
- M5 (T12, T13, T14): `scripts/release.sh` (ký, notarize, DMG), commit/push + xoá worktree, chi phí + cảnh báo cache, Settings → Diagnostics. Người dùng báo test xong 2026-12-08.

**Chưa test trên máy:** hai lỗi đã sửa trước M3 (thread báo cáo sớm vì lượt đầu chỉ có lời hứa; chữ orchestrator bị cắt khi báo cáo tới giữa lượt), mục 1–2 dưới đây là việc xác nhận lại hai lỗi đó.

## Backlog (ưu tiên giảm dần)

Tag: **[Opus]** lõi khó (process, đồng thời, giao thức), **[Sonnet]** rõ đặc tả (UI, script, tài liệu). Mỗi mục: Bug / Việc mới, cỡ S/M/L.

| # | Loại | Model | Cỡ | Việc |
| --- | --- | --- | --- | --- |
| B1 | Bug | Opus | M | Xác nhận trên máy thật: chữ orchestrator không bị cắt/lặp khi báo cáo thread tới giữa lượt (sửa ở `ChatLog.appendReport`, chưa test). Nếu vẫn lỗi: kiểm `sendWhileBusy` vs `deliverReport`, thêm test bằng fake claude chen báo cáo giữa stream. |
| B2 | Bug | Opus | M | Xác nhận: thread không gửi báo cáo sớm khi lượt đầu chỉ là lời hứa ("để tôi làm ngay"). Heuristic hiện tại (lượt đầu không tool + tin <600 ký tự → nhắc một lần) có thể sót; cân nhắc tín hiệu rõ hơn (thread phải gọi `report()` hoặc kết thúc có tool call). Cũng áp dụng cho thread `research`. |
| F1 | Mới | Opus | M | **Context % và Compact thủ công** (đặc tả bên dưới). |
| F2 | Mới | Sonnet | S | Kiểm tra chạy thật trên Mac: `scripts/release.sh` + notarize (T12 chưa chạy thử với tài khoản thật), sửa `docs/RELEASE.md` theo kết quả; thử workflow `release.yml` với tag `v0.x`. |
| F3 | Mới | Opus | L | T16: LSP cho Monaco (TS/Node, Java; Settings bật/tắt từng server, nút Kiểm tra). Làm sau cùng vì ít người dùng non-dev cần. Đặc tả ở mục T16. |
| F4 | Mới | Sonnet | S | Chia đôi màn hình, prompt tiếng Anh giữa các phiên, thread `work` ngoài git: ghi lại lỗi người dùng gặp khi dùng thật vào backlog này (mục trống, thêm khi có). |
| F5 | Mới | Opus | L | **Incident (tìm root cause từ ticket Jira)**: code đã push 2026-12-16, chờ người dùng build và test (Investigate từ Jira, tab Incident, nhóm Incidents ở sidebar, Continue/Start Fresh). Thiết kế ở `docs/DECISIONS.md`. |
| F6 | Mới | Opus | L | **Phản biện chéo code của thread work**: code đã push 2026-12-18, chờ người dùng build và test (bấm nút khiên ở header thread work → thread phản biện ẩn trên engine khác, badge ở danh sách và header, nút Send Problems to Thread, tiêu chí ở note `review/*.md`). Thiết kế ở `docs/DECISIONS.md`. |
| F7 | Mới | Opus | M | **Mutation test và test mù từ ticket**: code đã push 2026-12-18, chờ người dùng build và test (menu nút khiên ở header thread work → Mutation Test the Changes, Write Tests from the Ticket; chạy trên bản sao ở `.claude-team/checks/`). Thiết kế ở `docs/DECISIONS.md`. |
| F8 | Mới | Opus | M | **Tab Checks của thread work**: code đã push 2026-12-18, chờ người dùng build và test (công tắc Chat / Checks dưới header, thanh điều hướng ‹ › J/K, diff có đánh dấu, bằng chứng mở dưới dòng). Thiết kế ở `docs/DECISIONS.md`. |
| F9 | Mới | Opus | S | **Tab Code: breadcrumb đường dẫn + Changes dạng cây**: code đã push 2026-12-18, chờ người dùng build và test (bấm đoạn đường dẫn để xem file cùng thư mục, Copy Path, cây thay đổi có +/− ở sidebar và tab Code của thread). Tiếp theo có thể làm: giao diện kiểu VS Code, nhảy giữa thay đổi trong diff. Thiết kế ở `docs/DECISIONS.md`. |
| F10 | Mới | Opus | S | **Tab Code theme Dracula, diff một cột**: code đã push 2026-12-18, chờ người dùng build và xem (ô chọn theme góc dưới phải, nút Side by Side / Inline trên breadcrumb). Thiết kế ở `docs/DECISIONS.md`. |

Thứ tự đề xuất: B1 → B2 → F1 → F2 → (lỗi mới phát sinh) → F3.

### F1 · Context % và nút Compact (đặc tả)

Cơ chế đã kiểm tra trong tài liệu Claude Code (code.claude.com, trang Agent SDK "slash commands" và "headless"):
- `/compact` chạy được trong `-p` stream-json: gửi tin người dùng có nội dung `/compact` (có thể kèm hướng dẫn, ví dụ `/compact keep the open thread list`). Cần phiên đã có hội thoại; nếu chưa đủ tin, kết quả `success` với chữ "Not enough messages to compact." và không có `compact_boundary`.
- Khi compact xong (thủ công hay tự động) stream có event `{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"manual"|"auto","pre_tokens":N}}`. Danh sách `slash_commands` trong `system/init` có `compact` và `context`.
- Mặc định `claude -p` tự compact theo cửa sổ `auto` do Anthropic chỉnh theo model; muốn đổi thì đặt auto-compact window trong settings (không bắt buộc).
- Chưa có tài liệu cho: event báo "sắp compact" (có issue xin thêm `compact_started`), nên UI chỉ hiện trạng thái "Compacting…" từ lúc app gửi `/compact`; với compact tự động thì chỉ biết sau khi có `compact_boundary`.

Việc cần làm:
1. Context %: tính từ `usage` của lượt assistant cuối (input + cache_read + cache_creation) chia cho cửa sổ context của model (lấy từ `modelUsage.contextWindow` trong `result` nếu có, không thì bảng cố định trong code theo tên model, 200k mặc định). Hiện thanh nhỏ "Context x%" ở header/thanh trạng thái của orchestrator và của từng thread; cam ≥70%, đỏ ≥90%.
2. Nút Compact (menu ⋯ hoặc thanh Context): gửi `/compact` qua `SessionHost.send`, chặn khi phiên đang busy (xếp hàng sau `result`), hiện "Compacting…", khi có `compact_boundary` thì ghi một dòng "Compacted (was N tokens)" vào chat (dòng hệ thống, không phải bong bóng) và cập nhật % sau lượt kế tiếp. Không tính cost của lượt compact vào cảnh báo cache (cache sẽ miss ngay sau compact, bình thường).
3. Quan hệ với handoff T10: handoff (tóm tắt + phiên mới) vẫn là cơ chế chính cho orchestrator khi vượt ngưỡng; Compact thủ công là lựa chọn nhanh hơn, giữ cùng session. Ngưỡng cảnh báo cam gợi ý "Compact" hoặc để handoff tự chạy. Ghi quyết định này vào `DECISIONS.md` khi làm.
4. Spike nhỏ trước khi code (Sonnet, 15 phút, trong `spike/`): chạy 2 lượt rồi gửi `/compact` qua stream-json trên Mac công ty, in ra các event nhận được (xác nhận `compact_boundary`, có `result` riêng cho lượt compact hay không, proxy có chặn không). Có kết quả mới làm bước 1–3.
5. Test lõi bằng fake claude: giả lập `compact_boundary`, kiểm hàng đợi khi busy.

## Bảng tóm tắt (mốc cũ, đã xong, chỉ để tra cứu; việc đang làm xem Backlog ở trên)

| ID | Mốc | Đợt | Model | Việc | Phụ thuộc |
| --- | --- | --- | --- | --- | --- |
| T01 | M1 | 1 | Sonnet | XONG · Khung Swift package + CI macOS | không (chạy song song với M0) |
| T02 | M1 | 2 | Opus | XONG · `StreamEvent` parser + `SessionHost` | T01 |
| T03 | M1 | 2 | Sonnet | XONG · Socket server + `claudeteam-mcp` bằng Swift | T01 |
| T04 | M1 | 2 | Sonnet | XONG · SQLite store + `TranscriptLoader` | T01 |
| T05 | M1 | 3 | Opus | XONG · Cửa sổ chat orchestrator + thẻ quyền, nối mọi phần M1 | T02, T03, T04 + báo cáo spike M0 |
| T06 | M2 | 1 | Opus | XONG · `ThreadManager`: spawn_thread, worktree, báo cáo về orchestrator | T05 + người dùng test M1 |
| T07 | M2 | 2 | Sonnet | XONG · Navigator thread theo trạng thái + thẻ báo cáo | T06 |
| T08 | M3 | 1 | Opus | XONG (chờ test) · Split view, Done/Reopen, idle stop, khôi phục khi mở lại app | T07 + người dùng test M2 |
| T09 | M3 | 1 | Sonnet | XONG (chờ test) · Thông báo macOS, Mở trong Terminal / VS Code, cửa sổ Settings | T07 + người dùng test M2 |
| T10 | M4 | 1 | Opus | XONG (chờ test) · Nhiều project, memory, handoff orchestrator | T08 + người dùng test M3 |
| T11 | M4 | 1 | Sonnet | XONG (chờ test) · UI thêm/xoá project, Settings theo project | T08 + người dùng test M3 |
| T12 | M5 | 1 | Sonnet | XONG (chờ chạy thử) · Ký Developer ID, notarize, DMG, hướng dẫn cài cho team | T10 |
| T13 | M5 | 1 | Sonnet | XONG (chờ test) · Nút commit/push, xoá worktree, chi phí và tỉ lệ cache hit | T10 |
| T14 | M5 | 1 | Sonnet | XONG (chờ test) · Kiểm tra hệ thống + gói chẩn đoán | T10 |
| T15 | M3 | 2 | Opus | XONG (chờ test) · Monaco trong WKWebView: cây file, xem/sửa/lưu, diff worktree | T08 |
| T16 | backlog F3 | - | Opus | LSP cho Monaco: language server local (TS/Node, Java…) nối qua app | T15 + người dùng test M3 |

Opus: T02, T05, T06, T08, T10, T15, T16 (7 task). Sonnet: 9 task.

**Prompt caching áp dụng cho mọi task** (xem `docs/PLAN.md` mục Prompt caching, `docs/DECISIONS.md`): mọi phiên `claude` dùng cùng `--append-system-prompt`, cùng danh sách tool tĩnh, cùng model/effort, có `--exclude-dynamic-system-prompt-sections` và TTL 1h; vai trò và task ở tin người dùng đầu tiên.

---

## T01 · Sonnet · Khung Swift package + CI

Tạo Swift package ở gốc repo, `swift-tools-version: 5.10`, `platforms: [.macOS(.v14)]`:
- Library `ClaudeTeamCore` (`Sources/ClaudeTeamCore/`): Foundation only, không import SwiftUI/AppKit, để test được. Thêm file `Version.swift` với `public enum ClaudeTeamCore { public static let version = "0.1.0" }`.
- Executable `ClaudeTeam` (`Sources/ClaudeTeam/`): app SwiftUI tối thiểu (`@main struct ClaudeTeamApp: App` với `WindowGroup` hiện "ClaudeTeam" + version từ Core). Gọi `NSApplication.shared.setActivationPolicy(.regular)` để chạy được từ `swift run`.
- Executable `claudeteam-mcp` (`Sources/ClaudeTeamMCP/`): `main.swift` tạm in phiên bản rồi thoát; T03 sẽ viết thật.
- Test target `ClaudeTeamCoreTests` (XCTest) với một test cho version.
- Thư mục `Tests/Fixtures/` chép `spike/tests/fake_claude.py` vào làm claude giả cho test sau này (giữ bản trong spike).
- `.github/workflows/ci.yml`: chạy khi push và pull_request. Job `swift` trên `macos-15`: `swift build` và `swift test`. Job `spike` trên `ubuntu-latest`: `python3 -m unittest discover -s spike/tests`.
- `scripts/run.sh`: `swift build && .build/debug/ClaudeTeam` cho người dùng chạy thử.
- Cập nhật README phần "Build".

Xong khi: CI xanh cả hai job.

## T02 · Opus · StreamEvent parser + SessionHost

Trong `ClaudeTeamCore`:
- `StreamEvent`: enum giải mã từng dòng stdout của `claude -p --output-format stream-json --verbose --include-partial-messages`: `systemInit(sessionId, model, tools, mcpServers, capabilities)`, `assistant(message)`, `user(message)`, `streamDelta(text)`, `result(subtype, isError, text, totalCostUSD, sessionId, usage)`, `apiRetry(attempt, maxRetries, delayMs, errorStatus, error)`, `other(type, subtype, raw)`. Field lạ thì bỏ qua, không throw. Content block: text, tool_use (id, name, input JSON), tool_result. Lưu ý `result` có thể `subtype: "success"` nhưng `is_error: true`.
- `SessionConfig`: đường dẫn claude, cwd, model, resume/sessionId, mcpConfig JSON, permissionPromptTool, permissionMode, allowed/disallowed tools, appendSystemPrompt, env thêm (luôn có `ENABLE_TOOL_SEARCH=false`). Hàm `arguments()` dựng đúng cờ như `docs/PLAN.md` mục "Cờ khi chạy claude". Không dùng `--bare`.
- `SessionHost` (actor hoặc class có queue riêng): `start()`, `send(text)` (ghi `{"type":"user","message":{"role":"user","content":...}}` + `\n`), `interrupt()` (SIGINT), `stop()` (đóng stdin, chờ, rồi SIGTERM), luồng event ra ngoài qua `AsyncStream<StreamEvent>` hoặc callback, `state`: `starting | busy | idle | stopped | failed(reason)`. Có hàng đợi: gửi khi đang busy thì xếp hàng, gửi tiếp khi có `result`. Process chết bất thường thì `failed`; `restart()` dùng `--resume <sessionId>`; nếu resume thoát ngay (session-id không còn) thì báo lỗi rõ để caller mở phiên mới (bài học deskbuddy). Đọc stdout theo dòng, chịu được dòng rất dài.
- `ClaudeLocator`: dò binary `claude` (setting → `~/.local/bin/claude` → `~/.claude/local/claude` → `/opt/homebrew/bin/claude` → `/usr/local/bin/claude`).
- `NowStamp.make(date, tz)` → `[now 2026-12-07T19:53:00+07:00 Mon Asia/Ho_Chi_Minh]`, và `NowStamp.strip(text)`.
- Test: parser với các dòng JSON mẫu (chép từ output thật trong `spike/`), SessionHost chạy với `Tests/Fixtures/fake_claude.py` (gọi qua `/usr/bin/env python3`): 3 lượt, hàng đợi khi busy, resume, process chết.

Tham khảo: `deskbuddy/Sources/DeskBuddy/BrainSession.swift`, `BrainEvent.swift`.

## T03 · Sonnet · Socket server + claudeteam-mcp

Port `spike/claudeteam_mcp.py` và `FakeApp` trong `spike/spike.py` sang Swift, giữ đúng giao thức:
- `ClaudeTeamCore/AppSocket/`: `SocketProtocol` (Codable `Request{id, token, method, params: JSON, thread_id}`, `Response{id, ok, result?, error?}`, kiểu `JSONValue`), `AppSocketServer` (Unix socket bằng POSIX `socket/bind/listen/accept`, tạo `~/.claudeteam/run/` 0700, socket 0600, token ngẫu nhiên ghi `~/.claudeteam/run/token` 0600, xoá socket cũ khi khởi động, mỗi kết nối đọc một dòng → `dispatcher(method, params, threadId) async -> Result` → ghi một dòng; sai token trả `bad_token`), `AppSocketClient` (dùng trong MCP).
- `Sources/ClaudeTeamMCP/main.swift`: MCP stdio (JSON-RPC 2.0 từng dòng): `initialize` (trả protocolVersion client gửi, `capabilities.tools`), `tools/list`, `tools/call` → chuyển sang app qua `AppSocketClient`, `ping`; bỏ qua notification. Danh sách tool **tĩnh, giống hệt cho mọi phiên** (để dùng chung cache); app kiểm tra quyền theo `thread_id` khi gọi và trả `not_allowed_for_role` nếu không được phép. `permission_prompt` trả text là JSON `{"behavior":"allow","updatedInput":…}` hoặc `{"behavior":"deny","message":…}`. Lỗi app → `isError: true`, không làm chết server.
- Test: server + client khứ hồi, sai token, quyền file socket; chạy binary `claudeteam-mcp` với stdin giả lập initialize/tools/list/tools/call qua một server test.

Tham khảo: `deskbuddy/Sources/DeskBuddy/AppSocketServer.swift`, `deskbuddy/Sources/DeskBuddyMCP/main.swift`.

## T04 · Sonnet · SQLite store + TranscriptLoader

- `ClaudeTeamCore/Store/Database.swift`: wrapper mỏng trên `import SQLite3` của hệ thống (không thêm dependency), WAL, prepared statement, migration theo `schema_version`.
- Schema v1:
  - `projects(id TEXT PK, name, folder, orchestrator_session_id, model, created_at, updated_at)`
  - `threads(id TEXT PK, project_id, title, mode 'code'|'research', status 'queued'|'running'|'needs_you'|'review_ready'|'done'|'failed', session_id, worktree_path, branch, created_at, updated_at, resolved_at, last_summary)`
  - `thread_events(id INTEGER PK, thread_id, at, kind, payload_json)` (spawn, report, status_change, permission; không lưu nội dung chat)
  - `permissions(project_id, tool_pattern, decision, created_at)` cho "Luôn cho phép"
- `ProjectStore`, `ThreadStore`: CRUD, mỗi thao tác ghi đúng một hàng. Model Swift `Project`, `ChatThread` (tránh tên `Thread`), `ThreadStatus`.
- `TranscriptLoader`: tìm `~/.claude/projects/*/<sessionId>.jsonl` (tên thư mục = cwd với mọi ký tự không phải chữ/số thay bằng `-`; tên dài quá 200 ký tự thì bị cắt + hash, nên tìm bằng glob theo sessionId), đọc thành `[TranscriptEntry(role, text, toolUses, timestamp)]`, bỏ dòng `[now …]` đầu tin người dùng, nhận diện `[thread-report …]` và `[handoff]` thành loại riêng. Dòng hỏng thì bỏ qua.
- Test với DB tạm và file JSONL mẫu.

Tham khảo: `deskbuddy/Sources/DeskBuddy/MeetingStore.swift` (migrate), `TranscriptLoader.swift`.

## T05 · Opus · Cửa sổ orchestrator (hoàn tất M1) · XONG 2026-12-07

Nối T02–T04 thành app chạy được cho **một** project:
- Lần đầu: chọn folder project (NSOpenPanel), lưu vào `projects`.
- Khởi động `AppSocketServer` và orchestrator `SessionHost`: cwd = folder project; `--append-system-prompt` = prompt CHUNG `Resources/team_prompt.md` (giống hệt cho mọi phiên, nói rằng vai trò và task nằm ở tin đầu tiên); vai trò orchestrator (`Resources/orchestrator_role.md`: điều phối, việc sửa code giao cho thread con, câu hỏi nhanh thì tự trả lời, trả lời tiếng Việt) gửi ở **tin người dùng đầu tiên** của phiên mới; orchestrator không được sửa file: app tự từ chối Edit/Write/NotebookEdit của orchestrator trong `permission_prompt` thay vì bỏ tool khỏi danh sách; `--permission-prompt-tool mcp__claudeteam__permission_prompt`; resume `orchestrator_session_id`.
- Cửa sổ: sidebar trái (tên project, chỗ trống cho thread), chat ở giữa. Bong bóng người dùng/assistant, Markdown, streaming từ `streamDelta`, hiện tool call gọn (tên + tóm tắt tham số), ô nhập (Enter gửi, Shift+Enter xuống dòng), nút Dừng (interrupt). Chữ chọn được bằng NSTextView chỉ đọc, không dùng `.textSelection` (xem DECISIONS). ⌘C/V/A qua responder chain.
- Mở lại app: hiện lịch sử từ `TranscriptLoader`, tiếp tục đúng session.
- `PermissionBroker`: method socket `permission_prompt` → thẻ trong chat "Cho phép / Luôn cho phép / Từ chối" với tên tool + tham số; "Luôn cho phép" lưu bảng `permissions` theo project và áp dụng ngay lần sau (Bash khớp theo từ đầu, không tự khớp lệnh ghép `;` `&&` `|` `$(`).
- Badge model trên header (Haiku/Sonnet/Opus/Fable + nhập tên khác), đổi thì restart `--resume` với `--model` mới, giống `deskbuddy` `ChatView.modelBadge` và `AppDelegate.applyModel`. Model mặc định của project lưu ở `projects.model`.
- Thanh trạng thái: model, trạng thái phiên, chi phí lượt cuối, tỉ lệ cache hit (từ `SessionHost.usage`). Lỗi khởi động (không thấy claude, lỗi đăng nhập/proxy từ `result.is_error` hay `api_retry`) hiện rõ kèm gợi ý sửa.
- Tool tạm `ping_app` để kiểm tra. Các tool thread (`spawn_thread`…) chưa có ở M1.

Xong khi: CI xanh; ghi trong báo cáo các bước người dùng test M1 (chat nhiều lượt, duyệt quyền Bash, tắt mở lại app vẫn tiếp tục).

Tham khảo: `deskbuddy/Sources/DeskBuddy/ChatView.swift`, `ChatMessageView.swift`, `SelectableText.swift`, `PermissionBroker.swift`, `PermissionRules.swift`, `PermissionCardView.swift`.

## T06 · Opus · ThreadManager (M2 lõi)

- Tool cho orchestrator qua socket: `spawn_thread`, `list_threads`, `message_thread`, `read_thread`, `close_thread` đúng đặc tả `docs/PLAN.md`. Thread con có `report`, `memory_read`, `permission_prompt`. Danh sách tool theo `CLAUDETEAM_THREAD_ID` (`tools.list`).
- `spawn_thread(mode: code)`: `git worktree add <project>/.claude-team/worktrees/<slug> -b claude-team/<slug> <base_branch|HEAD>`; thêm `.claude-team/` vào `.git/info/exclude` của repo. `research`: cwd = folder project, tool chỉ đọc. Thread `code`: `--permission-mode acceptEdits`, Bash qua thẻ duyệt, được commit và push branch của nó, không push main/master, không force push (ghi vào system prompt của thread con, `Resources/thread_prompt.md`).
- `spawn_thread` có tham số `model` (tuỳ chọn, mặc định model của project), lưu vào cột `threads.model` (migration version 2 thêm cột); header thread con có badge đổi model như orchestrator.
- Thread con dùng đúng `SessionConfig` chung với orchestrator (mặc định cùng model, effort, `--append-system-prompt`, MCP config, cờ cache); chỉ khác cwd, permission mode, env `CLAUDETEAM_THREAD_ID`. Vai trò + task (`Resources/thread_role.md` + prompt từ `spawn_thread`) gửi ở tin đầu tiên. `research` có tuỳ chọn `fork_context: true` → `--resume <orchestrator> --fork-session` trong folder project.
- Giới hạn 3 thread chạy cùng lúc (setting), dư thì `queued`.
- Khi thread con có `result` và idle: status `review_ready` (hoặc `failed` nếu `is_error`), lưu `last_summary`, gửi vào orchestrator `[thread-report id=… title=… status=…]` + kết quả cuối ≤1500 ký tự. Orchestrator đang busy thì gom các báo cáo, gửi một tin khi idle. `report()` từ con gửi ngay theo cùng cách. Báo cáo là dữ liệu, không bao giờ là sự đồng ý của người dùng.
- Quyền của thread con hiện trong thread con, status `needs_you`.
- Mô hình quan sát được (ObservableObject/@Observable) cho UI T07. Tạm thời một danh sách thread đơn giản ở sidebar để test.
- Test lõi bằng fake claude: spawn, queue, báo cáo, gom báo cáo, close.

## T07 · Sonnet · Navigator + thẻ báo cáo (hoàn tất M2)

- Tab **Threads** ở cột phải (đã có khung từ T05): thread của project nhóm theo Running / Needs you / Ready for review / Done (thu gọn), badge số thread `needs_you`, spinner cho `running`, dòng `last_summary`.
- Trong chat orchestrator: tin `[thread-report …]` hiện thành thẻ (tiêu đề thread, trạng thái, tóm tắt, nút "Mở thread"), không phải bong bóng người dùng. Tương tự thẻ `[handoff]`.
- Bấm thread: tạm mở transcript chỉ đọc ngay trong cột phải (T08 thêm ô nhập "Steer this thread…").
- Xong khi CI xanh; ghi các bước người dùng test M2 (yêu cầu "sửa bug A và viết test cho B" sinh 2 thread song song, cả hai tự báo về).

## T08 · Opus · Chat thread con ở cột phải và vòng đời thread (M3 lõi)

- Cột phải (tab Threads): chat trực tiếp với thread con (cùng view chat như orchestrator, ô nhập "Steer this thread…", model picker riêng), nút ‹ về danh sách, nút phóng to; mở từ danh sách hoặc thẻ báo cáo; đóng/mở không ảnh hưởng process.
- Header: Done (dừng process, giữ transcript, status `done`, ghi `resolved_at`), Reopen (resume session, status `review_ready`), Thử lại khi `failed`.
- Idle 30 phút (setting) → dừng process, giữ session_id; gửi tin mới thì tự `--resume`.
- Mở lại app: khôi phục mọi thread; thread đang `running` lúc tắt → `failed` có nút Thử lại (resume) hoặc tự resume nếu bật setting.
- Test lõi bằng fake claude.

## T09 · Sonnet · Thông báo, Terminal, Settings (M3)

- `UNUserNotificationCenter`: thông báo khi thread sang `needs_you`, `review_ready`, `failed` (chỉ khi app không ở trước). Bấm thông báo mở đúng thread.
- Nút "Mở trong Terminal": mở Terminal.app chạy `cd <worktree> && claude --resume <session_id>` (AppleScript qua `NSAppleScript`, escape đường dẫn). Cảnh báo nếu thread đang chạy trong app (hai process cùng session).
- Nút "Mở trong VS Code": chạy `code <worktree>` nếu có CLI `code` (dò `/usr/local/bin/code`, `/opt/homebrew/bin/code`, `/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code`), không thì mở URL `vscode://file/<worktree>`.
- Cửa sổ Settings: đường dẫn claude (nút Dò lại), model mặc định, số thread tối đa, phút idle, tự resume khi mở app.

## T10 · Opus · Nhiều project, memory, handoff (M4 lõi)

- Mỗi project một orchestrator SessionHost riêng, chỉ chạy khi project được mở hoặc có thread đang chạy.
- Memory: `~/.claudeteam/projects/<id>/memory/*.md`, tool `memory_read(path?)` (không path thì liệt kê), `memory_write(path, content)` (chỉ orchestrator). Hướng dẫn project: `instructions.md` nối vào system prompt.
- Handoff: khi usage của orchestrator vượt ngưỡng (setting, mặc định 150k token context; không còn điều kiện sang ngày mới, 2026-12-08): xin tóm tắt + `[SUMMARY_DONE]`, app ghi `~/.claudeteam/projects/<id>/daily/YYYY-MM-DD.md`, mở phiên mới, gửi `[handoff]…[/handoff]` kèm danh sách thread chưa done.
- Test lõi.

## T11 · Sonnet · UI nhiều project (M4)

- Navigator: danh sách project, thêm (chọn folder, đặt tên), đổi tên, xoá (chỉ xoá khỏi app, không xoá folder/worktree), badge `needs_you` theo project.
- Settings theo project: model, số thread tối đa, permission mode mặc định cho thread `code`, sửa `instructions.md`.
- Khi thêm project: kiểm tra là git repo; nhắc chạy `claude` một lần trong folder để chấp nhận trust nếu cần.

## T12 · Sonnet · Phát cho team (M5)

- `scripts/release.sh`: build Release (`swift build -c release`), dựng `ClaudeTeam.app` (Info.plist, icon, nhúng `claudeteam-mcp` trong `Contents/MacOS`), ký Developer ID (`codesign --options runtime`), notarize (`xcrun notarytool submit --wait`), staple, đóng DMG. Biến cho team ID, keychain profile; không commit bí mật.
- Workflow GitHub tuỳ chọn chạy khi có tag, dùng secret.
- `docs/INSTALL.md` cho đồng nghiệp: yêu cầu, cài, cấu hình proxy trong `~/.claude/settings.json`, xử lý lỗi thường gặp.

## T13 · Sonnet · Commit/push, chi phí, cache (M5)

- (Diff đã có ở T15.)
- Nút "Commit & push" (hỏi message, mặc định gợi ý từ title thread) và "Xoá worktree" (khi done, cảnh báo nếu còn thay đổi chưa commit).
- Chi phí: cộng `total_cost_usd` và `TokenUsage` từ event `result` theo thread và theo project (lưu vào `thread_events` kind `usage`), hiện trên header và trong Settings, kèm tỉ lệ cache hit (đọc cache / tổng đầu vào) và cảnh báo khi một thread có cache hit < 50% sau lượt thứ 3 (gợi ý nguyên nhân: đổi model, proxy bỏ cache_control).

## T14 · Sonnet · Chẩn đoán (M5)

- "Kiểm tra hệ thống": claude tìm thấy + phiên bản, một lượt `claude -p` ngắn (đăng nhập + proxy), socket, DB, quyền thư mục `~/.claudeteam`, cảnh báo nếu nằm trong thư mục iCloud/Dropbox. Mỗi bước có cách sửa.
- "Tạo gói chẩn đoán": zip ra Desktop gồm phiên bản, kết quả kiểm tra, log (`~/.claudeteam/logs/`, xoay vòng 2 MB, không ghi nội dung chat), cấu hình đã che bí mật.

Tham khảo: `deskbuddy/Sources/DeskBuddy/Diagnostics.swift`, `DiagLog.swift`.

## T15 · Opus · Xem và sửa code bằng Monaco (M3)

- Đóng gói Monaco Editor (bản ESM/min từ npm `monaco-editor`, ghim phiên bản) vào `Resources/Monaco/` bằng script `scripts/fetch_monaco.sh` (tải một lần khi build, commit kết quả hoặc tải trong CI); app nạp từ file local qua `WKWebView` + `WKURLSchemeHandler` (`ctmonaco://`), không CDN.
- Panel "Code" cho mỗi thread (và cho folder project): cây file bên trái (bỏ `.git`, `node_modules`, `.claude-team`, theo `.gitignore` khi có thể), editor có tab, chọn ngôn ngữ theo đuôi file, theme sáng/tối theo hệ thống.
- Cầu nối Swift ↔ JS qua `WKScriptMessageHandler` (JSON): `openFile(path)` → nội dung, `saveFile(path, content, baseHash)` → ghi đĩa (từ chối nếu file đã đổi kể từ lúc mở, hỏi ghi đè hoặc tải lại), `listDir`. Chỉ cho đường dẫn nằm trong worktree/project (chống `..` và symlink ra ngoài).
- Theo dõi file đổi trên đĩa (FSEvents/DispatchSource) để báo "thread vừa sửa file này" và tải lại khi chưa có thay đổi chưa lưu.
- Diff: Monaco diff editor giữa `git show <base>:<path>` và file trong worktree, danh sách file đổi từ `git diff --name-status <base>`; cột phải sửa được và lưu như trên.
- Ngôn ngữ MVP: dùng sẵn của Monaco (tô màu ~80 ngôn ngữ; gợi ý và kiểm lỗi JS/TS/HTML/CSS/JSON).
- Test lõi (Swift): kiểm đường dẫn an toàn, lưu có kiểm baseHash, danh sách file diff. Giao diện để người dùng test.

## T16 · Opus · LSP cho Monaco (M5)

- `monaco-languageclient` + `vscode-ws-jsonrpc` đóng gói trong `Resources/Monaco/`.
- App chạy language server local theo ngôn ngữ, cấu hình trong Settings (đường dẫn, bật/tắt): `typescript-language-server --stdio` (Node/TS/JS), `jdtls` (Java, cần JDK), tuỳ chọn `pyright-langserver --stdio`, `gopls`. Mỗi (worktree, ngôn ngữ) một process, dừng khi đóng panel lâu.
- Nối stdio của server với WebView qua cầu nối message (không mở cổng mạng); `rootUri` = worktree.
- Không có server thì quay về chế độ của T15, không báo lỗi khó hiểu. Settings có nút "Kiểm tra" cho từng server.
- Tài liệu `docs/LSP.md`: cài server cho Java/Node trên máy công ty.
