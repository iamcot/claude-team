#!/bin/bash
# Build và chạy ClaudeTeam để thử.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
exec .build/debug/ClaudeTeam
