# ClaudeTeam

<img src="Resources/AppIcon.png" width="128" alt="ClaudeTeam">

App macOS điều phối nhiều phiên Claude Code local, giống "project" của Claude Code trên cloud: một thread orchestrator cho mỗi project, tự tạo thread con cho từng việc, thread con xong thì tự báo về, mở thread con bên cạnh để bàn thêm hoặc đánh dấu xong.

Trạng thái: **M2 xong, đã chạy được trên máy thật** (tiến độ chi tiết và lỗi còn mở: `docs/TASKS.md` mục Tiến độ): orchestrator tạo thread con thật (mỗi thread một `claude` trong git worktree), thread báo về, mở và chỉ đạo thread ở cột phải.

## Test M2

1. `scripts/build-app.sh`, mở một project là git repo.
2. Nhờ orchestrator hai việc độc lập (ví dụ "thêm README cho thư mục X" và "tìm hiểu cách module Y hoạt động"). Nó phải gọi `spawn_thread`, không dùng subagent.
3. Tab Threads hiện hai thread đang chạy; bấm vào để xem chat, gõ "Steer this thread…" để chỉ đạo.
4. Xong lượt, thẻ "Report from thread …" hiện trong chat orchestrator, bấm "Open thread" để mở. Thread code có nhánh `claude-team/<slug>` trong `.claude-team/worktrees/`.
5. Bấm ✓ để Mark done, Reopen để mở lại.

## Test M1

1. `git pull`, rồi `scripts/build-app.sh`: build bản release, cài vào `~/Applications/ClaudeTeam.app` (thay bản cũ, tự thoát bản đang chạy) và mở. Mở lại sau này bằng Spotlight. `scripts/run.sh` là bản debug, log in ra terminal.
2. Chọn folder một repo. Gõ một câu hỏi về repo (Enter gửi, Shift+Enter xuống dòng); câu trả lời hiện dần, tool call hiện gọn phía trên.
3. Nhờ chạy một lệnh Bash chưa được cho phép trong settings (ví dụ `npm --version` hoặc `ls -la /tmp`): thẻ vàng hiện với Allow / Always allow / Deny. Thử cả ba; "Always allow" thì lần sau lệnh cùng từ đầu không hỏi nữa.
4. Nhờ sửa một file: orchestrator bị app từ chối (việc sửa để cho thread con ở M2).
5. Bấm badge model ở góc trên phải, đổi Sonnet ↔ Opus, gửi tiếp: lịch sử còn nguyên, thanh dưới hiện model mới.
6. Bấm Stop (⌘.) khi đang trả lời.
7. Thoát app (⌘Q), mở lại: lịch sử hiện lại, hỏi "tôi vừa hỏi gì?" để xem phiên được tiếp tục.
8. Gửi ảnh chụp màn hình hoặc mô tả chỗ nào lỗi, chậm, khó dùng.

- Kế hoạch: [`docs/PLAN.md`](docs/PLAN.md)
- Cài cho đồng nghiệp: [`docs/INSTALL.md`](docs/INSTALL.md) · Phát hành (ký, notarize, DMG): [`docs/RELEASE.md`](docs/RELEASE.md), lệnh `scripts/release.sh`
- Quyết định và bài học: [`docs/DECISIONS.md`](docs/DECISIONS.md)
- Danh sách task: [`docs/TASKS.md`](docs/TASKS.md)

Yêu cầu: macOS 14+, Claude Code CLI đã đăng nhập và chạy được qua proxy công ty.

## Build

```
swift build        # build tất cả target
swift test         # chạy test ClaudeTeamCore
scripts/run.sh       # bản debug, mở .app tạm trong .build, log in ra terminal
scripts/build-app.sh # bản release có icon, cài vào ~/Applications và mở
```

Cloud không có Swift nên CI (`.github/workflows/ci.yml`, `macos-15`) là nơi build/test chính. Spike Python: `python3 -m unittest discover -s spike/tests`.
