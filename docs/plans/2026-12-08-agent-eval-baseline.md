# Plan: agent eval baseline

Spec: `docs/specs/2026-12-08-agent-eval-baseline.md`. Unit tests use Swift Testing in `host/EditRunKit/Tests/EditRunKitTests/Agent/`. Unit verify: `cd host/EditRunKit && swift test --filter <Suite>`. Wrap a run in `heavy` only if it goes past ~2 min.

## Facts from the code that shape the plan
- **No final screenshot today.** The final check (`AgentRunner.swift:688`) sends `AgentAppRunRequest(seconds:isFinal:true)` with `screenshot: false`. When the agent's own last run was healthy (`case .running?`, line 366), no final check runs at all.
- **No `hung` outcome.** `AgentAppRunOutcome` has running, crashed, launchFailed, stoppedByUser and unavailable. Hang data is only in `report.diagnostics?.longestHang`.
- **Last report is readable.** `AgentRunner.lastRunReport` is internal and in the same module as `EvalRunner`, so the eval can read it.
- **Screenshots need a folder before the run.** `AgentAppCheckRunner` writes shots into the `runFolder()` closure (host `AgentAppCheckRunner.swift:171`). `EvalRecorder` only creates the run folder after the run (`recordRun`), so it has to exist earlier.
- **Zipping lives in the host.** `RunsExporter.zip(_:)` is host-only and uses NSFileCoordinator `.forUploading`.

## Steps

**1. Launch classification (pure).** New `EvalLaunch.swift` in EditRunKit/Agent.
- `enum EvalLaunch: String, Codable { running, crashed, launchFailed, hung, unavailable }`
- `static func classify(_ report: AgentAppRunReport?, hangThresholdMs: Int) -> EvalLaunch`: nil or unavailable gives unavailable; a running report whose `longestHang.ms` is at or over the threshold gives hung; stoppedByUser gives unavailable (see Q2).
- `EvalResult.passed` = compiled && launch == .running.
- Failing test first: `EvalLaunchTests`, covering crashed, a running report with a long hang (hung), a short hang (running), nil (unavailable), and a pass that needs both compiled and running.
- Verify: `swift test --filter EvalLaunchTests`

**2. EvalResult and record schema.** Edit `EvalSummary.swift` and `EvalRecord.swift`.
- `EvalResult` gains `promptIndex`, `repetition`, `launch: EvalLaunch`, `runCount`, `screenshot: String?` (path relative to `runs/`) and `skipped: Bool`. A static `.skipped(promptIndex:repetition:prompt:)` builds a skipped result.
- `EvalRecord.currentSchema = 2`, plus `repetitions`, `budgetUSD` and a new status `stoppedByBudget = "stopped_by_budget"`.
- No migration: no v1 file exists, because the eval has never run.
- Failing test: an `EvalRecordTests` round-trip that includes the new fields and a skipped result.

**3. Summary aggregation.** Edit `EvalSummary.make`.
- Adds `passCount`, `passRate`, `launchRate` (running ÷ compiled, see Q4), `crashCount`, `skippedCount` and `perPrompt: [PromptTally(promptIndex, passed, ran)]`.
- Skipped runs are left out of every rate and mean.
- `EvalPresentation.tally(_:)` returns text like "Tic-tac-toe 2/3".
- Failing tests: 2 prompts × 3 reps with mixed outcomes plus one skip. Check the rates, the per-prompt tallies, and that the skip is excluded.

**4. EvalRunner: run like a chat, with repetitions and a budget cap.** Edit `EvalRunner.swift`.
- New init parameters: `repetitions: Int` (clamped to 1–3), `budgetUSD: Double` and `makeRunApp: @MainActor (any AgentBuilding, @escaping @MainActor () -> URL?) -> AgentRunHandler?`, the same shape as `AgentKit.makeAppRunner`.
- New `prepareRun: @MainActor (Int, Project) -> URL?`, which creates the run folder before the run so screenshots land in it. `onRunFinished` stays.
- Order is repetition-major (all 10 prompts, then repeat), so a budget stop still covers every prompt (Q1). `State.running(index:)` becomes `running(prompt:repetition:)`. `Ending` gains `.stoppedByBudget`.
- Before each run: if the sum of `costUSD` is at least the budget, append skipped results for every remaining (prompt, repetition) pair and end with `.stoppedByBudget`.
- `runApp` is wrapped so `isFinal` requests also set `screenshot: true` (Q3).
- After the run, read `runner.lastRunReport` and `runner.runs`. Classify with step 1. `screenshot` is the last element of `shot`/`shots`, as a `runFolder/file` path.
- Expose `spentUSD` and `budgetUSD` so the view can show them.
- Failing tests in `EvalRunnerTests`, each using a stub `AgentRunHandler` that returns scripted reports:
  - (a) the final check gets `screenshot: true`;
  - (b) a crash report records `launch: .crashed` and the run does not pass;
  - (c) 2 prompts × 2 reps run 4 times in repetition-major order;
  - (d) a backend whose usage costs at least the cap after run 1 skips the rest and ends `.stoppedByBudget`;
  - (e) the screenshot path is relative to the run folder.
- Keep the existing tests green, updating the call sites.
- Verify: `swift test --filter EvalRunnerTests`

**5. Export staging (pure-ish, tested in EditRunKit).** New `EvalExport.swift`.
- `static func stage(record: EvalRecord, evalFolder: URL, runsRoot: URL, into staging: URL) throws`.
- It copies `eval.json`, then for each non-skipped result copies `<runFolder>/agent.json` and the screenshot to `runs/<runFolder>/…`.
- Missing files are skipped, not thrown.
- Paths are validated as plain components under `runsRoot`, so a crafted path can't escape it.
- Failing test: `EvalExportTests` with a temp-dir fixture holding 2 runs, one without a shot and one skipped. Check the staged tree's exact file list, and that a `..` path is rejected.

