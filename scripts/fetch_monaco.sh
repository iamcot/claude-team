#!/bin/bash
# Tải Monaco Editor (bản AMD min, phiên bản ghim) vào Resources/Monaco/vs. Chạy một lần; build-app.sh và run.sh
# tự gọi nếu chưa có. Dùng curl (theo https_proxy nếu có), kiểm sha512 của npm registry.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=0.52.2
DEST=Resources/Monaco
# marked (Markdown preview in the code panel), pinned, served from vs/ext/.
MARKED_VERSION=18.4.1
MARKED_INTEGRITY="sha512-t0LCLuEv9HH38OZDnLhwUQZ/bwCeg0tK8eY3ssZHKEtiYW0nS5CKWqwETSt/pP6OC46Zwa26S1m5bwbjKTJgPA=="
fetch_marked() {
  local out="${DEST}/vs/ext/marked.umd.js"
  [ -f "$out" ] && [ "$(cat "${DEST}/vs/ext/MARKED_VERSION" 2>/dev/null)" = "${MARKED_VERSION}" ] && return 0
  local t; t=$(mktemp -d)
  echo "▸ Downloading marked ${MARKED_VERSION}…"
  curl -fsSL "https://registry.npmjs.org/marked/-/marked-${MARKED_VERSION}.tgz" -o "$t/marked.tgz"
  local got="sha512-$(openssl dgst -sha512 -binary "$t/marked.tgz" | openssl base64 -A)"
  if [ "$got" != "$MARKED_INTEGRITY" ]; then echo "✗ marked checksum mismatch ($got)" >&2; rm -rf "$t"; return 1; fi
  tar -xzf "$t/marked.tgz" -C "$t" package/lib/marked.umd.js
  mkdir -p "${DEST}/vs/ext"
  mv "$t/package/lib/marked.umd.js" "$out"
  echo "${MARKED_VERSION}" > "${DEST}/vs/ext/MARKED_VERSION"
  rm -rf "$t"
}

# mermaid (```mermaid diagrams in the Markdown preview), pinned, loaded by the page only when needed.
MERMAID_VERSION=12.4.1
MERMAID_INTEGRITY="sha512-8uCLCSeow+N6CrNzAB54lbNFipC1DOPXZeOTeSlfvJaNUohg0A9eebmJNxs4Ik/OyEDqmF2thvyCzkwkmNnTtg=="
fetch_mermaid() {
  local out="${DEST}/vs/ext/mermaid.min.js"
  [ -f "$out" ] && [ "$(cat "${DEST}/vs/ext/MERMAID_VERSION" 2>/dev/null)" = "${MERMAID_VERSION}" ] && return 0
  local t; t=$(mktemp -d)
  echo "▸ Downloading mermaid ${MERMAID_VERSION}…"
  curl -fsSL "https://registry.npmjs.org/mermaid/-/mermaid-${MERMAID_VERSION}.tgz" -o "$t/mermaid.tgz"
  local got="sha512-$(openssl dgst -sha512 -binary "$t/mermaid.tgz" | openssl base64 -A)"
  if [ "$got" != "$MERMAID_INTEGRITY" ]; then echo "✗ mermaid checksum mismatch ($got)" >&2; rm -rf "$t"; return 1; fi
  tar -xzf "$t/mermaid.tgz" -C "$t" package/dist/mermaid.min.js
  mkdir -p "${DEST}/vs/ext"
  mv "$t/package/dist/mermaid.min.js" "$out"
  echo "${MERMAID_VERSION}" > "${DEST}/vs/ext/MERMAID_VERSION"
  rm -rf "$t"
}

if [ -f "${DEST}/vs/loader.js" ] && [ "$(cat "${DEST}/VERSION" 2>/dev/null)" = "${VERSION}" ]; then
  fetch_marked
  fetch_mermaid
  exit 0
fi
URL="https://registry.npmjs.org/monaco-editor/-/monaco-editor-${VERSION}.tgz"
# sha512 (base64) từ `npm view monaco-editor@${VERSION} dist.integrity`
INTEGRITY="sha512-GEQWEZmfkOGLdd3XK8ryrfWz3AIP8YymVXiPHEdewrUq7mh0qrKrfHLNCXcbB6sTnMLnOZ3ztSiKcciFUkIJwQ=="
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
echo "▸ Downloading Monaco ${VERSION}…"
curl -fsSL "$URL" -o "$TMP/monaco.tgz"
GOT="sha512-$(openssl dgst -sha512 -binary "$TMP/monaco.tgz" | openssl base64 -A)"
if [ "$GOT" != "$INTEGRITY" ]; then
  echo "✗ Monaco checksum mismatch ($GOT)" >&2
  exit 1
fi
tar -xzf "$TMP/monaco.tgz" -C "$TMP" package/min/vs
rm -rf "${DEST}"
mkdir -p "${DEST}"
mv "$TMP/package/min/vs" "${DEST}/vs"
# Bỏ bản dịch giao diện (app chỉ dùng tiếng Anh).
rm -f "${DEST}"/vs/nls.messages.*.js
echo "${VERSION}" > "${DEST}/VERSION"
fetch_marked
fetch_mermaid
echo "▸ Monaco ${VERSION} in ${DEST} ($(du -sh "${DEST}" | cut -f1))"
