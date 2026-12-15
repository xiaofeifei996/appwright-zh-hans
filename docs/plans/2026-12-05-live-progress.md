# Plan: live progress, direction B (rich feed)

Spec: `docs/specs/2026-12-05-live-progress.md`. Logic goes in `host/EditRunKit/Sources/EditRunKit/Agent`, with tests in `host/EditRunKit/Tests/EditRunKitTests/Agent`. Unit verification for every logic step is `cd host/EditRunKit && swift test --filter '<Suite>'`. Run the full `swift test`, the Xcode build and both sim scripts once, at the merge gate.

## Facts the plan relies on
- **Log entries are not in agent.json.** `AgentLogEntry` (AgentRunner.swift:4) uses synthesized Codable and is saved in thread.json through `AgentRequestSummary.log` (AgentThread.swift:16). `AgentRunRecord` (agent.json) holds only counters. See ambiguity 1.
- **There is no edit tool.** Only `write_file(name, contents)` exists (AgentTools.swift:62), along with `.writeAsset`.
- **Partial tool input is never surfaced.** `ClaudeStreamAccumulator.blockDelta` (:96) appends `partial_json` but emits nothing. Deltas reach the UI along this path: `AgentRunner.onDelta` (:240, :504) → `AgentChatSession.receive` (host/Sources/Agent/AgentChatSession.swift:522) → `AgentStreamText`.
- **Clocks are injected as closures** (`clock: () -> Date`, as in `AgentRunner` and `ActivityUpdateCoalescer`). The plan follows that pattern.
- **The e2e is `-agent-e2e`** (host/Sources/AgentE2E.swift) running on `ScriptedBackend`, which today emits only `.text` deltas (ScriptedBackend.swift:43).

## Steps
**1. Line-diff counter.** New: `LineDiff.swift` with `struct LineChange { added, removed, hunk: [DiffLine] }`, `enum DiffLine { context, added, removed }(String)`, and `static func LineDiff.compute(old: String?, new: String, hunkCap: 12, lineCap: 5_000) -> LineChange`.
- Split on `\n` after normalizing `\r\n`.
- Myers or LCS runs over the lines between the common prefix and suffix.
- Above `lineCap` lines, fall back to a multiset count with an empty hunk.
- Failing tests in `LineDiffTests`: new file (old nil means all added), edit, empty→empty, CRLF vs LF counts as no change, trailing newline, a large file capped quickly, and the hunk capped at 12 lines.

**2. Build error extraction.** New: `struct AgentBuildError: Codable, Equatable, Sendable { file, line, column, message }`, plus `static func AgentBuildError.first(_ diags: [Diagnostic], limit: 3)`.
- Errors only, warnings dropped, kept in source order. `file` is the display name (last path component of the snapshot path).
- Failing tests in `AgentBuildErrorTests`: feed the real compiler log fixture through `DiagnosticsParser.parse`. Assert ≤3 errors, file:line:col preserved, warnings dropped, and an empty result for a failure with no diagnostics (link error).

**3. agent.json optional keys (thread log).**
- Change `Kind.fileWritten(name:bytes:linesAdded: Int? = nil, linesRemoved: Int? = nil)` and do the same for `.assetWritten` when the contents are text.
- Change `.build(succeeded:errorCount:errors: [AgentBuildError]? = nil)`.
- Synthesized enum Codable uses `decodeIfPresent` for optional associated values. Test that rather than assume it.
- Update the pattern matches in AgentRunner, AgentRunFiles (:46–49), AgentActivityMapping, AgentLogPresentation, AgentThreadTail, AgentE2E, AgentChatDemo and AgentChatSession.
- Failing tests in `AgentThreadCodecTests` / a new `AgentLogEntryCodingTests`:
  - a round-trip keeps the counts and errors;
  - a checked-in fixture of an old thread.json (no new keys) decodes with nil values;
  - `AgentRunRecordTests` stays green, with no schema bump.

**4. Executor carries the diff and errors.**
- `ProjectToolExecutor.write` (:106) reads the old contents before writing and computes `LineDiff`.
- Change `Effect.wroteFile(name, bytes, change: LineChange)`. Change the build effect to carry `AgentBuildError.first(diags)`.
- `AgentRunner.record` maps these onto the log kinds from step 3. Keep the hunk only in the runner's in-memory map `hunks: [entryID: [DiffLine]]` (`@ObservationIgnored` is not acceptable here because the UI reads it, so plain observed). The hunk is never persisted; see ambiguity 3.
- Failing test in `ProjectToolExecutorTests`: write over an existing file and check that the effect has the right +/−; a failed build effect has ≤3 errors. `AgentRunnerTests` with a scripted backend: the log entry carries the counts.

