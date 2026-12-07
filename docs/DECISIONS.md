# DECISIONS

Đọc trước khi sửa. Muốn làm khác thì hỏi người dùng trước. Thêm mục mới khi có quyết định hoặc bài học.

## Kiến trúc (2026-12-07)

- **SwiftUI native + `claude` CLI stream-json**, không Electron/TUI. Tauri + Agent SDK TS chỉ là phương án dự phòng nếu cần đa nền tảng.
- **App tự quản process thread con**, không dựa vào agent teams (experimental, không tạo teammate ở chế độ `-p`) hay agent view / `claude --bg` daemon (research preview). `claude agents`/`attach` chỉ để tham khảo.
- **Thread con không nói chuyện trực tiếp với nhau hay với orchestrator**; báo cáo đi qua app (`[thread-report]`). Không dùng `SendMessage` làm kênh chính.
- **MCP server không giữ dữ liệu**, chuyển lời gọi qua Unix socket có token (mẫu từ deskbuddy). Không dùng URL scheme để lấy dữ liệu.
- **Không dùng `--bare`.** `--bare` bỏ qua OAuth/keychain và đòi `ANTHROPIC_API_KEY`/`apiKeyHelper`; công ty có cơ chế auth riêng, nên chạy chế độ thường để dùng đúng đăng nhập của CLI. Giới hạn những gì repo nạp vào bằng `--strict-mcp-config` và `--allowedTools`/`--disallowedTools`.
- **Mỗi thread `code` một git worktree + branch `claude-team/<slug>`.** Thread con được commit và push branch của nó (người dùng đồng ý 2026-12-07).
- **App được gọi mạng bình thường** (người dùng bỏ quy tắc cấm mạng 2026-12-07). Mọi lưu lượng AI vẫn đi qua `claude` CLI.
- **Phát cho team**: cần ký Developer ID + notarize (M5).
- **Proxy không giới hạn kết nối/quota theo người** (người dùng xác nhận 2026-12-07); vẫn giữ giới hạn thread song song để tiết kiệm.

## Prompt caching (2026-12-07, người dùng yêu cầu orchestrator và thread con dùng chung cache)

- Cache khớp theo tiền tố request, không theo session. Mọi phiên phải giống hệt nhau ở: binary `claude`, model, effort, danh sách tool (MCP tĩnh, cùng thứ tự; built-in giống nhau), `--append-system-prompt`, và luôn có `--exclude-dynamic-system-prompt-sections`.
- Vai trò và nội dung task đặt ở tin người dùng đầu tiên, không đặt vào system prompt.
- Không dùng `--disallowedTools` tên trần khác nhau giữa các phiên; giới hạn theo vai trò ở app (`not_allowed_for_role`) và bằng permission rule có phạm vi.
- `CLAUDE_CODE_PROMPT_CACHE_TTL=1h` cho mọi phiên (orchestrator và thread chờ review thường im quá 5 phút).
- Thread con mặc định cùng model với orchestrator của project.
- App đo và hiện tỉ lệ cache hit từ `usage` của event `result`. Spike test `cache` kiểm tra proxy có giữ `cache_control` / `anthropic-beta` không.

## Chọn model (2026-12-07, người dùng yêu cầu "làm giống buddy")

- Cho chọn model theo project (mặc định) và theo từng thread qua badge trên header, như deskbuddy. Orchestrator được chọn model cho thread con qua `spawn_thread(model:)`. Đổi model giữa chừng = restart với `--resume` và `--model` mới, chấp nhận mất cache lượt đó.

## Xem/sửa code (2026-12-07, người dùng đồng ý)

- Monaco Editor trong `WKWebView`, đóng gói trong app, có diff cạnh nhau và lưu xuống đĩa. Ngôn ngữ: sẵn của Monaco trước, LSP (`monaco-languageclient` + server local như `typescript-language-server`, `jdtls`) sau. Có nút Mở trong VS Code. Không dùng code-server.

## Bài học mang từ deskbuddy

