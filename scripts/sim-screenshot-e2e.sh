#!/usr/bin/env bash
# Run-bar screenshot e2e: launch the installed Debug app with -screenshot-e2e (ScreenshotE2E.swift). It launches a fake
# app on the stub runtime, takes the run bar's screenshot action, and checks that the chat opens with exactly one
# Screenshot.png image chip in the composer and nothing sent, that committing it leaves the guest's picture in the
# project's Attachments/, and that a guest that never answers shows "Couldn't capture the app's screen." and adds
# no chip. This script also looks at the app's data container: Attachments/Screenshot.png must exist and be a PNG.
# Screenshots the chat with the chip and the run bar's error state (light and dark) to work/dist/screens/, copies results to
# work/dist/sim-runs/screenshot-e2e/ and prints the verdict. No network and no key.
#
# usage: sim-screenshot-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/screenshot-e2e"
SHOTS="$ROOT/work/dist/screens"
POLL_SECONDS=1
MAX_POLLS=180

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/screenshot-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
mkdir -p "$SHOTS"
xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
xcrun simctl launch "$UDID" "$BUNDLE" -screenshot-e2e >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/shot-error" ] || [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
if [ -f "$e2e/shot-error" ]; then
  for mode in light dark; do
    xcrun simctl ui "$UDID" appearance "$mode" >/dev/null 2>&1; sleep 1
    xcrun simctl io "$UDID" screenshot "$SHOTS/screenshot-e2e-error-$mode.png" >/dev/null 2>&1
  done
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1
fi
for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/DONE" ] || { echo "screenshot e2e: DONE never appeared (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true

# The file the chip became, from outside the app: in some project's Attachments/ under the app's data container.
attachment=$(find "$data/Documents" -path '*/Attachments/Screenshot.png' 2>/dev/null | head -1 || true)
python3 -I - "$OUT" "${attachment:-}" <<'PY'
import json, os, sys
out, attachment = sys.argv[1], sys.argv[2]
r = json.load(open(os.path.join(out, "screenshot-e2e.json")))
print(f'device={r["device"]} os={r["osVersion"]}')
print("composer chips:", ", ".join(r["chipNames"]) or "-", "| kinds:", ", ".join(r["chipKinds"]) or "-")
print("requests sent by the chat:", r["requestsSent"], "| cover closed:", r["coverGoneAfterTap"], "| app still running:", r["guestStillRunning"])
print("Attachments/ (in app):", ", ".join(r["attachmentFiles"]) or "-", "| matches guest picture:", r["attachmentMatchesGuestPicture"])
print("silent guest error:", r["errorAfterSilentGuest"], "| chips added by it:", r["chipCountAfterSilentGuest"] - 1)
reasons = list(r["reasons"])
png = b""
if attachment:
    with open(attachment, "rb") as f: png = f.read(8)
if not attachment or png != b"\x89PNG\r\n\x1a\n":
    reasons.append("Attachments/Screenshot.png isn't on disk as a PNG")
else:
    print("on disk:", attachment.split("/Documents/")[-1])
if r["pass"] and not reasons:
    print("SCREENSHOT E2E PASS")
else:
    print("SCREENSHOT E2E FAIL: " + "; ".join(reasons))
    sys.exit(2)
PY
