#!/bin/bash
# Tải Monaco Editor (bản AMD min, phiên bản ghim) vào Resources/Monaco/vs. Chạy một lần; build-app.sh và run.sh
# tự gọi nếu chưa có. Dùng curl (theo https_proxy nếu có), kiểm sha512 của npm registry.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=0.52.2
DEST=Resources/Monaco
if [ -f "${DEST}/vs/loader.js" ] && [ "$(cat "${DEST}/VERSION" 2>/dev/null)" = "${VERSION}" ]; then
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
echo "▸ Monaco ${VERSION} in ${DEST} ($(du -sh "${DEST}" | cut -f1))"
