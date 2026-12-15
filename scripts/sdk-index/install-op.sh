#!/usr/bin/env bash
# Make the pinned 1Password CLI available in an ephemeral CI job (no sudo, nothing persists after the job).
#
# usage: install-op.sh
# Skips the download when `op` on PATH is already exactly OP_VERSION. Otherwise downloads the official macOS
# universal pkg, checks its SHA-256 against the pin below, unpacks it into $RUNNER_TEMP/op-bin and puts that
# first on PATH for later steps ($GITHUB_PATH). Never touches a secret.
#
# To bump: pick the version at https://app-updates.agilebits.com/product_history/CLI2 (stable only), download
# https://cache.agilebits.com/dist/1P/op2/pkg/v<ver>/op_apple_universal_v<ver>.pkg, check
# `pkgutil --check-signature` shows "Developer ID Installer: AgileBits Inc. (2BUA8C4S2C)" and notarized, then
# set OP_VERSION and OP_PKG_SHA256 (from `shasum -a 256`) below.
set -euo pipefail

OP_VERSION="2.43.0"
OP_PKG_SHA256="9172c0295b6e940e9c99732d85e3460fc9ceb420f31cb3be77aa2c33356dcb4e"
OP_PKG_URL="https://cache.agilebits.com/dist/1P/op2/pkg/v${OP_VERSION}/op_apple_universal_v${OP_VERSION}.pkg"

if [ "$(op --version 2>/dev/null || true)" = "$OP_VERSION" ]; then
  echo "op $OP_VERSION already installed"; exit 0
fi

TMP="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/op-install.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
BIN="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/op-bin"

curl --fail --silent --show-error --location --retry 3 --output "$TMP/op.pkg" "$OP_PKG_URL"
actual="$(shasum -a 256 "$TMP/op.pkg" | awk '{print $1}')"
if [ "$actual" != "$OP_PKG_SHA256" ]; then
  echo "error: op $OP_VERSION pkg SHA-256 mismatch (expected $OP_PKG_SHA256, got $actual)" >&2; exit 1
fi
pkgutil --expand-full "$TMP/op.pkg" "$TMP/x"
mkdir -p "$BIN"
install -m 0755 "$TMP/x/op.pkg/Payload/op" "$BIN/op"
[ -z "${GITHUB_PATH:-}" ] || echo "$BIN" >> "$GITHUB_PATH"
got="$(PATH="$BIN:$PATH" op --version)"
[ "$got" = "$OP_VERSION" ] || { echo "error: installed op reports $got, wanted $OP_VERSION" >&2; exit 1; }
echo "installed op $got"
