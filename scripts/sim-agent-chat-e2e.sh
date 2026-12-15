#!/usr/bin/env bash
# Stage 5 step 7 + agent questions: launch the installed Debug app with -agent-chat-e2e, which drives one agent chat
# (a ScriptedBackend, the real tools and the real BuildService). Phase 1: request 1 asks two questions, is answered,
# writes a crashing app, builds and runs it (the stub guest dies with a SIGTRAP), fixes it and builds; the final check
# launches the healthy app and leaves it open; request 2 asks again and the app writes ASKING and parks. This script kills the app there
# (simctl terminate, mid-ask) and relaunches it with -agent-chat-e2e-resume. Phase 2 loads the saved thread, answers the
# pending ask, finishes request 2 (edits ContentView.swift, builds; its final check launches again), then Undo. The final
# check is each request's only launch (the stub runtime on the simulator). The app checks that Undo restores the files and fileOrder
# request 1 left, that the undo note is in thread.json, that request 2 started from request 1's messages, and the
# ask/kill/resume checks and the network-access checks (request 1 asks to use komga.local:25600 and the scripted user
# allows it; request 2 asks again after the relaunch and is answered at once; the guest plist allows local networking).
# Copies results to work/dist/sim-runs/agent-chat-e2e/ and prints the verdict.
# After that, a second scenario (-agent-chat-e2e-background) runs one request across the app leaving and returning with
# a recorded continued task, Live Activity and notifications and a scripted lifecycle, then prints its own verdict
# (AGENT CHAT E2E BACKGROUND PASS). Results go to work/dist/sim-runs/agent-chat-e2e-background/.
# A third scenario (-agent-chat-history-e2e) covers chat history: two chats in one project, a kill and relaunch, reopening
# the first chat, a request in it and Undo (AGENT CHAT HISTORY E2E PASS). Results go to
# work/dist/sim-runs/agent-chat-history-e2e/.
# A fourth scenario (-agent-chat-retry-e2e) covers Retry: a request fails on a scripted API error after a build, the app is
# killed and relaunched, and the retry resumes the same request from the saved messages (AGENT CHAT RETRY E2E PASS).
# Results go to work/dist/sim-runs/agent-chat-retry-e2e/.
# A fifth scenario (-agent-chat-answer-e2e) covers replies: a question the agent answers in text finishes as "answered"
# (no build, no nudge) and each request's reply is read back from the thread (AGENT CHAT ANSWER E2E PASS). Results go to
# work/dist/sim-runs/agent-chat-answer-e2e/.
# A sixth scenario (-agent-chat-review-e2e) covers the fresh-context review: a changed request is reviewed by a scripted
# reviewer (it sees the intent and diff but no chat, and can only read), the review is saved, and Fix these sends only the
# selected finding as a new request (AGENT CHAT REVIEW E2E PASS). Results go to work/dist/sim-runs/agent-chat-review-e2e/.
# A seventh scenario (-agent-chat-e2e -provider openai) runs one request on an OpenAI model through the real
# OpenAIChatBackend over scripted Chat Completions SSE: a tool call split across chunks, a build, a run whose screenshot
# must come back as an image_url in a user message, and the answer; every request must go to api.openai.com with only
# the OpenAI key (AGENT CHAT PROVIDER E2E PASS). Results go to work/dist/sim-runs/agent-chat-provider-e2e/.
# No network and no key.
#
# usage: sim-agent-chat-e2e.sh                     all scenarios
#        sim-agent-chat-e2e.sh --provider openai   only the OpenAI provider pass
# (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/agent-chat-e2e"
POLL_SECONDS=1
MAX_POLLS=900

# The provider pass: one launch, no kill. The app drives the request and writes DONE.
provider_pass() {
  local provider=$1
  local data dir out
  data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
  dir="$data/Documents/agent-chat-provider-e2e"
  out="$ROOT/work/dist/sim-runs/agent-chat-provider-e2e"
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  rm -rf "$dir"
  xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-e2e -provider "$provider" >/dev/null
  for _ in $(seq $MAX_POLLS); do
    [ -f "$dir/DONE" ] && break
    sleep $POLL_SECONDS
  done
  [ -f "$dir/DONE" ] || { echo "agent chat provider e2e: DONE never appeared (crash/timeout)"; return 1; }
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  rm -rf "$out"; mkdir -p "$out"
  cp -R "$dir/." "$out/"
  python3 -I - "$out" "$provider" <<'PY'
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "agent-chat-provider-e2e.json")))
print(f'provider={sys.argv[2]} device={r["device"]} os={r["osVersion"]} requests={r["requests"]} outcomes={r["outcomes"]} cost={r.get("costUSD")}')
print("urls:", ", ".join(sorted(set(r["urls"]))) or "-")
if r["pass"]:
    print("AGENT CHAT PROVIDER E2E PASS")
