# Phát hành ClaudeTeam cho team

Lệnh riêng `scripts/release.sh` (không đụng `build-app.sh`, vốn chỉ để build và cài trên máy mình).
Kết quả: `dist/ClaudeTeam-<version>.dmg`, đã ký Developer ID, notarize và staple, mở được trên máy khác không bị Gatekeeper chặn.

## Chuẩn bị một lần

1. **Chứng chỉ "Developer ID Application"** trong Keychain:
   Xcode → Settings → Accounts → chọn Apple ID → Manage Certificates… → `+` → *Developer ID Application*.
   (Hoặc tạo trên developer.apple.com → Certificates, tải về và mở file `.cer`.) Kiểm tra:
   ```bash
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```
2. **App-specific password** cho notarize: appleid.apple.com → Sign-In and Security → App-Specific Passwords.
3. **Lưu thông tin notarize vào Keychain** (Team ID xem ở developer.apple.com → Membership):
   Máy của CoT đã có sẵn profile `notarytool-cotlet` (tạo khi làm deskbuddy), script dùng tên này mặc định.
   Máy khác thì tạo mới rồi chạy với `NOTARY_PROFILE=<tên>`:
   ```bash
   xcrun notarytool store-credentials claudeteam-notary \
     --apple-id <email> --team-id <TEAMID> --password <app-specific-password>
   ```
   Không có bí mật nào nằm trong repo: script chỉ dùng tên profile.

## Mỗi lần phát hành

1. Tăng `version` trong `Sources/ClaudeTeamCore/Version.swift` (ví dụ `0.2.0`), commit.
2. Chạy:
   ```bash
   scripts/release.sh
   ```
   Script: tải Monaco nếu thiếu → `swift build -c release --arch arm64 --arch x86_64` (universal) → dựng `.app`
   (Info.plist có version, build number = số commit, git SHA) → ký từng binary với hardened runtime
   (entitlement duy nhất: Apple Events để mở Terminal) → DMG có lối tắt Applications → ký DMG →
   `notarytool submit --wait` (thường 1–10 phút) → `stapler staple`.
3. Gửi file DMG cho đồng nghiệp kèm [INSTALL.md](INSTALL.md), hoặc đưa lên GitHub Releases.

Biến tuỳ chọn:

| Biến | Mặc định | Ý nghĩa |
|---|---|---|
| `SIGN_ID` | chứng chỉ Developer ID đầu tiên | `"Developer ID Application: Tên (TEAMID)"` |
| `NOTARY_PROFILE` | `notarytool-cotlet` | profile đã lưu bằng `store-credentials` |
| `ARCHS` | `arm64 x86_64` | `arm64` để build nhanh hơn nếu cả team dùng Apple Silicon |
| `VERSION` | theo `Version.swift` | ghi đè số phiên bản |
| `SKIP_NOTARIZE=1` | | chỉ ký + DMG để thử (máy khác sẽ bị chặn) |

Notarize bị từ chối thì script in log của Apple (thường do binary nào đó chưa ký hoặc thiếu `--timestamp`).

## GitHub Actions (tuỳ chọn)

`.github/workflows/release.yml` chạy `release.sh` khi push tag `v*` (ví dụ `git tag v0.2.0 && git push origin v0.2.0`)
và đính DMG vào GitHub Release. Cần các secret của repo (Settings → Secrets and variables → Actions):

| Secret | Nội dung |
|---|---|
| `DEVELOPER_ID_P12` | chứng chỉ + private key xuất từ Keychain thành `.p12`, mã hoá base64 (`base64 -i cert.p12 \| pbcopy`) |
| `DEVELOPER_ID_P12_PASSWORD` | mật khẩu đặt khi xuất `.p12` |
| `NOTARY_APPLE_ID` | email Apple ID |
| `NOTARY_TEAM_ID` | Team ID |
| `NOTARY_PASSWORD` | app-specific password |

Không đặt secret thì workflow dừng ngay ở bước kiểm tra, không ảnh hưởng CI thường.