**5. Failed→fixed folding.** New: `AgentBuildFold.swift` with `static func resolvedFailures(in log: [AgentLogEntry]) -> Set<Int>`, the IDs of failed builds followed by a successful build in the same request's log. It is a pure function. `AgentLogPresentation` gets `.buildFailed(errors, isFixed)`.
- Failing tests in `AgentBuildFoldTests`: fail→pass folds; fail→fail→pass folds both; a trailing fail stays unfolded; pass→fail does not fold; a fold never reaches across requests (each summary's log is folded on its own).

**6. Partial tool-input stream event.**
- (a) New `AgentDelta.toolInput(ToolInputPreview)` with `struct ToolInputPreview { index, tool, name: String?, tailLines: [String] (≤4), lineCount: Int, isFinal }`.
- (b) New `PartialToolInputScanner` (pure). It takes the accumulated `partial_json` string. It extracts the `"name"` string value once that value is complete, and the `"contents"` value so far:
  - it unescapes `\n \t \" \\ \uXXXX` and surrogate pairs;
  - it drops a trailing incomplete escape (a lone `\`, or `\u12`);
  - it tolerates keys in either order and whitespace.

  It never calls JSONSerialization on a partial buffer. For speed it scans only from the `"contents":"` offset and keeps a resumable cursor (`struct ScanState`), so each delta costs O(delta), not O(file).
- (c) New `ToolInputThrottle` (struct; `interval: 0.1`, `now: () -> Date`). `offer(preview) -> ToolInputPreview?` emits the first preview, then at most one per interval, and always emits on `content_block_stop` (`isFinal`).
- (d) `ClaudeStreamAccumulator` takes `throttle` at init. In `blockDelta`, for `.toolUse` with a name in `ToolInputPreview.streamedTools = ["write_file"]`, it scans and emits through the throttle. It handles `content_block_stop` to flush. This runs on the backend's task before the `AsyncStream` hop, so the main actor sees ≤10 events/s.
- (e) Nothing is persisted. `AgentStreamText`/session state holds the preview in memory only. No log entry, no checkpoint, no thread field.

Failing tests:
- `PartialToolInputScannerTests`: split at every byte offset of a fixture whose name and contents include an escaped quote, `\n`, an emoji `\ud83d\ude00` and CRLF. Each prefix yields a valid prefix of the final tail, and the final result equals the decoded contents.
- `ToolInputThrottleTests`: a fake clock, 50 offers 10 ms apart, emit ≤6 times, with the final always emitted.
- `ClaudeStreamAccumulatorTests`: an SSE fixture with `input_json_delta` chunks emits `.toolInput` with the name and tail, and the `AgentTurn` is unchanged.
- An `AgentThreadCodec` test showing a thread saved after previews has no preview data.

**7. Session and observable state for the live card.**
- Extend `AgentStreamText`, or add `AgentLiveWrite` (EditRunKit, Equatable): `applying(.toolInput)` sets `liveWrite: ToolInputPreview?`. `.toolStart`, `.reset` and a new turn clear it. The runner clears it when a `.fileWritten` with the same name lands (session `logChanged`).
- Show live +/− only as `lineCount` with a "+N" ticker. Don't diff against the old file mid-stream; see ambiguity 4.
- Failing tests in `AgentStreamTextTests`: a preview sets it; a toolStart for another block, a reset, or a turn change clears it; text deltas don't clear it.

**8. Header ticker (UI).**
- `AgentRequestHeader` (AgentChatHistory.swift:161): for the live request only, show "Turn N · m:ss · $0.06". Turn is `runner.turns`, elapsed is `clock() − startedAt` inside `TimelineView(.periodic(from:.now, by: 1))`, and cost is `runner.costUSD`.
- Port `LiveDirectionBHeader`'s `ViewThatFits` stacking, monospaced digits and `.numericText()` (opacity under Reduce Motion). Finished requests keep their current header.
- Extract the elapsed format as `AgentFormat.elapsed(_:)` with a unit test (59 s, 1:02, 1:00:05).

**9. Card UI ported from the demo.** New `host/Sources/UI/AgentFileCard.swift`, built from `LiveFileCard`, `LiveChangeBar` and `LiveMiniDiff`, reading `AgentLogPresentation` rows rather than demo types.
- Collapsed: name, +/−, five-block bar, size. Tap expands to the ≤12-line hunk, with no syntax highlighting.
- New `AgentLiveWriteCard`: spinner, name, "+N lines", newest 4 lines with a caret. `AgentLiveRow` (AgentLogView.swift:84) picks the live card when `liveWrite != nil`; otherwise it keeps the current thinking row unchanged.
- New `AgentBuildFailedRow` (from `LiveFailedBuildRow`): first error inline in a red-tinted monospaced box, wrapping by character with no hyphenation (`.lineBreakStrategy([])`, allowing breaks at `:`). Folded state "Build failed → Fixed" expands to show the errors.
- Insert transition: move+fade, fade only under Reduce Motion. Add `reduceMotion`/`dynamicTypeSize` handling to `AgentLogView`, which has none today. Rows stack at AX sizes.
- Old entries with nil counts render today's plain row.

**10. `-ui-demo` scenes.**
- Add `agent-live-writing`, `agent-live-error` and `agent-live-fixed` to `UIDemo.Scene` (UIDemo.swift). Seed a real `AgentChat`/runner log plus a fixed `ToolInputPreview`, so the production views render.
- Delete nothing from the design branch; it is never merged. Copy only the view code from it.
- New `scripts/sim-live-progress-screens.sh`, modeled on `sim-agent-check-screens.sh`, takes each scene in light, dark and AX5 and writes `work/dist/screens/agent-live-*-{light,dark,ax5}.png`. Verify by screenshot.

**11. Scripted e2e.**
- `ScriptedBackend` gains `streamsToolInput: Bool` and an injected `chunkDelay`. For each scripted `write_file` it emits `toolStart`, then `.toolInput` previews in chunks.
- In `AgentE2E.swift`, `sampleLiveWrite()` at 50 ms (like `sampleCheckBanner`) records `sawLiveCard(name)` and writes a `shot-live-write` marker.
- At the end, for every `.fileWritten`, it asserts that `linesAdded`/`linesRemoved` equal `LineDiff` of the snapshot vs the final file. The result goes to `agent-e2e.json` as `liveProgress`.
- `scripts/sim-agent-e2e.sh` prints `live write: seen=… counts match=…` and exits non-zero on a mismatch.
- Unit test first: `ScriptedBackendTests` checks that previews are emitted when the flag is on.

**12. Review gate.** Use `review.concurrency` for steps 6–7 (streaming, the actor hop, the throttle) and `review` for the rest.

## Risks
- **Main-thread load.** Throttle and scan at the source (step 6d), so the main actor gets ≤10 small previews per second, never the raw buffer. Fixed tail size. Keep the preview `Equatable` so SwiftUI skips no-op updates.
- **SwiftUI diffing on long logs.** The rows `ForEach` must use stable `entry.id`. The fold set is computed once per log change in `AgentLogPresentation`, not per row. The live card and the ticker sit in their own subviews, so the 1 s tick and the 10 Hz preview don't invalidate the whole log. Check that by moving `TimelineView` into the header leaf.
- **Partial JSON.** The risks are escapes split across chunks, surrogate pairs, key order (`contents` before `name`), and the model emitting `name` after a long `contents`. Mitigations: a resumable scanner, the any-offset split fuzz test, and the card showing "Writing…" until the name arrives. Malformed input degrades to no preview and never throws into the turn.
- **Pattern-match churn.** Adding associated values breaks every `.fileWritten(let a, let b)`. The compiler finds them; they are listed in step 3.
- **LCS cost** on big files is bounded by `lineCap` and prefix/suffix trimming. The diff runs in the executor, off the main actor.

## Spec ambiguities and proposed resolutions
1. **"agent.json log entries."** Log entries live in thread.json (`AgentRequestSummary.log`). Put the optional keys on `AgentLogEntry` (thread.json) and leave `AgentRunRecord` untouched.
2. **"write_file or edit".** No edit tool exists. Stream `write_file` only, behind the `streamedTools` set, so a future edit tool joins it. Assets: counts yes for text, no streaming.
3. **Mini diff "of the first changes".** Hunks aren't in the persisted keys. Keep the hunk in memory for the live session only. Reopened threads show counts without a disclosure. The alternative is persisting a ≤12-line hunk as a fourth optional key; I'd ask Evan only if he wants diffs on old threads.
4. **Live +/− while streaming.** The spec shows only the name and newest lines. Show "+N lines" as a running count, and final +/− when the write lands. No mid-stream diff.
5. **"Same request" for the fold.** Fold within one request's log; a pass in the next request does not fold.
6. **Header cost "so far"** updates per finished turn. There's no mid-turn usage; accept that.
7. **"First 3 errors"** means errors only, warnings excluded.

## Orchestrator resolutions (2026-12-05)
- Ambiguities 1–7 are accepted as proposed. The log keys go on `AgentLogEntry` (thread.json); `write_file` is the only streamed tool; the hunk is kept in memory only; the live view shows a running "+N lines"; folding happens per request; cost updates per turn; only errors are kept.
- `ProjectToolExecutor.write` computes the diff off the main actor; confirm the executor's isolation before adding the work.
