# Cài ClaudeTeam

ClaudeTeam là app macOS chạy Claude Code (`claude`) trên máy bạn theo kiểu "project": một orchestrator cho mỗi
project, giao việc cho các thread con, mỗi thread làm trong git worktree riêng.

## Yêu cầu

- macOS 14 (Sonoma) trở lên, Apple Silicon hoặc Intel.
- **Claude Code** đã cài và đăng nhập: chạy `claude` một lần trong Terminal (https://code.claude.com).
- **git** (Command Line Tools: `xcode-select --install`).
- Project nên là một git repository nằm ở thư mục local (không để trong iCloud Drive, Dropbox, OneDrive).

## Cài

1. Mở `ClaudeTeam-<version>.dmg`, kéo **ClaudeTeam** vào **Applications**.
2. Mở ClaudeTeam từ Applications (hoặc Spotlight).
3. **Open Project Folder…** (⌘O), chọn thư mục repository, rồi chat với orchestrator.

Cập nhật: tải DMG mới, kéo đè lên bản cũ. Dữ liệu của app nằm ở `~/.claudeteam/` và được giữ nguyên.

## Proxy công ty

ClaudeTeam gọi `claude` của bạn, nên dùng đúng cấu hình của Claude Code. Đặt proxy trong
`~/.claude/settings.json` (app mở từ Finder không thấy biến môi trường của shell):

```json
{
  "env": {
    "HTTPS_PROXY": "http://proxy.company.com:8080",
    "NO_PROXY": "localhost,127.0.0.1"
  }
}
```

Dùng gateway riêng thì thêm `"ANTHROPIC_BASE_URL": "https://…"` (và khoá nếu gateway yêu cầu) theo hướng dẫn nội bộ.
Kiểm tra bằng `claude -p "hi"` trong Terminal trước.

## Jira và wiki công ty (tuỳ chọn)

App không kèm sẵn địa chỉ nội bộ nào. Hỏi team để lấy, rồi nhập một lần:

- **Settings → Jira**: địa chỉ Jira MCP server, bấm Save, rồi đăng nhập ở tab Jira.
- **Settings → Wiki**: tên server wiki trong Claude Code (và địa chỉ, nếu Claude Code chưa có server đó), bấm Save.
- **Settings → General → Incident labels**: bộ nhãn của team, nếu có.

## Kiểm tra khi có lỗi

**Settings (⌘,) → Diagnostics → Check System**: kiểm tra `claude`, đăng nhập + proxy (một lượt ngắn), git,
helper `claudeteam-mcp`, socket, database, quyền thư mục, project trong thư mục đồng bộ. Mỗi mục lỗi có cách sửa.

Cần gửi cho người hỗ trợ: **Create Diagnostic Bundle…** tạo file zip trên Desktop (kết quả kiểm tra, log của app,
setting đã che mật khẩu/token; không có nội dung chat).

## Lỗi thường gặp

| Hiện tượng | Cách xử lý |
|---|---|
| "claude not found" | Cài Claude Code, hoặc Settings → General → Choose… trỏ tới file `claude` (thường `~/.local/bin/claude`). |
| Gửi tin mà không có trả lời, hoặc lỗi 401/403 | Chạy `claude` trong Terminal để đăng nhập lại; kiểm tra proxy ở trên. |
| Treo lâu rồi báo lỗi mạng | Proxy/VPN chưa bật, hoặc `HTTPS_PROXY` sai. |
| "Open in Terminal" không làm gì | System Settings → Privacy & Security → Automation → bật Terminal cho ClaudeTeam. |
| Thread `work` báo lỗi worktree | Thư mục project phải là git repo có ít nhất một commit. |
| Commit & Push báo lỗi push | Repo cần remote `origin` và đăng nhập git không hỏi mật khẩu (SSH key hoặc credential helper, ví dụ `gh auth setup-git`). |
| macOS báo không mở được vì "unidentified developer" | Bản build chưa notarize: chuột phải app → Open, hoặc xin bản DMG chính thức. |
