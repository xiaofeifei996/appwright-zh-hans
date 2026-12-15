#!/usr/bin/env bash
# Download the pinned frontend kit (see package_frontend.sh and frontend.json) and unpack it, so verify can compile
# the samples with the app's own compiler. Never fails the job: a missing asset, a hash mismatch or a broken kit is
# recorded as FRONTEND_KIT_ERROR=<reason>, which makes the toolchain decision fail closed ("kit unavailable").
#
# usage: fetch_frontend_kit.sh [dest-dir]      (default $RUNNER_TEMP/frontend-kit)
# env: GH_TOKEN (read access to the release repo; the job's github.token), KIT_REPO (default $GITHUB_REPOSITORY, the
#      private appwright-sdk-index repo the workflow runs in), PIN_FILE (default frontend.json beside this script)
# Output: appends FRONTEND_KIT=<dest> or FRONTEND_KIT_ERROR=<reason> to $GITHUB_ENV (stdout when that is unset).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DEST="${1:-${RUNNER_TEMP:?set RUNNER_TEMP or pass a dest dir}/frontend-kit}"
PIN_FILE="${PIN_FILE:-$HERE/frontend.json}"
KIT_REPO="${KIT_REPO:-${GITHUB_REPOSITORY:-blackpaw-studio/appwright-sdk-index}}"

emit() { if [ -n "${GITHUB_ENV:-}" ]; then echo "$1=$2" >> "$GITHUB_ENV"; else echo "$1=$2"; fi; }
unavailable() { echo "frontend kit unavailable: $1" >&2; emit FRONTEND_KIT_ERROR "$1"; exit 0; }  # reasons are single-line, fixed text

# One python start reads every pin field (tab-separated; none of them may contain a tab or newline).
IFS=$'\t' read -r TAG ASSET SHA BYTES SWIFT_VERSION < <(python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); print("\t".join(str(p[k]) for k in ("tag","asset","sha256","bytes","swiftVersion")))' "$PIN_FILE" 2>/dev/null)
[ -n "$TAG" ] && [ -n "$ASSET" ] && [ -n "$SHA" ] && [ -n "$BYTES" ] || unavailable "frontend.json is missing or incomplete"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/frontend-kit-dl.XXXXXX")" || unavailable "no temp dir"
trap 'rm -rf "$TMP"' EXIT
gh release download "$TAG" -R "$KIT_REPO" -p "$ASSET" -D "$TMP" --clobber > "$TMP/gh.log" 2>&1 \
  || unavailable "release $TAG or its asset $ASSET could not be downloaded from $KIT_REPO"
FILE="$TMP/$ASSET"
[ -f "$FILE" ] || unavailable "asset $ASSET is not in release $TAG"
[ "$(stat -f%z "$FILE" 2>/dev/null || stat -c%s "$FILE")" = "$BYTES" ] || unavailable "asset $ASSET has a different size than frontend.json pins"
[ "$(shasum -a 256 "$FILE" | cut -d' ' -f1)" = "$SHA" ] || unavailable "asset $ASSET does not match the sha256 in frontend.json"

rm -rf "$DEST"; mkdir -p "$DEST" || unavailable "cannot create $DEST"
tar -xzf "$FILE" -C "$DEST" > "$TMP/tar.log" 2>&1 || unavailable "asset $ASSET does not unpack"
[ -x "$DEST/bin/swift-frontend" ] && [ -d "$DEST/resource-dir" ] || unavailable "asset $ASSET is not a frontend kit"
[ "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("swiftVersion"))' "$DEST/KIT.json" 2>/dev/null)" = "$SWIFT_VERSION" ] \
  || unavailable "the kit's KIT.json does not name $SWIFT_VERSION"
"$DEST/bin/swift-frontend" -version > /dev/null 2>&1 || unavailable "the kit's swift-frontend does not run on this runner"
echo "frontend kit ready: $DEST ($SWIFT_VERSION)"
emit FRONTEND_KIT "$DEST"