- `ENABLE_TOOL_SEARCH=false` cho phiên có tool MCP của app, nếu không tool bị deferred và model trả lời từ trí nhớ. Đã kiểm lại 2026-12-07 trên Claude Code 2.1.337: không đặt thì `system/init.tools` không có `mcp__claudeteam__*`; đặt `false` thì có.
- Mỗi tin gửi phiên dài hạn có dòng `[now <giờ địa phương có offset> <thứ> <múi giờ>]`; UI bỏ dòng này khi hiển thị.
- Không bảo Claude tự sửa `settings.json` để cấp quyền (vòng lặp restart). Quyền đi qua `--permission-prompt-tool`. Bash chỉ khớp theo từ đầu, không tự khớp lệnh ghép (`;`, `&&`, `|`, `$(`).
- Chỉ gửi vào phiên khi idle; không gửi khi đang bận hoặc chờ quyền.
- Handoff khi xoá ngữ cảnh: xin tóm tắt, app tự ghi file, gửi `[handoff]…[/handoff]` vào phiên mới; UI hiện thành thẻ.
- Chat SwiftUI: không dùng `.textSelection` trong bong bóng (nhấp nháy, mất Markdown); dùng NSTextView chỉ đọc. Không có menu Edit thì ⌘C/V/A/X/Z phải đi qua responder chain.
- Ký app bằng chứng chỉ cố định để build lại không mất quyền macOS.
- `--resume` vào session-id không còn → process thoát sớm; bỏ id cũ và mở phiên mới.
- Log qua một hàm duy nhất, không ghi nội dung chat.

## Bài học mới

