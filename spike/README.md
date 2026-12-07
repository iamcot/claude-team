# M0 spike

Kiểm chứng `claude` CLI trên máy công ty (qua proxy) trước khi viết app. Chỉ cần Python 3 có sẵn trên macOS, không cài thêm gì.

```bash
git clone https://github.com/iamcot/claude-team && cd claude-team
python3 spike/spike.py --repo ~/đường/dẫn/tới/một-repo-thật-của-công-ty
```

Mất khoảng 2–5 phút và tốn vài lượt chat ngắn. Xong sẽ có `spike-report-<giờ>.md` và `.json` ở thư mục hiện tại. Báo cáo không chứa code hay nội dung chat của bạn, chỉ ok/lỗi, thời gian, chi phí. Gửi file `.md` (hoặc `.json`) lại để mình chốt M1.

| Test | Kiểm tra gì |
| --- | --- |
| `version` | Phiên bản `claude` |
| `multiturn` | Một process `claude -p` stream-json giữ sống, 3 lượt, nhớ được lượt trước |
| `parallel` | 3 process chạy song song qua proxy, mỗi process 3 lượt; số lần retry |
| `mcp_permission` | MCP server (`claudeteam_mcp.py`) chuyển lời gọi tool qua Unix socket có token tới "app"; `--permission-prompt-tool` hỏi quyền Bash qua socket; `ENABLE_TOOL_SEARCH=false` |
| `cache` | Cache có được dùng lại: lượt 2 cùng phiên, phiên khác ở thư mục khác (như thread con trong worktree) với cùng cấu hình, có và không có `--exclude-dynamic-system-prompt-sections`, và fork phiên. Ghi `cache_read`, `cache_write`, TTL 1h có được proxy giữ không |
| `resume` | Kill process giữa chừng, `--resume <session_id>` vẫn nhớ; transcript nằm trong `~/.claude/projects` |
| `clean_env` | Chạy với env tối thiểu như app mở từ Finder (không có biến của `.zshrc`). Lỗi ở đây nghĩa là phải chuyển biến proxy vào khối `env` của `~/.claude/settings.json` |
| `worktree` | `git worktree add` trên repo thật (`--repo`), ghi nhận hook, submodule, LFS; tự dọn sau khi xong |

Tuỳ chọn: `--only multiturn,resume`, `--parallel 5`, `--claude /đường/dẫn/claude`, `--out ~/Desktop`.

Test của chính spike (dùng `tests/fake_claude.py`, không gọi mạng):

```bash
python3 -m unittest discover -s spike/tests
```
