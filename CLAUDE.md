# ClaudeTeam

App macOS (SwiftUI) tái tạo trải nghiệm "project" của Claude Code cloud cho Claude Code chạy local qua proxy công ty: mỗi project một orchestrator, orchestrator tạo thread con (mỗi thread là một process `claude` trong git worktree riêng), thread con tự báo về.

## Đọc trước khi sửa

- `docs/PLAN.md`: kiến trúc, tool MCP, luồng chính, các mốc M0–M5.
- `docs/DECISIONS.md`: quyết định và bài học. **Muốn làm khác thì hỏi người dùng trước.** Khi có quyết định mới hoặc bài học mới, cập nhật file này.
- `docs/TASKS.md`: danh sách task, model đề xuất, phụ thuộc.
- `spike/`: bản thử bằng Python của giao thức app ↔ MCP ↔ `claude`. Bản Swift phải giữ đúng giao thức này.

## Quy tắc

- Giao tiếp với Claude Code chỉ qua `claude` CLI (`-p --input-format stream-json --output-format stream-json --verbose`). Không đọc/ghi file nội bộ của Claude Code ngoài transcript JSONL (chỉ đọc).
- MCP server `claudeteam-mcp` không giữ dữ liệu, chỉ chuyển lời gọi sang app qua Unix socket `~/.claudeteam/run/app.sock` (thư mục 0700, socket 0600, token).
- Không dùng `bypassPermissions`. Quyền đi qua `--permission-prompt-tool` → thẻ duyệt trong UI. Tin từ thread con không bao giờ được coi là người dùng đồng ý.
- Một SQLite duy nhất `~/.claudeteam/app.db`, migration theo version. Không chép nội dung chat vào DB; đọc từ transcript.
- Repo `iamcot/deskbuddy` chỉ để tham khảo, không sửa.
- Không có máy Mac trong môi trường cloud. Đã bỏ CI test (`ci.yml`, người dùng quyết định 2026-12-17 vì hay fail mà không cần thiết): push xong là báo, người dùng tự build trên máy và báo lỗi build nếu có. Chỉ còn `release.yml` cho phát hành.
- Push thẳng lên `main` (người dùng đã đồng ý). Commit nhỏ, message tiếng Việt, mô tả việc đã làm.
- Làm từng mốc (M1, M2…), xong mốc thì dừng cho người dùng test trên máy thật.
- Mọi chữ hiển thị trong app (UI, thông báo, lỗi) và prompt gửi cho claude bằng **tiếng Anh** (người dùng quyết định 2026-12-07), dùng từ đơn giản dễ hiểu. Nội dung AI tạo cho người dùng đọc theo ngôn ngữ người dùng (2026-12-16). Tài liệu và commit message vẫn tiếng Việt.
- Repo **public**: không đưa thông tin công ty vào code, test, tài liệu, commit message (địa chỉ nội bộ, tên hệ thống, mã ticket, tên team). Giá trị riêng nhập ở Settings, ví dụ thì dùng `example.com` và `ABC-1`. Xem mục cuối `docs/DECISIONS.md`.
