#!/usr/bin/env bash
# Stage 4 step 11 / Stage 5 step 8: ONE live agent run (optionally a follow-up request on the same chat) against the
# real Anthropic API on the simulator. This spends API credits.
# The app (Debug build, `-agent-live`) reads the key only from its environment; the key is never stored or written.
# Copies the app's outputs to work/dist/sim-runs/agent-live/, then fails with "KEY LEAK" if the key appears in
# that tree or anywhere in the app's data container. The key is never echoed and never put in a process argument.
#
# Exit codes: 0 smoke passed; 1 harness failure (no app, no DONE); 2 app setup failed; 3 KEY LEAK; 4 needs_key
# (the API rejected the key); 5 any other smoke failure. Pass criteria live in scripts/agent-live-verdict.py:
#   one request:  succeeded, cacheRead > 0, cost present, at least one launch recorded by the stub runtime.
#   with a follow-up: both requests succeed; request 2's first turn has cacheRead > 0 and cacheRead >= 50% of that
#   turn's total input; no HTTP 400; cost present; at least one launch recorded by the stub runtime. One line per
#   request plus a summary.
#
# usage: AGENT_API_KEY=... sim-agent-live.sh "<prompt>" ["<follow-up>"] [model-id | -agent-model <id>] [--record-sse]
#          [-agent-answers you-decide]
#   -agent-answers you-decide answers every question the agent asks with "You decide". The verdict then also
#   prints asked_before_write=yes/no (reported, not gated) and the cost.
#   The second positional argument is the follow-up unless it looks like a model id (claude-...).
#   e.g. AGENT_API_KEY="$ANTHROPIC_API_KEY" scripts/sim-agent-live.sh "a counter" "make the number bigger" claude-haiku-5-5
#   (Supply the key however you like, e.g. `AGENT_API_KEY="op://<vault>/<item>/<field>" op run -- scripts/sim-agent-live.sh ...`.)
# Expects the Debug app (with -agent-live support) installed on work/sim-udid; does not rebuild.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/agent-live"
DEFAULT_MODEL=claude-haiku-5-5
POLL_SECONDS=1
MAX_POLLS=1000

USAGE='usage: AGENT_API_KEY=... sim-agent-live.sh "<prompt>" ["<follow-up>"] [model-id | -agent-model <id>] [--record-sse] [-agent-answers you-decide]'
PROMPT=${1:-}
MODEL=$DEFAULT_MODEL
FOLLOWUP=()
RECORD=()
ANSWERS=()
shift || true
while [ $# -gt 0 ]; do
  case "$1" in
    --record-sse) RECORD=(-agent-record-sse) ;;
    -agent-model) [ $# -ge 2 ] || { echo "$USAGE" >&2; exit 64; }; MODEL=$2; shift ;;
    -agent-answers) [ $# -ge 2 ] && [ "$2" = you-decide ] || { echo "$USAGE" >&2; exit 64; }; ANSWERS=(-agent-answers you-decide); shift ;;
    claude-*) MODEL=$1 ;;
    *) [ ${#FOLLOWUP[@]} -eq 0 ] || { echo "$USAGE" >&2; exit 64; }; FOLLOWUP=(-agent-followup "$1") ;;
  esac
  shift
done

[ -n "$PROMPT" ] || { echo "$USAGE" >&2; exit 64; }
[ -n "${AGENT_API_KEY:-}" ] || { echo "AGENT_API_KEY is not set; refusing to run" >&2; exit 64; }
[ -f "$ROOT/work/sim-udid" ] || { echo "work/sim-udid missing: boot a simulator and install the Debug app first" >&2; exit 1; }
UDID=$(cat "$ROOT/work/sim-udid")

if ! data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data 2>/dev/null); then
  echo "$BUNDLE is not installed on $UDID; build and install the Debug app first (see sim-e2e.sh)" >&2
  exit 1
fi
live="$data/Documents/agent-live"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$live"

# simctl strips the SIMCTL_CHILD_ prefix, so the app sees AGENT_API_KEY. The key travels in the environment only.
SIMCTL_CHILD_AGENT_API_KEY="$AGENT_API_KEY" \
  xcrun simctl launch "$UDID" "$BUNDLE" -agent-live "$PROMPT" -agent-model "$MODEL" \
  ${FOLLOWUP[@]+"${FOLLOWUP[@]}"} ${RECORD[@]+"${RECORD[@]}"} ${ANSWERS[@]+"${ANSWERS[@]}"} >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$live/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$live/DONE" ] || { echo "agent live: DONE never appeared (crash/timeout)" >&2; exit 1; }
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true

rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$live/." "$OUT/"

# Leak check. The key is read from the environment by the helper, never passed as an argument (argv is visible
# to every process), and only matching paths are printed.
leaks=$(python3 -I - "$OUT" "$data" <<'PY'
import os, sys
key = os.environ["AGENT_API_KEY"].encode()
overlap = len(key) - 1
CHUNK = 1 << 20

def contains_key(path):
    tail = b""
    with open(path, "rb") as f:
        while chunk := f.read(CHUNK):
            window = tail + chunk
            if key in window:
                return True
            tail = window[-overlap:] if overlap else b""
    return False

for root in sys.argv[1:]:
    for dirpath, _, names in os.walk(root):
        for name in names:
            path = os.path.join(dirpath, name)
            if os.path.islink(path):
                continue
            try:
                if contains_key(path):
                    print(path)
            except OSError:
                pass
PY
)
if [ -n "$leaks" ]; then
  echo "KEY LEAK: the API key appears in:" >&2
  echo "$leaks" >&2
  exit 3
fi
echo "no key leak found"

set +e
python3 -I "$ROOT/scripts/agent-live-verdict.py" "$OUT"
exit $?
