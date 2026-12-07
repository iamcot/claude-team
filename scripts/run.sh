#!/bin/bash
# Build ClaudeTeam, wrap it in a .app bundle (avoids the getApplicationProperty log spam of a bare executable) and run it.
# Logs stay in this terminal. Pass --release for an optimized build.
set -euo pipefail
cd "$(dirname "$0")/.."
config=debug
[[ "${1:-}" == "--release" ]] && config=release
swift build -c "$config"
bin=".build/$config"
app=".build/ClaudeTeam.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/ClaudeTeam" "$bin/claudeteam-mcp" "$app/Contents/MacOS/"
cp scripts/Info.plist "$app/Contents/Info.plist"
exec "$app/Contents/MacOS/ClaudeTeam"