else:
    print("AGENT CHAT PROVIDER E2E FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY
}

if [ "${1:-}" = "--provider" ]; then
  [ "${2:-}" = "openai" ] || { echo "usage: $0 [--provider openai]"; exit 64; }
  provider_pass "$2"
  exit $?
fi

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/agent-chat-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-e2e >/dev/null

# Phase 1 parks on ASKING; kill the app there, then relaunch to resume the pending ask.
for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/ASKING" ] || [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
if [ -f "$e2e/ASKING" ]; then
  xcrun simctl terminate "$UDID" "$BUNDLE"
  xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-e2e -agent-chat-e2e-resume >/dev/null
fi

for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/DONE" ] || { echo "agent chat e2e: DONE never appeared (crash/timeout)"; exit 1; }
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"

status=0
python3 -I - "$OUT" <<'PY' || status=$?
import json, os, sys
out = sys.argv[1]
r = json.load(open(os.path.join(out, "agent-chat-e2e.json")))
print(f'device={r["device"]} os={r["osVersion"]} backend requests={r["backendRequests"]} launches recorded={r["launchCount"]} resumed from pending ask={r["resumedFromPendingAsk"]}')
for i, outcome in enumerate(r["requestOutcomes"], 1):
    print(f'request {i}: {outcome}')
print("file order after request 1:", ", ".join(r["fileOrderAfterRequest1"]) or "-")
print("file order after undo:     ", ", ".join(r["fileOrderAfterUndo"]) or "-")
if r["pass"]:
    print("AGENT CHAT E2E PASS")
else:
    print("AGENT CHAT E2E FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY

# The background scenario: one launch, no kill. The app drives the whole request and writes DONE.
BG_OUT="$ROOT/work/dist/sim-runs/agent-chat-e2e-background"
bg="$data/Documents/agent-chat-e2e-background"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$bg"
xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-e2e-background >/dev/null
for _ in $(seq $MAX_POLLS); do
  [ -f "$bg/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$bg/DONE" ] || { echo "agent chat e2e background: DONE never appeared (crash/timeout)"; exit 1; }
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$BG_OUT"; mkdir -p "$BG_OUT"
cp -R "$bg/." "$BG_OUT/"

python3 -I - "$BG_OUT" <<'PY' || status=$?
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "agent-chat-e2e-background.json")))
print(f'device={r["device"]} os={r["osVersion"]} request outcomes={r["requestOutcomes"]} sheet requests={r["sheetRequests"]}')
print("activity phases:", " > ".join(r["activityPhases"]), "| ended with:", r["activityEndedWith"])
for i, body in enumerate(r["notifications"], 1):
    print(f"notification {i}: {body}")
print("tasks submitted:", ", ".join(x.rsplit(".", 1)[-1] for x in r["submissions"]), "| completed:", ", ".join(r["completions"]))
print("turns in summary:", r["turnNumbers"])
if r["pass"]:
    print("AGENT CHAT E2E BACKGROUND PASS")
else:
    print("AGENT CHAT E2E BACKGROUND FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY

# The chat history scenario: chat A (two requests), New Chat, chat B (one request), kill, relaunch, reopen A, a third
# request, Undo. Phase 1 parks on PARKED and this script kills the app there.
HIST_OUT="$ROOT/work/dist/sim-runs/agent-chat-history-e2e"
hist="$data/Documents/agent-chat-history-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$hist"
xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-history-e2e >/dev/null
for _ in $(seq $MAX_POLLS); do
  [ -f "$hist/PARKED" ] || [ -f "$hist/DONE" ] && break
  sleep $POLL_SECONDS
done
if [ -f "$hist/PARKED" ]; then
  xcrun simctl terminate "$UDID" "$BUNDLE"
  xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-history-e2e -agent-chat-history-e2e-resume >/dev/null
fi
for _ in $(seq $MAX_POLLS); do
  [ -f "$hist/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$hist/DONE" ] || { echo "agent chat history e2e: DONE never appeared (crash/timeout)"; exit 1; }
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$HIST_OUT"; mkdir -p "$HIST_OUT"
cp -R "$hist/." "$HIST_OUT/"

python3 -I - "$HIST_OUT" <<'PY' || status=$?
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "agent-chat-history-e2e.json")))
print(f'device={r["device"]} os={r["osVersion"]} backend requests={r["backendRequests"]}')
print("chat A request outcomes:", ", ".join(r["requestOutcomes"]) or "-")
print("chat titles (current first):", " | ".join(r["chatTitles"]) or "-")
if r["pass"]:
    print("AGENT CHAT HISTORY E2E PASS")
