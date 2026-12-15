# Guest tests — agent writes and runs Swift Testing tests

Status: draft, 2026-12-12. Spike first. The feature is built only on a spike GO.

## Why

The agent checks its work with `run`. That gives it screenshots, UI steps, the crash report, print output and Logger entries. None of those can check logic: a wrong total, an off-by-one in date math, a broken parser. Tests can. Guest log capture already ships, so the roadmap's "capture os_log" item is done. This spec covers the remaining half.

## Phase 0 — feasibility spike (GO/NO-GO)

The spike answers these questions in order and stops at the first hard NO. Each answer is recorded in `docs/history/SPIKE-guest-tests.md`.

1. **SDK.** Does Apple's Xcode .xip, which `SDKFetcher` already range-fetches on device, contain Testing (and XCTest) for iphoneos? Xcode keeps them in `iPhoneOS.platform/Developer/Library/Frameworks` and `usr/lib`, outside the SDK. Measure what the extra download costs in MB.
2. **Macros.** Does the `TestingMacros` plugin expand `@Test`, `@Suite` and `#expect` in-process on device, the same way the shipped plugins (Observation, Previews) do?
3. **Compile and link.** Does a guest module containing `import Testing` plus app code compile with the on-device toolchain, and link against Testing.framework?
4. **Run in LiveProcess.** Swift Testing has an XCTest-free entry point (the ABI entry point, `swt_abiv0_getEntryPoint`, or `__swiftPMEntryPoint`). Called inside the guest, can it run the tests and emit the JSON event stream to a file in the capture dir? Testing.framework has to be signed and loaded the way other guest frameworks are.

The spike also prototypes the build mode chosen below, so that GO reflects the real build path. Questions 1–3 are proven on the Mac and simulator. Question 4 is proven in the simulator e2e, and its device check joins `work/dist/s15-retest.md`, per batch device testing. The device check is a known open risk at GO.

- **GO** means 1–4 pass, the test build adds at most 1.5× the time of a warm app build, and the SDK download grows by at most 60 MB.
- **NO-GO** means a written report of where it broke and what an alternative would cost. XCTest is a possible fallback, but it ships no assertion macros, so it is weaker for an agent.

## Phase 1 — feature (only after GO)

**Where tests live.** Tests go in a `Tests/` folder in the project, as plain `.swift` files using `import Testing`. A test build compiles them **into the app module**, so tests reach internal types without `@testable`. Normal runs, exports and Share Source zips leave `Tests/` out of the build. Share Source zips and project import keep the files.

**`test` tool.** A new agent tool, `test(filter?: String)`.
- It does a test build, then launches the guest in test mode. The test build generates the guest's `main`. When the bootstrap sets the `OSW_TEST_EVENTS` env var (a launch flag in the P-11 style), that `main` calls the Swift Testing entry point. Otherwise it runs the app's entry point, which the build renames.
- It collects the event stream and returns a compact text block: passed and failed counts, then each failure with its test name, `file:line`, and the expectation text including the captured values.
- The output is capped at 40 failures and 4 KB, the same budget as the log tail.
- Crashes and hangs during tests reuse the existing crash capture and time budget. The budget is 30 s, and a timeout is reported as a failure that names the running test.

**Agent guidance.** `AgentPrompt` gets a short section on when to test: write tests for logic (models, parsing, calculations), skip them for pure layout, and run `test` before telling the user that logic works. `edit_file` and `write_file` already cover `Tests/`.

**User-visible.** The chat feed shows the `test` call as a card with pass/fail counts, styled like the run card. No standalone test UI.

**Eval.** Add two prompts to the end of `EvalPrompts.swift`, both heavy on logic (a tip splitter with rounding rules, a recurring-date calculator). Score whether the agent writes tests and whether the final app is correct.

## Out of scope

UI tests (XCUITest), code coverage, test UI outside the chat, XCTest-style tests (unless the spike falls back to XCTest), `#Preview` rendering, log polish.

## Risks

- Testing.framework is very likely outside the SDK subtree that `SDKFetcher` fetches today. That means more ranged entries, and possibly a version skew against the Swift toolchain we ship.
- The entry point is SPI/ABI and changes between Swift releases. Pin it to the toolchain version and fail closed with a clear "tests unavailable" message.
- If tests in the app module touch UIKit or SwiftUI state, they may need the main actor. Swift Testing handles `@MainActor` tests, which the spike should confirm.
