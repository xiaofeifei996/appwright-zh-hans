#!/usr/bin/env bash
# Project import screenshots via the `-ui-demo import-…` scenes (see UIDemo+Import.swift): the + menu, the GitHub sheet
# empty and after a failed fetch, the bundle ID collision alert and the report after a best-effort import, each in light,
# dark and light at AX5 text. Fetches are scripted, so there is no network.
# Writes work/dist/screens/import-<scene>-{light,dark,ax5}.png (or $SHOTS_DIR).
#
# usage: sim-import-screens.sh [scene ...]   (default: every scene; expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS=${SHOTS_DIR:-"$ROOT/work/dist/screens"}
SETTLE=${SETTLE:-7}
SCENES=(import-menu import-github import-github-error import-collision import-refused import-report)
[ $# -gt 0 ] && SCENES=("$@")
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" content_size large >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

shoot() {  # shoot <scene> <appearance> <content size> <file name>
  xcrun simctl ui "$UDID" appearance "$2" >/dev/null
  xcrun simctl ui "$UDID" content_size "$3" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" >/dev/null
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$4.png"
}

xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
for scene in "${SCENES[@]}"; do
  shoot "$scene" light large "$scene-light"
  shoot "$scene" dark large "$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "$scene-ax5"
done