else:
    print("AGENT CHAT HISTORY E2E FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY

# The retry scenario: request 1 fails on the API after building; kill and relaunch at PARKED; the retry finishes it.
RETRY_OUT="$ROOT/work/dist/sim-runs/agent-chat-retry-e2e"
retry="$data/Documents/agent-chat-retry-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$retry"
xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-retry-e2e >/dev/null
for _ in $(seq $MAX_POLLS); do
  [ -f "$retry/PARKED" ] || [ -f "$retry/DONE" ] && break
  sleep $POLL_SECONDS
done
if [ -f "$retry/PARKED" ]; then
  xcrun simctl terminate "$UDID" "$BUNDLE"
  xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-retry-e2e -agent-chat-retry-e2e-resume >/dev/null
fi
for _ in $(seq $MAX_POLLS); do
  [ -f "$retry/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$retry/DONE" ] || { echo "agent chat retry e2e: DONE never appeared (crash/timeout)"; exit 1; }
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$RETRY_OUT"; mkdir -p "$RETRY_OUT"
cp -R "$retry/." "$RETRY_OUT/"

python3 -I - "$RETRY_OUT" <<'PY' || status=$?
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "agent-chat-retry-e2e.json")))
print(f'device={r["device"]} os={r["osVersion"]} retry backend requests={r["backendRequests"]}')
print(f'outcome after failure: {r["outcomeAfterFailure"]}; after retry: {r["outcomeAfterRetry"]}')
if r["pass"]:
    print("AGENT CHAT RETRY E2E PASS")
else:
    print("AGENT CHAT RETRY E2E FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY

# The answer scenario: a question answered in text (no build), then a change that builds; both replies read back.
ANS_OUT="$ROOT/work/dist/sim-runs/agent-chat-answer-e2e"
ans="$data/Documents/agent-chat-answer-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$ans"
xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-answer-e2e >/dev/null
for _ in $(seq $MAX_POLLS); do
  [ -f "$ans/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$ans/DONE" ] || { echo "agent chat answer e2e: DONE never appeared (crash/timeout)"; exit 1; }
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$ANS_OUT"; mkdir -p "$ANS_OUT"
cp -R "$ans/." "$ANS_OUT/"

python3 -I - "$ANS_OUT" <<'PY' || status=$?
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "agent-chat-answer-e2e.json")))
print(f'device={r["device"]} os={r["osVersion"]} backend requests={r["backendRequests"]} outcomes={r["outcomes"]}')
if r["pass"]:
    print("AGENT CHAT ANSWER E2E PASS")
else:
    print("AGENT CHAT ANSWER E2E FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY

# The review scenario: a question, a change, a review with two findings, then Fix these with one of them deselected.
REVIEW_OUT="$ROOT/work/dist/sim-runs/agent-chat-review-e2e"
review="$data/Documents/agent-chat-review-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$review"
xcrun simctl launch "$UDID" "$BUNDLE" -agent-chat-review-e2e >/dev/null
for _ in $(seq $MAX_POLLS); do
  [ -f "$review/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$review/DONE" ] || { echo "agent chat review e2e: DONE never appeared (crash/timeout)"; exit 1; }
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$REVIEW_OUT"; mkdir -p "$REVIEW_OUT"
cp -R "$review/." "$REVIEW_OUT/"

python3 -I - "$REVIEW_OUT" <<'PY' || status=$?
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "agent-chat-review-e2e.json")))
print(f'device={r["device"]} os={r["osVersion"]} backend requests={r["backendRequests"]} outcomes={r["outcomes"]}')
print("fix prompt:", (r.get("fixPrompt") or "-").replace("\n", " | "))
if r["pass"]:
    print("AGENT CHAT REVIEW E2E PASS")
else:
    print("AGENT CHAT REVIEW E2E FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY

# The OpenAI provider pass.
provider_pass openai || status=$?
exit $status
