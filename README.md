# ClaudeTeam

<img src="Resources/AppIcon-1024.png" width="128" alt="ClaudeTeam">

App macOS điều phối nhiều phiên Claude Code local, giống "project" của Claude Code trên cloud: một thread orchestrator cho mỗi project, tự tạo thread con cho từng việc, thread con xong thì tự báo về, mở thread con bên cạnh để bàn thêm hoặc đánh dấu xong.

Trạng thái: **M1 xong, chờ test trên máy thật**: một project, chat với orchestrator, thẻ duyệt quyền, đổi model. Thread con có ở M2.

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
