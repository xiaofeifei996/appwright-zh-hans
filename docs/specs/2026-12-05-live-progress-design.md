# Live progress in the agent chat: design exploration

Two directions, built as throwaway `-ui-demo live-{a,b}[-writing|-error|-fixed]` scenes on seeded data (no runner).
`live-a` / `live-b` with no stage cycle through the three moments every 3 s, so you can watch the insertions.
Screens: `work/dist/screens/live-{A,B}-<stage>-{light,dark}.png`, plus `live-{A,B}-error-ax5.png`
(script: `scripts/sim-live-progress-screens.sh`).

## What the runner exposes today

| Data | Where | Live today? | Cost to show |
|---|---|---|---|
| Phase (thinking(turn), tool(name), building, runningApp, paused, asking) | `AgentRunner.phase`, observed | yes | free |
| Tool call start (name, target file) | `log` `.toolCall`, appended when the tool *runs*, after the turn has finished streaming | yes | free |
| Tool input as it streams (path, contents) | `ClaudeStreamAccumulator` builds `partial_json` but emits only `.toolStart(name)` | **no** | new delta + partial JSON scan |
| Write result (name, bytes) | `.fileWritten` / `.assetWritten` | yes | free |
| Old vs new content (line diff) | executor holds the old file and `ToolCall.writeFile` has the new one; `Effect.wroteFile` keeps only bytes | **no** | diff in the executor, carry +/− (and a few hunk lines) in the effect and log entry |
| Request-level diff | `AgentSnapshotStore` copies sources before each request | after the fact | cheap: diff snapshot vs current when a file lands |
| Build phases (frontend, link, package) | `AgentBuildAdapter.onPhase` gets the phase and drops it (`_ in`) | **no** | small: pass the phase through to the runner |
| Build errors | `.build(succeeded:errorCount:)` keeps the count; the diagnostics go only to the model | count only | carry the first few `Diagnostic`s on the log entry |
| Check runs (outcome, duration, final) | `.ranApp`, `AgentCheckTracker` (banner countdown) | yes | free |
| Questions | `.asking(batch)`, `.askedQuestions` | yes | free (already drawn as cards) |
| Usage and cost per turn | `.turnUsage` entries, `usage`, `costUSD` | per finished turn | free; nothing mid-turn |
| Elapsed time | `wallTimeSeconds` (computed, not observed) | no tick | free with a 1 s `TimelineView` |
| Turn count / cap | `turns`, `caps.maxTurns` | yes | free |
| Streamed text / thinking | `AgentStreamText` keeps text, flags thinking, **drops thinking text** on purpose | text only | free to keep a thinking summary; a product call, not plumbing |

The thread is Codable and saved, so anything added to a log entry needs `decodeIfPresent` (old threads have none).

## Direction A: stage tracker

Prompt → a folded "N steps" row (today's log, tap to expand) → a four-stage track
**Explore → Write → Build → Check**, with turn · elapsed · cost under it → one **Now** card: the streaming file with +/− and
its newest lines, the fix being reasoned out with the error collapsed to one line, or the check's countdown bar.
A failed build turns Build red ("1 error") and sends Write back to active ("Fixing"). AX sizes switch the track to a list.

- Good: glanceable from across the room; the request has a visible shape and an end. Least scrolling, quietest.
- Cost: stages are inferred (an agent can read after writing, build twice, skip Check on a refusal), so the track
  can look wrong or go backwards. "Plan" and "Understand" are not distinguishable from runner data, so it shows 4, not 5.
  It hides the log people already read, and it is a new visual idiom next to the finished requests above (which stay
  as logs). Two summaries of the same thing (track + Now card) on a small screen.

## Direction B: rich feed

Today's chronological log, with each row carrying more: file writes become cards with +/− and a five-block change bar;
the file streaming in shows a spinner, ticking counts and its newest 4 lines with a caret; a failed build shows its first
error inline in a red-tinted box, which folds to "Build failed · 1 error  Fixed" once a later build passes; the live tail
is the reasoning (3 lines, head-truncated) or the check with a countdown bar. Turn · elapsed · cost ride in the section
header ("Request 2 · Now        Turn 4 · 1:02 · $0.06"), stacked at AX sizes.

- Good: same idiom as today and as finished requests, so it is an upgrade, not a second UI. Every row is real data;
  nothing is inferred. Diffs and errors are where the user's eye already is. Scales to odd runs (asks, re-reads, docs).
- Cost: longer than A; on long requests the live tail is the only glanceable part. Without a stage summary there is no
  "how far along" signal (mitigated by the header line and, later, a phase pill on the live row).

Both: rows insert with move+fade (fade only under Reduce Motion), counts use `.numericText()`, A's active badge pulses
(off under Reduce Motion). Digits are monospaced; errors keep `file:line:col`. At AX5 the live tail fills the screen in
both (A's track becomes a list above it); a real build should break `file:line:col` at the colon, not hyphenate it.

## Recommendation

**B**, with one piece of A: the header line (turn · time · cost). B is honest about what the runner knows, fits the
chat's existing log style, and the file cards and inline errors are the parts that make it satisfying to watch. Revisit
A's track as the Live Activity / accessory summary, where a glance is all there is.

## Plumbing each needs (in order of value)

| Item | A | B | Size |
|---|---|---|---|
| +/− per write: line diff in `ProjectToolExecutor`, `Effect.wroteFile(name, bytes, added, removed, hunk)`, log entry field | ✓ | ✓ | S |
| First ≤3 diagnostics on `.build(succeeded:false)` log entry | ✓ (Now card) | ✓ (inline) | S |
| Elapsed tick: `TimelineView(.periodic(by: 1))` over `wallTimeSeconds` | ✓ | ✓ | XS |
| Streaming tool input: `AgentDelta.toolInput(index, partialJSON)`; host scans for `name` and the `contents` tail, unescapes, diffs against the old file (throttled ~10 Hz) | ✓ | ✓ | M |
| Build phase passthrough (frontend/link/package) for a "Compiling… Linking…" sub-status | optional | optional | XS |
| Stage inference from log + phase, with tests for loops (re-read, rebuild, refusal, ask) | ✓ | – | M |
| Keep a thinking summary in `AgentStreamText` | optional | optional | XS (product call) |

Without the streaming-input item both directions still work: the file card appears when the write lands (one turn
later than in the demo) with final counts. That is the cheap first slice: diff counts + diagnostics + elapsed tick.