- (2026-12-07) Event `result` có thể `subtype: "success"` nhưng `is_error: true` (ví dụ lỗi đăng nhập). Phải xét cả hai.
- (2026-12-07, T03) Socket server/client dùng POSIX thuần, client đồng bộ (MCP là vòng đọc stdin tuần tự). Server nhận kết nối bằng `poll` 200 ms để `stop()` không cần đóng fd từ thread khác. Logic MCP nằm trong `ClaudeTeamCore/AppSocket/MCPServer.swift` (test được trong tiến trình), `claudeteam-mcp/main.swift` chỉ nối biến môi trường. Danh sách tool là tĩnh (`ClaudeTeamTools.all`), giống nhau cho mọi phiên để cache prefix; app kiểm quyền theo `thread_id` khi nhận lời gọi (`not_allowed_for_role`), method `tools.list` không còn dùng.
- (2026-12-07, T04) Thời gian trong SQLite lưu `REAL` (epoch giây). Xoá project cascade sang threads/thread_events/permissions (`PRAGMA foreign_keys=ON`). `TranscriptLoader.find` tìm theo glob sessionId, không suy ra thư mục từ cwd (cwd dài >200 ký tự bị cắt + hash); `encodeCwd` chỉ để tham khảo.
- (2026-12-07, spike trên máy công ty, claude 2.1.337, model mặc định claude-opus-4-8) Proxy giữ prompt cache, TTL 1 giờ có tác dụng. Hai phiên ở hai thư mục khác nhau dùng chung khoảng 27k token đầu (system prompt + tool); không có `--exclude-dynamic-system-prompt-sections` thì vẫn trúng khoảng 25.7k. Fork trúng gần hết ngữ cảnh. MCP qua Unix socket kết nối được, resume và chạy với env tối giản đều ổn.
- (2026-12-07, spike) Rule `allow` trong settings của người dùng được xét trước `--permission-prompt-tool`: lệnh đã được cho phép thì không bao giờ tới thẻ duyệt. Đây là hành vi mong muốn (tôn trọng settings của người dùng), nhưng test hoặc tính năng nào bắt buộc phải hỏi thì thêm rule `ask` qua `--settings` (thứ tự: deny, ask, allow).
- (2026-12-07, T05) Prompt của app (`Prompts.team`, `Prompts.orchestratorRole`) là hằng Swift trong `ClaudeTeamCore/App/Prompts.swift` thay vì `Resources/*.md`, để không phụ thuộc bundle resource khi đóng gói. Vai trò gửi ở tin đầu tiên, bọc `<claudeteam-role>…</claudeteam-role>`; UI và `ChatLog(history:)` bỏ khối này và dòng `[now …]` khi hiện.
- (2026-12-07, T05) `CLAUDETEAM_THREAD_ID` của orchestrator là `orch:<projectId>` (`ThreadIdentity`); thread con dùng id hàng `threads`. Quy tắc "Luôn cho phép" lưu bảng `permissions` dạng `Read` / `Bash(git)`, app giữ bản sao trong bộ nhớ (`RuleBook`) vì socket thread đọc.
- (2026-12-07, T05) Orchestrator không sửa file: `PermissionBroker` từ chối Edit/Write/MultiEdit/NotebookEdit theo vai trò. Giới hạn: nếu settings của người dùng đã `allow` các tool này thì claude không hỏi app (xem bài học spike); khi cần chặn chắc chắn thì thêm rule `deny`/`ask` qua `--settings`.
- (2026-12-07, T05) Chat hiện Markdown bằng `AttributedString` inline + tách khối ``` (không thêm thư viện MarkdownUI như deskbuddy, để package không có dependency ngoài). Ô nhập là NSTextView: Enter gửi, Shift/Option+Enter xuống dòng, không bắt Enter khi đang có marked text (bộ gõ tiếng Việt).
- (2026-12-07, T05) Model mặc định của project mới là `sonnet` (giống deskbuddy). Phiên mới dùng `--session-id <uuid>`; `session_id` chỉ lưu DB sau `result` đầu tiên. Resume báo không còn phiên → mở phiên mới một lần và gửi lại tin vừa rồi.
- (2026-12-07, T05) `AppRouter.dispatcher` giữ router mạnh: bản đầu dùng `[weak self]`, router bị giải phóng nên mọi lời gọi MCP trả `app_unavailable`.
- (2026-12-07, người dùng test M1) App hoàn toàn bằng tiếng Anh: UI, thông báo, lỗi, mô tả tool MCP, prompt. Docs và commit vẫn tiếng Việt.
- (2026-12-07, test M1) `SelectableText` co theo bề rộng chữ làm tin assistant đang stream bị kẹt ở cột hẹp (chữ vỡ từng từ). Tin assistant, code, thẻ dùng `fillWidth: true` (luôn lấy đủ bề rộng được đề xuất); chỉ bong bóng người dùng co theo chữ.
- (2026-12-07, test M1) Ô nhập NSTextView phải đặt frame/minSize/maxSize/containerSize theo `contentSize` của NSScrollView, nếu không chữ không xuống dòng; ô cao 1 dòng, tự giãn tới 8 dòng.
- (2026-12-07, test M1) Chạy file thực thi trần (không .app) làm macOS log liên tục `getApplicationProperty: called with invalid property`. `scripts/run.sh` gói thành `.build/ClaudeTeam.app` (Info.plist ở `scripts/`), `claudeteam-mcp` nằm cạnh trong `Contents/MacOS`.
- (2026-12-07, người dùng gửi ảnh mẫu) Bố cục theo giao diện project của Claude trên web: sidebar project bên trái, chat orchestrator ở giữa (model picker dưới ô nhập), cột phải dạng inspector với tab Threads / Context; thread con mở ngay trong cột phải thay vì split view riêng.
- (2026-12-07, test M1) Cài app như deskbuddy: `scripts/build-app.sh` build release, gói `.app` (icon từ `Resources/AppIcon.png` qua sips + iconutil, ký ad-hoc hoặc `SIGN_ID`), thay `~/Applications/ClaudeTeam.app` và mở lại. Cửa sổ tối thiểu 960×560, cột giữa tối thiểu 440, cột phải mặc định 340 để cửa sổ nhỏ vẫn cân đối.
- (2026-12-07) Không chờ CI macOS sau mỗi push nữa (quá chậm); người dùng build trên máy, báo lỗi thì đọc log CI.
- (2026-12-07, người dùng) Ô nhập "gửi ngay" như CLI: tin gửi lúc orchestrator đang chạy được ghi xuống stdin ngay (`SessionConfig.sendWhileBusy`, bật cho mọi phiên của app), claude tự chèn vào lượt đang chạy, không xếp hàng tới sau `result`.
- (2026-12-07, người dùng) Sidebar có mục Files (thu gọn được) là cây thư mục của project, đọc lười khi mở folder, bỏ `.git`, `.build`, `.claude-team`, `node_modules`…; bấm file thì mở tab mới ở cột phải (xem chỉ đọc, sửa bằng Monaco ở T15). Toolbar compact, không hiện tiêu đề cửa sổ (header project đã có tên).
- (2026-12-07, người dùng thấy orchestrator dùng subagent `Agent` để giả làm thread) Mọi phiên chạy với `--disallowedTools Agent,Task`; thread con chỉ tạo qua `spawn_thread`. Prompt orchestrator nói rõ điều này. `TranscriptLoader` bỏ các tin "user" nội bộ của Claude Code (`<task-notification`, `<system-reminder`, `<local-command`, `<bash-…`, "Caveat: …") để không hiện thành bong bóng người dùng.
- (2026-12-07, T06) `ThreadDirectory` (thread-safe) map id thread → project + mode cho socket thread (chính sách quyền: thread research chỉ đọc). Thread code: worktree `<repo>/.claude-team/worktrees/<slug>`, nhánh `claude-team/<slug>`, `.claude-team/` thêm vào `.git/info/exclude`. Tối đa 3 thread chạy cùng lúc, còn lại `queued`.
- (2026-12-07, T06) Báo cáo về orchestrator: hết mỗi lượt của thread con app gửi `[thread-report id=… title="…" status=…]` + nội dung ≤1500 ký tự; orchestrator đang bận thì giữ lại, gửi gộp sau `result`. Mở lại app: thread đang running/queued/needs_you chuyển `failed` ("Interrupted when the app quit…"), gửi tin là chạy tiếp bằng `--resume`.
- (2026-12-07, người dùng) Nền chat orchestrator và cột phải màu trắng (`textBackgroundColor`), chỉ sidebar giữ nền hệ thống. Header giữa và thanh tab cột phải cùng cao `Chrome.headerHeight` để đường kẻ thẳng hàng.
- (2026-12-07, người dùng) Việc giao cho thread không chỉ là code: đồng nghiệp không phải dev cũng dùng (tài liệu, dữ liệu, nghiên cứu). Mode của `spawn_thread` đổi tên thành `work` / `research` (`code` vẫn nhận như `work`, trong DB vẫn lưu `code`). Thư mục project không phải git: thread `work` làm thẳng trong thư mục project (không worktree), prompt dặn chỉ sửa file cần cho việc, ưu tiên tạo file mới, không xoá. Prompt orchestrator không mặc định người dùng là dev.
- (2026-12-07, test M2) Phiên orchestrator cũ được `--resume` vẫn mang vai trò cũ (vai trò chỉ gửi ở tin đầu), nên sau khi cập nhật app nó vẫn không gọi `spawn_thread`. Giờ mỗi lần mở process (kể cả resume) tin đầu tiên gửi lại khối `<claudeteam-role>`; prompt chung nói khối mới thay khối cũ. Tốn thêm một khối vai trò mỗi lần mở app.
- (2026-12-07, người dùng gửi ảnh mẫu) Cột phải luôn chiếm 50% bề rộng, cả khi xem danh sách thread lẫn khi mở thread; không kéo, không animation (người dùng thấy đổi bề rộng làm giao diện giật). Bỏ `.inspector` của SwiftUI, tự dựng `SplitDetail` (HStack + thanh kéo) vì `.inspector` không đổi bề rộng theo trạng thái được.
- (2026-12-07, người dùng) Mọi thứ session này viết cho session khác (tiêu đề/prompt `spawn_thread`, `message_thread`, báo cáo, tin cuối của thread) bằng tiếng Anh; trả lời người dùng vẫn theo ngôn ngữ người dùng viết.
- (2026-12-07, test M2) Orchestrator gọi thread bằng id (`dd466ba8`) khi nói với người dùng; prompt dặn luôn dùng tiêu đề thread, id chỉ dùng trong tool.
- (2026-12-07, lỗi sau test M2) Thread `work` có lượt đầu không gọi tool nào và tin < 600 ký tự (vd. "Được rồi, để tôi sáng tác ngay!") coi là lời hứa, không phải kết quả: app gửi một lần `ThreadManager.continueNudge` và không báo cáo lượt đó. Chỉ áp dụng lượt đầu, chỉ một lần mỗi thread, không áp dụng thread `research` (trả lời không cần tool là hợp lệ).
- (2026-12-07, lỗi sau test M2) Chữ orchestrator bị cắt ngang do `ChatLog.appendReport` gọi `finishTurn()` khi lượt đang chạy (tin đang stream bị chốt, phần sau sang bong bóng mới, có thể lặp chữ nếu event `assistant` tới sau thẻ). Thẻ báo cáo không chốt lượt nữa; tin người dùng gửi giữa lượt (`appendUser`) vẫn chốt như cũ.
- (2026-12-07, người dùng) Thẻ báo cáo của thread là bong bóng xám bên trái, co theo chữ (không full width), để khác bong bóng người dùng (bên phải, màu accent).
- (2026-12-07, T08) Thread đang `queued` lúc tắt app không khôi phục được: task chỉ giữ trong bộ nhớ vì không chép nội dung chat vào DB. Thread đó chuyển `failed` với ghi chú nhờ orchestrator tạo lại; chỉ thread đã có session mới Retry được. Retry gửi `ThreadManager.retryMessage` (resume session), quá giới hạn thread chạy cùng lúc thì vào `queued`.
- (2026-12-07, T08) Idle stop chỉ dừng process thread (`ChatSession.stop`), không đổi status; hẹn giờ huỷ khi có tin mới, không dừng khi thread đang `needs_you`. Orchestrator không bị idle stop.
- (2026-12-07, T09) Thông báo dùng `UNUserNotificationCenter`, chỉ bật khi chạy trong `.app` (có bundle id; file thực thi trần sẽ crash). "Open in Terminal" dùng `NSAppleScript` điều khiển Terminal (lần đầu macOS hỏi quyền Automation); nếu thread còn process trong app thì hỏi dừng trước để hai process không ghi cùng một session. Setting lưu `UserDefaults` (`claudeteam.*`), áp ngay cho project đang mở.
- (2026-12-07, T15) Monaco ghim 0.52.2 (bản cuối còn build AMD `min/vs` + `loader.js`, nạp được không cần bundler), tải từ npm registry bằng curl và kiểm sha512, không commit (13 MB); thiếu thì tab Code hiện hướng dẫn chạy `scripts/fetch_monaco.sh`. Trang HTML nằm trong Swift (`MonacoPage`), phục vụ qua `ctmonaco://app/`; cầu nối dùng `WKScriptMessageHandlerWithReply` (JS `await postMessage` nhận chuỗi JSON), logic ở Core (`CodeBridge`, `CodeWorkspace`) để test được. Theo dõi file đổi bằng hỏi hash mỗi 2 giây cho các tab đang mở thay vì FSEvents (đơn giản, đủ cho vài tab). Tab Code giữ sống khi chuyển tab khác để không mất chỗ đang sửa; đóng tab có thay đổi chưa lưu thì hỏi.
- (2026-12-07, T15) Diff của thread: base = `git merge-base HEAD <HEAD của folder project>` chạy trong worktree; folder project thì so với HEAD. Đường dẫn luôn tương đối với gốc panel, từ chối `..` và symlink trỏ ra ngoài.
- (2026-12-07, người dùng gửi ảnh: thanh tiêu đề lệch) Bỏ toolbar của cửa sổ (`.windowStyle(.hiddenTitleBar)`): header giữa và thanh tab cột phải bắt đầu từ mép trên cửa sổ, cao 40 (ngang hàng nút đỏ/vàng/xanh), sidebar nằm dưới các nút cửa sổ. Nút ẩn/hiện cột phải ở cuối header; sidebar ẩn bằng View › Toggle Sidebar (⌃⌘S), khi ẩn thì header có nút hiện lại và chừa chỗ cho nút cửa sổ. Thay quyết định "toolbar compact" trước đó.
- (2026-12-07, người dùng) File bấm từ cây Files mở trong tab Code (Monaco, có tô màu, sửa được) khi đã cài Monaco; chưa cài thì vẫn dùng trình xem chữ thường.
- (2026-12-07, người dùng gửi ảnh mẫu Claude web) Chỉ hai nút thu/mở cột: `sidebar.left` ở đầu header giữa (ẩn/hiện sidebar) và `sidebar.right` ở cuối thanh tab cột phải (ẩn cột phải; khi cột phải đang ẩn thì nút này nằm cuối header giữa). Nút phóng to nằm trên thanh tab cột phải, cạnh nút `sidebar.right`, phóng to cả cột phải (không chỉ thread); khi phóng to thì nút sidebar chuyển sang đầu thanh tab.
- (2026-12-07, người dùng thấy hai cây thư mục) Tab Code của project không hiện cây Files riêng (sidebar đã có), chỉ hiện mục Changes khi có thay đổi; không có thay đổi thì ẩn hẳn cột trái của tab. Tab Code của thread (worktree) vẫn có cây riêng vì sidebar chỉ hiện folder project.
- (2026-12-07, người dùng) ⌘W chỉ đóng tab: tab editor đang mở trong tab Code (hết tab thì đóng tab Code), hoặc tab file; không bao giờ đóng cửa sổ (bắt bằng `NSEvent` local monitor, chỉ ở cửa sổ chính). Cửa sổ chính là `Window` đơn (không `WindowGroup`, vì đóng rồi mở lại bằng Dock không hiện lại được); đóng cửa sổ bằng nút đỏ thì thoát app.
- (2026-12-07, người dùng) Changes của project nằm ở sidebar (mục "Changes (n)" trên Files, làm mới mỗi 3 giây, chỉ hiện khi có thay đổi); bấm một file thì mở diff trong tab Code. Tab Code của project không còn cột trái nào, editor chiếm hết chỗ.
- (2026-12-07, người dùng) Vì bỏ thanh tiêu đề, header giữa và thanh tab cột phải có nền `TitleBarArea` (NSView): kéo để di chuyển cửa sổ, bấm đúp để zoom/thu nhỏ lại như thanh tiêu đề (theo cài đặt "AppleActionOnDoubleClick" của macOS), không phải full screen.
- (2026-12-07, người dùng hỏi số "1" và màu xanh lạ trong diff) File mới (A, chưa track) mở như file thường, không mở diff (diff với file rỗng chỉ ra dòng "1" trống bị xoá và một khối xanh). Chỉ M/R (và D) mở diff. Màu diff dịu hơn kiểu GitHub qua theme `ct-light`/`ct-dark`; bỏ cột nút hoàn tác trong diff (`renderMarginRevertIcon`, `renderGutterMenu`).
- (2026-12-07, người dùng) Cây Files có menu chuột phải kiểu VS Code: New File…/New Folder… tạo bên trong folder được bấm, hoặc cạnh file được bấm (vùng trống: ở gốc); Rename…, Move to Trash (vào Thùng rác, khôi phục được, có hỏi trước), Reveal in Finder, Copy Path, Refresh. Logic ở Core `FileOps` (không ghi đè, tên một thành phần). File mới tạo xong mở luôn.
- (2026-12-07, test M3: báo cáo trùng "Đã báo cáo xong lên orchestrator.") Thread đã gọi `report` trong lượt thì hết lượt app không gửi tin cuối thành báo cáo thứ hai; `report` blocked/needs_decision giữ `needs_you`. Mô tả tool `report` nói rõ không dùng cho kết quả cuối (tin cuối tự gửi).
- (2026-12-07, T10) Nhiều project: `AppModel.runtimes[projectId]` giữ orchestrator + `ThreadManager` + memory + handoff; chuyển project chỉ đổi view, không dừng project kia (không tự dừng orchestrator khi không mở; cân nhắc sau nếu tốn tài nguyên). Quyền, tool thread và memory tìm runtime theo `ThreadDirectory.projectId(of:)`.
- (2026-12-07, T10) Hướng dẫn project và danh sách note nằm trong khối vai trò (tin đầu mỗi lần mở process), không nối vào `--append-system-prompt`, để system prompt vẫn giống hệt mọi phiên (cache). Sửa instructions có hiệu lực từ lần mở process/handoff sau.
- (2026-12-07, T10) Handoff kiểm khi người dùng gửi tin (không chạy giữa lượt): input của lượt cuối > ngưỡng, hoặc tin cuối ở ngày khác (theo múi giờ máy). Tin của người dùng hiện ngay, giữ lại tới khi phiên mới nhận `[handoff]`; tóm tắt lỗi thì gửi tin vào phiên cũ. Mới mở app thì chưa có usage nên chỉ xét ngày.
- (2026-12-07, T11) Setting theo project (giới hạn thread, hỏi trước khi sửa file) lưu `UserDefaults` `claudeteam.project.<id>.*` thay vì thêm cột DB (không cần migration). Gỡ project chỉ xoá hàng DB (cascade threads), không đụng folder, worktree, nhánh, note trong `~/.claudeteam/projects/<id>/`.
