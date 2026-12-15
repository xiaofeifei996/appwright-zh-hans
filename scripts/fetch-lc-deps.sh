#!/usr/bin/env bash
# Fetch LiveContainer's binary dependency (OpenSSL.xcframework) into vendor/LiveContainer/Dependencies/,
# verifying a pinned sha256. Idempotent: a present, stamped copy is left alone.
#
# usage: fetch-lc-deps.sh
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEPS="$ROOT/vendor/LiveContainer/Dependencies"
URL=https://github.com/krzyzanowskim/OpenSSL/releases/download/3.6.5000/OpenSSL.xcframework.zip
SHA256=f50188506490c643715489217d32e458d06cee5579399ff616f0ce2038169fea
STAMP="$DEPS/OpenSSL.xcframework.sha256"  # outside the bundle: the xcframework is code-signed

if [[ -d "$DEPS/OpenSSL.xcframework" && -f "$STAMP" && $(cat "$STAMP") == "$SHA256" ]]; then
  echo "OpenSSL.xcframework present ($SHA256)"; exit 0
fi

mkdir -p "$DEPS"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
curl -fsSL --retry 3 -o "$TMP/OpenSSL.xcframework.zip" "$URL"
GOT=$(shasum -a 256 "$TMP/OpenSSL.xcframework.zip" | cut -d' ' -f1)
if [[ $GOT != "$SHA256" ]]; then
  echo "OpenSSL.xcframework.zip sha256 mismatch: got $GOT, want $SHA256" >&2; exit 1
fi
(cd "$TMP" && unzip -q OpenSSL.xcframework.zip)
rm -rf "$DEPS/OpenSSL.xcframework"
mv "$TMP/OpenSSL.xcframework" "$DEPS/OpenSSL.xcframework"
echo "$SHA256" > "$STAMP"
echo "OpenSSL.xcframework fetched and verified ($SHA256)"
