#!/usr/bin/env bash
# Guest notifications e2e (P-12). Launch 1 (-notify-e2e, NotifyE2E.swift): a fake app on the stub runtime asks for
# authorization as it starts and, through the shipping C core like the guest hook (requests numbered by seq), sends a
# removeAll then an add whose file lands first (the add must survive), adds a time-interval and a repeating
# calendar notification, an attachment case (refused), fills the project to its cap of 20 plus one (refused) and removes
# one; then the Notifications sheet's rows and a pending item's deep link through the notification delegate's route.
# Authorization is injected as granted, so no system alert appears; Appwright's real center holds the rest.
# Between launches this script reads the pending state from a fresh process (-dump-guest-notifications): mid-scenario,
# then again after launch 2 (-notify-e2e-delete) deletes the project. Asserts the namespaced ids, deepLink, guestProject
# and trigger kinds, and an empty dump after the delete. Results go to work/dist/sim-runs/notify-e2e/. No network, no key.
#
# usage: sim-notify-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/notify-e2e"
POLL_SECONDS=1
MAX_POLLS=120

xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/notify-e2e"
dump="$data/Documents/notify-dump.json"
rm -rf "$OUT"; mkdir -p "$OUT"

run() {  # run <flag> <file to wait for>
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" "$1" >/dev/null
  for _ in $(seq $MAX_POLLS); do [ -e "$2" ] && break; sleep $POLL_SECONDS; done
  [ -e "$2" ] || { echo "notify e2e: $(basename "$2") never appeared after $1 (crash/timeout)"; exit 1; }
  sleep 1
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}

# The simulator's real center refuses adds until Appwright may post notifications, and simctl can't grant that: ask
# for a provisional grant, which needs no alert. It stays granted for the app's install.
permission="$data/Documents/notify-permission.json"
rm -f "$permission"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
xcrun simctl launch "$UDID" "$BUNDLE" -request-notification-permission >/dev/null
for _ in $(seq 20); do
  [ -f "$permission" ] && break
  sleep $POLL_SECONDS
done
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
grep -q '"authorized"' "$permission" 2>/dev/null \
  || { echo "notify e2e: notifications aren't authorized ($(cat "$permission" 2>/dev/null || echo 'no answer'); provisional grant refused?)"; exit 1; }
cp "$permission" "$OUT/"

rm -f "$dump"; rm -rf "$e2e"
run -notify-e2e "$e2e/PAUSED"
run -dump-guest-notifications "$dump"; mv "$dump" "$OUT/dump-mid.json"
run -notify-e2e-delete "$e2e/DONE"
run -dump-guest-notifications "$dump"; mv "$dump" "$OUT/dump-after.json"
cp "$e2e"/*.json "$OUT/"

python3 -I - "$OUT" <<'PY'
import json, os, sys
out = sys.argv[1]
r = json.load(open(os.path.join(out, "notify-e2e.json")))
d = json.load(open(os.path.join(out, "notify-e2e-delete.json")))
mid = json.load(open(os.path.join(out, "dump-mid.json")))["pending"]
after = json.load(open(os.path.join(out, "dump-after.json")))["pending"]
pid = r["projectID"]
reasons = list(r["reasons"]) + list(d["reasons"])
print("authorize:", r["authorizeReply"])
print("adds:", r["addReplies"])
print("removeAll then add, add landed first; pending:", r["pendingAfterOutOfOrder"])
print("attachment:", r["attachmentReply"])
print("21st:", r["capReply"])
print("pending after remove:", r["pendingAfterRemove"], "| sheet rows:", len(r["sheetTitles"]), "| repeating:", r["sheetRepeatCount"])
print("route: run links took it:", r["routeTakenByRunLinks"], "| outcome:", r["routeOutcome"])
mine = [p for p in mid if p["id"].startswith(f"guest.{pid}.")]
print(f"fresh-process dump (mid): {len(mine)} for this project, {len(mid)} guest in all")
if len(mine) != 19: reasons.append(f"mid dump has {len(mine)} of this project's notifications, expected 19")
if f"guest.{pid}.n0" in {p["id"] for p in mine}: reasons.append("the removed notification is still pending")
for p in mine:
    if p["userInfo"].get("deepLink") != f"appwright://run/{pid}": reasons.append(f'{p["id"]} deepLink {p["userInfo"].get("deepLink")}'); break
    if p["userInfo"].get("guestProject") != pid: reasons.append(f'{p["id"]} guestProject {p["userInfo"].get("guestProject")}'); break
kinds = {p["id"].split(".")[-1]: (p["trigger"], p["repeats"]) for p in mine}
if kinds.get("water") != ["interval", False] and kinds.get("water") != ("interval", False): reasons.append(f'water trigger {kinds.get("water")}')
if tuple(kinds.get("standup", ())) != ("calendar", True): reasons.append(f'standup trigger {kinds.get("standup")}')
left = [p for p in after if p["id"].startswith(f"guest.{pid}.")]
print(f"delete: pending before {d['pendingBefore']}, after {d['pendingAfter']} | fresh-process dump (after): {len(left)} for this project")
if left: reasons.append(f"{len(left)} of this project's notifications survived the delete")
if r["pass"] and d["pass"] and not reasons:
    print("NOTIFY E2E PASS")
else:
    print("NOTIFY E2E FAIL: " + "; ".join(reasons))
    sys.exit(2)
PY
