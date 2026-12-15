#!/usr/bin/env bash
# Build the SDK and Testing indexes for the detected release and verify them. Run by run_update.sh under
# with-apple-cookie, so APPLE_DOWNLOAD_COOKIE is set; nothing else here may see the job's tokens.
#
# usage: build_verify.sh <work-dir> <base-ref>
# Reads <work>/detect.json; writes <work>/out/iphoneos-<ver>[-testing].json, iphoneos-<ver>-paths.txt, report.json and verify.log.
# Exits non-zero only when the build fails (auth, unreachable .xip, changed archive format). A failed verification
# is not an error here: verify.log lacks `VERIFY RESULT: pass` and open_pr makes a draft.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WORK="${1:?usage: build_verify.sh <work-dir> <base-ref>}"
BASE="${2:?usage: build_verify.sh <work-dir> <base-ref>}"
CATALOG="host/EditRunKit/Sources/EditRunKit/SDK/Index/SDKCatalog.swift"
NO_TOKENS=(env -u OP_SERVICE_ACCOUNT_TOKEN -u GH_TOKEN -u NOTIFY_GH_TOKEN)  # the cookie stays: the fetch needs it

field() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$WORK/detect.json" "$1"; }
URL="$(field url)"; SDK_VERSION="$(field sdkVersion)"
OUT="$WORK/out"; VERIFY_WT="$WORK/verify-wt"
trap 'git -C "$REPO" worktree remove --force "$VERIFY_WT" 2>/dev/null || true' EXIT

echo "== build indexes from $URL"
PREV="$HERE/$(python3 -I "$HERE/pins.py" read iphoneos resourceName).json"
"${NO_TOKENS[@]}" python3 -I "$HERE/build_all.py" --xip "$URL" --url "$URL" --from-index "$PREV" --prev-paths "${PREV%.json}-paths.txt" --out-dir "$OUT" \
  --report "$WORK/report.json" > "$WORK/build.json"
SDK_JSON="$OUT/iphoneos-$SDK_VERSION.json"; TESTING_JSON="$OUT/iphoneos-$SDK_VERSION-testing.json"
SDK_SHA="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["sdkSha256"])' "$WORK/build.json")"
cat "$WORK/report.json"

echo "== verify (installs the SDK from the new index, compiles the samples)"
git -C "$REPO" worktree add --detach "$VERIFY_WT" "$BASE" > /dev/null
cp "$SDK_JSON" "$TESTING_JSON" "$VERIFY_WT/scripts/sdk-index/"
python3 -I "$VERIFY_WT/scripts/sdk-index/pins.py" add --sdk-version "$SDK_VERSION" --sha256 "$SDK_SHA" \
  --resource-name "iphoneos-$SDK_VERSION" --file "$VERIFY_WT/$CATALOG"
XIP_URL="$URL" SLICE=- TOOLCHAIN_REPORT="$WORK/toolchain.json" "$VERIFY_WT/scripts/sdk-e2e.sh" > "$WORK/verify.log" 2>&1 || echo "verify exited non-zero"
tail -n 12 "$WORK/verify.log"