**6. Host wiring.** Edit `host/Sources/Agent/EvalRecorder.swift`, `host/Sources/RunsExporter.swift` and `AgentKit.swift`.
- `EvalRecorder.prepareRun` creates the folder.
- `recordRun` writes into the prepared folder.
- `EvalRecorder.export()` stages through `EvalExport` and zips with a shared helper pulled out of `RunsExporter.zip` (made `static`) into `eval-<stamp>.zip`.
- In `AgentEvalView.start`, pass `kit.makeAppRunner` (nil-safe).
- No TDD: this is glue. Verify: the host builds (the step 7 script builds it).

**7. Eval screen.** Edit `host/Sources/UI/AgentEvalView.swift`.
- **Intro:** a repetitions Stepper (1–3, default 3), a model Picker over `ClaudeModel.allCases` (default `env.agentSettings.model`), and a budget TextField in USD (default 25, must be > 0). The estimate and alert use `prompts.count × reps` and the picked model.
- **Header:** "Prompt 4 of 10 · Rep 2 of 3", "$7.12 of $25" with the bar tinted orange at ≥80% of the budget, and Stop. Finished states gain "Stopped at budget".
- **Summary:** Pass rate, Launch rate and Crashes rows, plus a per-prompt "n/3" list.
- **Results:** rows are grouped by prompt with a launch badge: Running, Crashed, Hung, Didn't launch, Not run.
- **Toolbar:** "Export Results" on finish, which opens a ShareLink or activity sheet with the zip. Errors show in the summary footer.
- Also drop the footer text "Nothing is launched".
- TDD exception (UI styling). Verify with screenshots.

**8. Demo scenes and script.** Edit `UIDemo.swift`, `AgentDemo.swift`, `AgentKit` demo factory, and add `scripts/sim-agent-eval-screens.sh`.
- Add a stub `makeAppRunner` that returns scripted reports cycling running, crashed, hung, with a bundled fixture shot.
- Use stub backends with fixed usage so the budget trips at a known run.
- Add scenes `agent-eval-capped` and `agent-eval-export`, the latter auto-opening the share sheet after finish. Add both to `isEval` and the line-617 list.
- Copy the script from the closest existing `sim-*-screens.sh` (light, dark, AX5), and clean up the simulators it boots.

**9. Integration gate.** Run the full EditRunKit suite (`heavy swift test` in the background) and the step 8 script. Inspect every screenshot against the HIG before posting. Then the review dispatch.

## Screenshot scenes
Each scene is captured in light, dark and AX5:

| Scene | Shows |
|---|---|
| `agent-eval` | Intro with reps, model, budget, estimate |
| `agent-eval-running` | Header with prompt and rep, cost vs cap, Stop, mixed launch badges |
| `agent-eval-capped` | "Stopped at budget", skipped rows, partial summary |
| `agent-eval-summary` | Pass, launch, crash metrics and per-prompt n/3 tallies |
| `agent-eval-export` | Share sheet with the zip |

## Risks
- **Screenshot coverage.** If the agent's own healthy run ends the request, no final check runs and its run may have no shot. Without Q3 option (b), many results will have `screenshot: nil`.
- **Final check now carries a screenshot.** Changing it inside the eval wrapper only is safe. Changing `AgentRunner` itself would alter user chats, which is out of scope.
- **Run-folder timing.** `AgentRunFiles.folderName(startedAt:)` currently uses the end time. Moving it to the start time changes the folder name; nothing depends on that.
- **Long device session.** 30 runs with launches, plus `isIdleTimerDisabled`, can be cut short by thermal throttling or the OS killing the app. `eval.json` is rewritten per run, but there is no resume.
- **Unpriced runs.** A run with `costUSD == nil` doesn't count toward the cap. The picker offers only priced models; assert that in a test.
- **Cap overshoot.** The check runs before each run, so one run can overshoot the cap by its own cost. The UI copy should say so.

## Open questions (spec didn't settle)
1. **Run order:** repetition-major (recommended, a budget stop leaves even coverage) or prompt-major?
2. **`stoppedByUser`:** Stop in the eval only stops the eval, not the app. Map it to unavailable (recommended) or add a sixth value?
3. **Screenshot when no final check ran:** (a) accept nil, or (b) after the agent finishes, do one eval-only capture run (`isFinal: false, screenshot: true`, no API cost) whenever the last report has no shot. Recommend (b). In both cases the launch classification stays the agent's last report.
4. **Launch rate denominator:** running ÷ compiled (recommended) or ÷ all non-skipped runs?
5. **Hung threshold:** use the agent-facing hang threshold if one exists, otherwise propose ≥2000 ms on the main thread.
6. **Budget field:** free-form USD, or fixed choices ($10 / $25 / $50)? A fixed set is simpler and AX5-safe.

## Resolved (orchestrator)
1. **Run order:** repetition-major.
2. **`stoppedByUser`:** maps to `unavailable`. No sixth value.
3. **Missing screenshot:** use option (b). After the agent finishes, if the last report has no shot, do one eval-only capture run (`isFinal: false, screenshot: true`). The launch classification still comes from the agent's last report.
4. **Launch rate:** running ÷ compiled.
5. **Hung threshold:** reuse the agent-facing hang threshold if one exists. Otherwise use ≥2000 ms on the main thread.
6. **Budget:** a fixed-choice picker, $10 / $25 / $50, default $25. The UI says one run can overshoot the cap.
