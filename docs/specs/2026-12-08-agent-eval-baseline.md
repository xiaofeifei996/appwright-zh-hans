# Agent eval baseline

## Goal
Measure how often the agent turns a prompt into an app that builds **and runs**, so later agent changes (edit_file, context trimming) can be compared against a number instead of a guess.

## Today
- `EvalRunner` runs 10 fixed prompts (`EvalPrompts.swift`) in fresh projects on the device. It is started from Settings → Developer Tools → Run Eval.
- It passes no `runApp`, so the agent can't run the app and the final launch check never happens.
- `EvalResult` records only compiled / build attempts / turns / usage / cost / seconds. A clean build that crashes at launch counts as a pass.
- It has never been run (docs/history/RESULTS.md:682).

## Changes
1. **Run like a real chat.** EvalRunner passes `runApp` (`AgentKit.appRunner`). The agent gets the same tools as a user chat, including `run`, and its existing final check runs.
2. **Launch outcome per run.** `EvalResult` gains:
   - `launch`: running / crashed / launchFailed / hung / unavailable, taken from the final `AgentAppRunReport`;
   - `runCount`;
   - `screenshot`: the final screenshot's file in the run folder.
   - A run **passes** when it compiled and the final check reports running with no crash or hang.
3. **Repetitions and model.** The eval screen gets:
   - a repetition count (1–3, default 3);
   - a model picker (default: the chat's model);
   - a budget cap in USD (default $25). The eval stops before starting a run once spent ≥ cap, and records the remaining runs as skipped.
4. **Summary.** Adds pass rate, launch rate and crash count, and per-prompt pass counts across repetitions (e.g. "Tic-tac-toe 2/3").
5. **Export.** An "Export Results" button shares a zip with `eval.json`, each run's final screenshot and `agent.json`. Evan sends it to me through Leo Chat, and I judge the screenshots against the prompts and write the baseline into docs/history/RESULTS.md.
   - No model-based screenshot judge in v1. It adds cost and its own error rate; a human/orchestrator pass over 30 screenshots is enough for a baseline.
6. **Live view.** The eval screen shows the current prompt and repetition, the running cost against the cap, and Stop.

## Non-goals
- No simulator eval: the simulator has only a stub guest runtime, so launch checks need the device.
- No new prompts. Keep the 10 so results stay comparable.

## Cost
- Estimate for 10 prompts × 3 repetitions on Opus: about $10–25.
- The estimate comes from 3 small Sonnet apps at $0.03–0.11 each, the app's Opus rate (2× Sonnet), and larger eval apps plus runs and screenshots.
- The budget cap enforces the limit.
- Evan starts the run on his device with his key, after approving the cost.

## Testing
- Unit tests: pass/fail classification from a report, summary aggregation with repetitions and skips, the budget cap stopping before a run, the export zip contents.
- A sim scenario with stub model and stub runner covers the eval screen states (running, stopped by cap, finished, export). Screenshots in light, dark and AX5.
