#!/bin/bash
# Bản phát hành cho team: build Release (universal arm64 + x86_64), dựng ClaudeTeam.app, ký Developer ID
# (hardened runtime), đóng DMG, notarize, staple. Không cài, không mở app (việc đó là của build-app.sh).
#
# Chuẩn bị một lần trên máy (xem docs/RELEASE.md):
#   1. Cài chứng chỉ "Developer ID Application" vào Keychain (Xcode → Settings → Accounts → Manage Certificates).
#   2. Lưu thông tin notarize vào Keychain:
#        xcrun notarytool store-credentials claudeteam-notary --apple-id <email> --team-id <TEAMID> --password <app-specific-password>
#
# Chạy:
#   scripts/release.sh                       # tự tìm chứng chỉ Developer ID, profile notarize "claudeteam-notary"
#   SIGN_ID="Developer ID Application: Tên (TEAMID)" NOTARY_PROFILE=claudeteam-notary scripts/release.sh
#   SKIP_NOTARIZE=1 scripts/release.sh       # chỉ ký + DMG (thử nhanh, máy khác sẽ bị Gatekeeper chặn)
#   ARCHS="arm64" scripts/release.sh         # chỉ Apple Silicon
#   VERSION=0.2.0 scripts/release.sh         # ghi đè số phiên bản (mặc định: ClaudeTeamCore.version)
# Kết quả: dist/ClaudeTeam-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
NAME=ClaudeTeam
NOTARY_PROFILE=${NOTARY_PROFILE:-claudeteam-notary}
ARCHS=${ARCHS:-"arm64 x86_64"}
VERSION=${VERSION:-$(sed -n 's/.*version = "\(.*\)".*/\1/p' Sources/ClaudeTeamCore/Version.swift)}
BUILD_NUMBER=${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}
GIT_SHA=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
DIST="$ROOT/dist"
WORK="$ROOT/.build/release-app"
APP="$WORK/$NAME.app"
DMG="$DIST/$NAME-$VERSION.dmg"

step() { echo "▸ $*"; }
fail() { echo "✗ $*" >&2; exit 1; }

# --- Chứng chỉ ---------------------------------------------------------------------------------------------
if [ -z "${SIGN_ID:-}" ]; then
  SIGN_ID=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
  [ -n "$SIGN_ID" ] || fail "No \"Developer ID Application\" certificate in the keychain. Install it (see docs/RELEASE.md) or set SIGN_ID."
fi
step "Signing identity: $SIGN_ID"
if [ "${SKIP_NOTARIZE:-0}" != "1" ]; then
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
    || fail "Notary profile \"$NOTARY_PROFILE\" not found or invalid. Run: xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <email> --team-id <TEAMID> --password <app-specific-password>"
fi

# --- Build -------------------------------------------------------------------------------------------------
scripts/fetch_monaco.sh || fail "Could not download Monaco (the release must include the code editor)."
ARCH_FLAGS=()
for a in $ARCHS; do ARCH_FLAGS+=(--arch "$a"); done
step "Building release ($ARCHS)…"
swift build -c release "${ARCH_FLAGS[@]}"
BIN_DIR=$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)

# --- Bundle ------------------------------------------------------------------------------------------------
step "Assembling $NAME.app $VERSION ($BUILD_NUMBER, $GIT_SHA)…"
rm -rf "$WORK"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$DIST"
cp "$BIN_DIR/$NAME" "$BIN_DIR/claudeteam-mcp" "$APP/Contents/MacOS/"
cp "$ROOT/scripts/Info.plist" "$APP/Contents/Info.plist"
cp -R "$ROOT/Resources/Monaco" "$APP/Contents/Resources/Monaco"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :ClaudeTeamGitSHA string $GIT_SHA" "$PLIST"
if [ -f "$ROOT/Resources/AppIcon.png" ]; then
  ICONSET=$(mktemp -d)/AppIcon.iconset
  mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$ROOT/Resources/AppIcon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$ROOT/Resources/AppIcon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi
xattr -cr "$APP"

# --- Ký (trong ra ngoài, không dùng --deep) ----------------------------------------------------------------
step "Signing…"
SIGN=(codesign --force --timestamp --options runtime --sign "$SIGN_ID")
"${SIGN[@]}" "$APP/Contents/MacOS/claudeteam-mcp"
"${SIGN[@]}" --entitlements "$ROOT/scripts/ClaudeTeam.entitlements" "$APP"
codesign --verify --strict --verbose=2 "$APP"

# --- DMG ---------------------------------------------------------------------------------------------------
step "Creating $(basename "$DMG")…"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "$NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"

# --- Notarize + staple -------------------------------------------------------------------------------------
if [ "${SKIP_NOTARIZE:-0}" = "1" ]; then
  step "Skipped notarization (SKIP_NOTARIZE=1): other Macs will block this DMG."
else
  step "Notarizing (usually 1–10 minutes)…"
  OUT=$(xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1) || true
  echo "$OUT"
  if ! echo "$OUT" | grep -q "status: Accepted"; then
    ID=$(echo "$OUT" | sed -n 's/^ *id: \(.*\)$/\1/p' | head -1)
    [ -n "$ID" ] && xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" || true
    fail "Notarization was not accepted (log above)."
  fi
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -vv "$DMG" || true
fi

SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
step "Done: $DMG"
echo "  sha256 $SHA"
