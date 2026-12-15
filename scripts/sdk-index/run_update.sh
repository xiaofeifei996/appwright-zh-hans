#!/usr/bin/env bash
# Detect a new Xcode release, build its SDK and Testing indexes from Apple's .xip, verify, and open a PR.
#
# usage: scripts/sdk-index/run_update.sh [--version <xcode>] [--include-rc] [--dry-run] [--base <ref>]
#   --version   force this Xcode release (skips the pin and PR checks; how a 27.2 dry run reproduces)
#   --include-rc  let a release candidate count
#   --dry-run   open_pr prints the body and git/gh commands instead of running them (no GitHub token needed)
#   --base      with --dry-run only: the ref the PR is cut from and compared with (default origin/main)
# Environment: GH_TOKEN_REF (op:// reference of the PAT; default the job vault's item), NOTIFY_GH_TOKEN and
# NOTIFY_REPO (see notify.sh), KEEP=1 keeps the work dir.
# Needs OP_SERVICE_ACCOUNT_TOKEN (the job's service account) for `op run`.
#
# Order: detect -> (only with work to do) mint the Apple cookie around build_verify.sh -> open_pr. The cookie
# exists only inside build_verify.sh (one scan, two builds, then verify); detect and open_pr never see it, and
# open_pr alone gets the GitHub token. Any failure notifies once and exits non-zero; there is no retry loop.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"

VERSION="" INCLUDE_RC="" DRY="" BASE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="${2:?--version needs a value}"; shift 2 ;;
    --include-rc) INCLUDE_RC=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --base) BASE="${2:?--base needs a ref}"; shift 2 ;;
    *) echo "usage: run_update.sh [--version X] [--include-rc] [--dry-run] [--base REF]" >&2; exit 2 ;;
  esac
done
if [ -n "$BASE" ] && [ -z "$DRY" ]; then echo "error: --base is for --dry-run only; a real run is based on origin/main" >&2; exit 2; fi
BASE="${BASE:-origin/main}"
GH_TOKEN_REF="${GH_TOKEN_REF:-op://appwright-sdk-index/GitHub Personal Access Token/credential}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sdk-index-run.XXXXXX")"
trap '[ "${KEEP:-0}" = 1 ] || rm -rf "$WORK"' EXIT
exec > >(tee -a "$WORK/run.log") 2>&1
git -C "$REPO" worktree prune 2>/dev/null || true  # forget verify worktrees an earlier killed run left behind

# The workflow's last step reports a run that was killed outright; this marker tells it we already notified.
# $RUNNER_TEMP is per job and the job's VM is deleted afterwards, so there is no cross-run state to clear.
NOTIFIED_MARKER="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/sdk-index-notified"
rm -f "$NOTIFIED_MARKER"
CHILD=""  # the background build; it leads its own process group
fail() {  # fail <what>: stop the build's whole process group, notify once, stop
  echo "FAILED: $1" >&2
  [ -z "$CHILD" ] || kill -TERM -- "-$CHILD" 2>/dev/null || true
  [ ! -e "$NOTIFIED_MARKER" ] || exit 1  # a second signal during notify must not file a second issue
  : > "$NOTIFIED_MARKER" 2>/dev/null || true  # marker first: a kill mid-notify then yields at most zero issues, never two
  "$HERE/notify.sh" "$1" "$WORK/run.log" || true
  exit 1
}
# A killed run (the job's timeout or a cancel sends TERM/INT) still reports once: stop the build, then fail.
on_signal() { fail "run interrupted or timed out ($1)"; }
trap 'on_signal TERM' TERM
trap 'on_signal INT' INT
supervised() {  # run in the background and wait, so a signal is handled at once, not after the child exits
  set -m; "$@" & CHILD=$!; set +m  # job control gives the child its own process group
  local rc=0; wait "$CHILD" || rc=$?
  CHILD=""; return "$rc"
}
with_gh_token() { GH_TOKEN="$GH_TOKEN_REF" op run -- "$@"; }

echo "== detect"
DETECT_ARGS=(); [ -z "$VERSION" ] || DETECT_ARGS+=(--version "$VERSION"); [ -z "$INCLUDE_RC" ] || DETECT_ARGS+=(--include-rc)
if [ -n "$VERSION" ]; then python3 -I "$HERE/detect.py" ${DETECT_ARGS[@]+"${DETECT_ARGS[@]}"} > "$WORK/detect.json" || fail "detect failed"
else with_gh_token python3 -I "$HERE/detect.py" ${DETECT_ARGS[@]+"${DETECT_ARGS[@]}"} > "$WORK/detect.json" || fail "detect failed"; fi
cat "$WORK/detect.json"
if [ "$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$WORK/detect.json")" = 0 ]; then
  echo "no new release"; exit 0
fi
SDK_VERSION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["sdkVersion"])' "$WORK/detect.json")"

echo "== build and verify (Apple cookie minted for this step only)"
supervised "$HERE/with-apple-cookie" "$HERE/build_verify.sh" "$WORK" "$BASE" \
  || fail "building the indexes failed (auth, unreachable .xip or a changed archive format)"

echo "== open PR${DRY:+ (dry run)}"
PR_ARGS=(--detect "$WORK/detect.json" --sdk-index "$WORK/out/iphoneos-$SDK_VERSION.json"
         --testing-index "$WORK/out/iphoneos-$SDK_VERSION-testing.json" --report "$WORK/report.json"
         --verify-log "$WORK/verify.log" --toolchain "$WORK/toolchain.json" --base "$BASE")
[ -z "$DRY" ] || PR_ARGS+=(--dry-run)
if [ -n "$DRY" ]; then python3 -I "$HERE/open_pr.py" "${PR_ARGS[@]}" || fail "open_pr failed"
else with_gh_token python3 -I "$HERE/open_pr.py" "${PR_ARGS[@]}" || fail "open_pr failed"; fi
echo "== done"
