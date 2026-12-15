#!/usr/bin/env bash
# Stage 4 step 10: launch the installed Debug app with -agent-e2e, which runs a scripted agent (read the design guide and
# a stubbed docs page, then break → fix → end_turn) against the real tools and the real BuildService, through the "New with Agent" screen. Screenshots the
# finished run (and the agent-check banner during the final check), copies results to work/dist/sim-runs/agent-e2e/,
# prints the builds, the banner states and the verdict.
# No network and no key: the backend is a ScriptedBackend.
#
# usage: sim-agent-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/agent-e2e"
SHOTS="$ROOT/work/dist/screens"
HOLD_SECONDS=4
POLL_SECONDS=1
MAX_POLLS=900

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/agent-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
mkdir -p "$SHOTS"
xcrun simctl launch "$UDID" "$BUNDLE" -agent-e2e -agent-e2e-hold "$HOLD_SECONDS" >/dev/null

wait_for() {  # wait_for <marker>
  for _ in $(seq $MAX_POLLS); do
    [ -f "$e2e/$1" ] && return 0
    sleep $POLL_SECONDS
  done
  echo "agent e2e: marker $1 never appeared (crash/timeout)"; return 1
}
# The live write card while a file is being typed: its marker is dropped once the card shows a few lines, and the
# typing lasts about a second, so this capture is best effort too.
for _ in $(seq $((MAX_POLLS * 4))); do
  [ -f "$e2e/shot-live-write" ] || [ -f "$e2e/shot-final" ] && break
  sleep 0.25
done
if [ -f "$e2e/shot-live-write" ] && [ ! -f "$e2e/shot-final" ]; then
  xcrun simctl io "$UDID" screenshot "$SHOTS/agent-live-e2e-writing.png" >/dev/null 2>&1
fi
# The banner during the final check: its window runs on its own clock, so this capture is best effort. A run that
# never shows it reaches shot-final instead, and the verdict says why.
for _ in $(seq $((MAX_POLLS * 4))); do
  [ -f "$e2e/shot-check" ] || [ -f "$e2e/shot-final" ] && break
  sleep 0.25
done
if [ -f "$e2e/shot-check" ] && [ ! -f "$e2e/shot-final" ]; then
  xcrun simctl io "$UDID" screenshot "$SHOTS/agent-check-e2e-final-check.png" >/dev/null 2>&1
fi
wait_for shot-final || exit 1
xcrun simctl io "$UDID" screenshot "$SHOTS/stage4-agent-e2e-final.png" >/dev/null 2>&1
wait_for DONE || exit 1
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"

python3 - "$OUT" <<'PY'
import json, os, sys
out = sys.argv[1]
r = json.load(open(os.path.join(out, "agent-e2e.json")))
print(f'device={r["device"]} os={r["osVersion"]} outcome={r["outcome"]} turns={r["turns"]} failed builds={r["failedBuilds"]} launches recorded={r["launchCount"]} guide reads={r.get("designGuideReads")} docs lookups={r.get("docsLookups")}')
for i, b in enumerate(r["builds"], 1):
    where = f'{b["firstErrorFile"]}:{b["firstErrorLine"]}' if b.get("firstErrorFile") else "-"
    print(f'{i:>2} {"ok" if b["succeeded"] else "failed":6} errors={b["errorCount"]} first error={where} (expected line {r["expectedErrorLine"]}) guest={"yes" if b["hasGuest"] else "no"} compileSkipped={b.get("compileSkipped")} packages compiled={b.get("compiledPackages")}')
print(f'packaged assets={r.get("packagedAssets")} downloads={[(d["name"], d["host"], d["bytes"]) for d in r.get("downloads", [])]} assetsWritten={[(w["name"], w["bytes"]) for w in r.get("assetsWritten", [])]}')
print(f'attachments={len(r.get("attachments", []))} ({[a["name"] for a in r.get("attachments", [])]}) addedToApp={len(r.get("addedToApp", []))} ({[(a["attachment"], a["asset"]) for a in r.get("addedToApp", [])]}) imageBlocksInFirstRequest={r.get("imageBlocksInFirstRequest")}')
pk = r.get("packages") or {}
print(f'packages: pinned={[(x["url"].rsplit("/", 1)[-1], x["tag"]) for x in pk.get("records") or []]} compiledPackage rows={pk.get("compiledNames")} executable holds package code={pk.get("executableHasPackageCode")}')
rs = r.get("resources") or {}
print(f'resources: deck={"ok" if rs.get("deck") == rs.get("expectedDeck") else "WRONG"} fr strings={"yes" if rs.get("frenchStrings") else "no"} stringsdict={rs.get("hasFrenchStringsdict")} catalog in app={rs.get("hasCatalogInApp")} CFBundleLocalizations={rs.get("localizations")} region={rs.get("developmentRegion")} GreetKit bundle id={rs.get("greetBundleIdentifier")} greeting.txt={"yes" if rs.get("greetingFile") else "no"} bundle fr={rs.get("greetBundleHasFrench")}')
ss = r.get("screenshot") or {}
print(f'screenshot run: image blocks in result={ss.get("imageBlocks")} Screen( text={ss.get("hasScreenText")} agent.json screenshots={[(x["runId"], x["bytes"], x["blank"]) for x in ss.get("records") or []]}')
print(f'rename_app: project.json name={r.get("renamedProjectName")} feed row={r.get("sawRenamedRow")}')
ci = r.get("checkIndicator") or {}
print(f'check banner: during final check={ci.get("sawFinalCheck")} done={ci.get("sawDone")} cleared after={ci.get("clearedAfter")}')
lp = r.get("liveProgress") or {}
seen = lp.get("sawLiveCards", [])
bad = [c for c in lp.get("counts", []) if c.get("added") != c["expectedAdded"] or c.get("removed") != c["expectedRemoved"]]
print(f'live write: seen={seen} counts match={lp.get("sameWrites") and not bad} ({len(lp.get("counts", []))} writes checked)')
for c in bad: print(f'  mismatch {c["name"]}: logged +{c.get("added")} -{c.get("removed")}, expected +{c["expectedAdded"]} -{c["expectedRemoved"]}')
if r.get("outcomeDetail"): print("detail:", r["outcomeDetail"])
if r["pass"]:
    print("AGENT E2E PASS")
else:
    print("AGENT E2E FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY
