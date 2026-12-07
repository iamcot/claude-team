#!/bin/bash
# Build và chạy ClaudeTeam để thử. Đóng gói thành .app tối giản để có icon Dock.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
BIN=.build/debug/ClaudeTeam
APP=.build/ClaudeTeam.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClaudeTeam"
[ -f .build/debug/claudeteam-mcp ] && cp .build/debug/claudeteam-mcp "$APP/Contents/MacOS/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>ClaudeTeam</string>
<key>CFBundleDisplayName</key><string>ClaudeTeam</string>
<key>CFBundleIdentifier</key><string>com.iamcot.claudeteam</string>
<key>CFBundleExecutable</key><string>ClaudeTeam</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
# Chạy trực tiếp binary trong bundle để thấy log ở terminal.
exec "$APP/Contents/MacOS/ClaudeTeam"
