# ClaudeTeam

<img src="Resources/AppIcon-1024.png" width="128" alt="ClaudeTeam">

App macOS điều phối nhiều phiên Claude Code local, giống "project" của Claude Code trên cloud: một thread orchestrator cho mỗi project, tự tạo thread con cho từng việc, thread con xong thì tự báo về, mở thread con bên cạnh để bàn thêm hoặc đánh dấu xong.

Trạng thái: **M1 đang dựng** (khung package + CI xong). Spike M0 vẫn ở `spike/`. Hãy chạy spike trên máy công ty: xem [`spike/README.md`](spike/README.md).

- Kế hoạch: [`docs/PLAN.md`](docs/PLAN.md)
- Quyết định và bài học: [`docs/DECISIONS.md`](docs/DECISIONS.md)
- Danh sách task: [`docs/TASKS.md`](docs/TASKS.md)

Yêu cầu: macOS 14+, Claude Code CLI đã đăng nhập và chạy được qua proxy công ty.

## Build

```
swift build        # build tất cả target
swift test         # chạy test ClaudeTeamCore
scripts/run.sh     # build, đóng gói .app tối giản (có icon) và chạy
```

Cloud không có Swift nên CI (`.github/workflows/ci.yml`, `macos-15`) là nơi build/test chính. Spike Python: `python3 -m unittest discover -s spike/tests`.
