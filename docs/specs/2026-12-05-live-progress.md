# Richer live progress in the agent chat (direction B: rich feed)

Owner: Evan. Created 2026-12-05. Evan picked direction B from the design exploration. Background and the data inventory are in `docs/specs/2026-12-05-live-progress-design.md`. The reference demo code is on branch `leo/live-progress-design-86b6` (scenes `-ui-demo live-b`).

## Goal
While the agent works, the chat log shows what it is doing in real terms (files changing, builds, errors being fixed) and stays calm, not noisy.

## Design
1. **File write and edit rows become cards.**
   - Each card shows the file name, +/− line counts, a small change bar and the size. Tapping it expands to a mini diff of the first changes, capped at 12 lines.
   - The counts are computed from the old and new content when the write lands. This is pure logic in EditRunKit.
2. **Live write streaming.**
   - While a `write_file` or edit tool input is still streaming, the in-progress card shows the file name and its newest few lines, so it grows as the agent types.
   - This needs a new stream event carrying the partial tool input for file writes. It is throttled to at most about 10 updates/s, and nothing about it is persisted.
3. **Builds.**
   - A failed build row shows its first error inline (file:line and message, monospaced) and keeps the first 3 errors in the log.
   - When a later build in the same request passes, the failed row folds to "Build failed → Fixed", which expands to show the errors.
4. **Header.** The live request's section header shows the turn, elapsed time (ticking each second) and cost so far. Finished requests keep their current header.
5. **Unchanged:**
   - the thinking/summary live row (spinner and streamed text);
   - the question cards;
   - the check banner.
   Insertions animate subtly, and Reduce Motion is respected. At AX sizes, rows stack and monospaced error text wraps without hyphenation.
6. **Records.** agent.json log entries gain `linesAdded` and `linesRemoved` for writes and `errors` (the first 3) for failed builds. These keys are optional, so old files decode.

## Out of scope
- The lock screen and Live Activity changes (direction A's stage row is noted as a follow-up).
- Full build logs.
- Syntax highlighting in diffs.

## Verification
- **Unit tests:**
  - line-diff counts, covering new file, edit, empty, CRLF and a large file capped;
  - error extraction from build output;
  - the failed → fixed folding rule;
  - throttling of partial-write events, using an injected clock;
  - agent.json round-trip, and old files decoding.
- **Simulator:** `-ui-demo` scenes for writing, error and fixed in light, dark and AX5. The scripted agent e2e asserts that the live card appears during a write and that the counts in the final log match the files.
- **Device (Evan):** watch a real request and judge it.
