#!/bin/bash
# Build ClaudeTeam, wrap it in a .app bundle (avoids the getApplicationProperty log spam of a bare executable) and run it.
# Logs stay in this terminal. Pass --release for an optimized build.
set -euo pipefail
cd "$(dirname "$0")/.."
config=debug
[[ "${1:-}" == "--release" ]] && config=release
scripts/fetch_monaco.sh || echo "▸ Could not download Monaco: the code editor will be unavailable"
swift build -c "$config"
bin=".build/$config"
app=".build/ClaudeTeam.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/ClaudeTeam" "$bin/claudeteam-mcp" "$app/Contents/MacOS/"
cp scripts/Info.plist "$app/Contents/Info.plist"
if [ -f Resources/Monaco/vs/loader.js ]; then mkdir -p "$app/Contents/Resources" && cp -R Resources/Monaco "$app/Contents/Resources/Monaco"; fi
# Mở qua LaunchServices (như từ Finder), log vẫn in ra terminal này; Ctrl+C không tắt app, dùng ⌘Q.
tty=$(tty 2>/dev/null || echo /dev/null)
exec open -W -n "$app" --stdout "$tty" --stderr "$tty"
