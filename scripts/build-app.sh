#!/bin/bash
# Build ClaudeTeam (release), đóng gói .app kèm icon, cài vào ~/Applications (thay bản cũ) và mở lại.
#   NO_LAUNCH=1 scripts/build-app.sh   # chỉ cài, không mở
#   SIGN_ID="Developer ID Application: …" scripts/build-app.sh   # ký bằng Developer ID (mặc định ký ad-hoc)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
NAME=ClaudeTeam
BUNDLE_ID=dev.claudeteam.ClaudeTeam

scripts/fetch_monaco.sh || echo "▸ Could not download Monaco: the code editor will be unavailable (run scripts/fetch_monaco.sh later)"

echo "▸ Building release…"
swift build -c release
BIN_DIR=$(swift build -c release --show-bin-path)

APP="$ROOT/.build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$NAME" "$BIN_DIR/claudeteam-mcp" "$APP/Contents/MacOS/"
cp "$ROOT/scripts/Info.plist" "$APP/Contents/Info.plist"
[ -f "$ROOT/Resources/Monaco/vs/loader.js" ] && cp -R "$ROOT/Resources/Monaco" "$APP/Contents/Resources/Monaco"
GIT_SHA=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)
/usr/libexec/PlistBuddy -c "Add :ClaudeTeamGitSHA string $GIT_SHA" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true

# Icon: Resources/AppIcon.png (1024px) → AppIcon.icns bằng sips + iconutil.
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

codesign --force --deep --sign "${SIGN_ID:--}" "$APP" >/dev/null 2>&1 \
  && echo "▸ Signed (${SIGN_ID:-ad-hoc})" || echo "▸ codesign failed, continuing unsigned"

DEST_DIR="$HOME/Applications"
DEST="$DEST_DIR/$NAME.app"
mkdir -p "$DEST_DIR"
if pgrep -x "$NAME" >/dev/null 2>&1; then
  echo "▸ Quitting the running ${NAME}…"
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" 2>/dev/null || pkill -x "$NAME" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x "$NAME" >/dev/null 2>&1 || break; sleep 0.5; done
  pkill -x "$NAME" 2>/dev/null || true
fi
rm -rf "$DEST"
cp -R "$APP" "$DEST"
# Làm mới icon trong Finder/Dock.
touch "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
echo "▸ Installed: $DEST ($GIT_SHA)"

if [ "${NO_LAUNCH:-0}" != "1" ]; then
  open "$DEST"
  echo "▸ Opened. Logs: log stream --predicate 'process == \"$NAME\"' --level info"
fi
