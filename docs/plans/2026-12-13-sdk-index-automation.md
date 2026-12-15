# Plan: SDK index automation

Spec: `docs/specs/2026-12-13-sdk-index-automation.md` (the source of truth if this plan disagrees).

Phase 0 (auth spike) runs separately. This plan treats it as one interface: **`scripts/sdk-index/with-apple-cookie <cmd…>`**.
- It runs under `op run` and execs `<cmd>` with `APPLE_DOWNLOAD_COOKIE` (a `Cookie:` header value for `download.developer.apple.com`) in its environment.
- Nothing below reads the cookie from argv, prints it or writes it to disk.
- Tests set `APPLE_DOWNLOAD_COOKIE` directly.
- Phase 1 does not depend on Phase 0.

All Python runs as `python3 -I`. Unit suite: `python3 -I -m unittest discover -s scripts/sdk-index` (no network, stays fast).

Review bar: fix P0/P1 and anything a real run can hit. Steps 1, 8 and 10 also get a `review.security` round (cookie, token, runner trust).

## Phase 1: builder (unblocks guest-tests Step 1a)

**1. `HTTPRangeReader`** (new `scripts/sdk-index/http_range.py`; the `RangeReader` protocol in `xip_format.py` is unchanged)
- Requests:
  - `HTTPRangeReader(url, cookie_env="APPLE_DOWNLOAD_COOKIE", opener=None)`.
  - `read_range` sends `Range: bytes=a-b` and needs a 206 whose `Content-Range` matches the request and whose body has the exact length.
  - `total_size` comes from the first response's `/total`.
- Connections:
  - One keep-alive `http.client` connection per thread (`build_index` reads from a thread pool).
  - Follows up to 5 redirects.
  - Sends the cookie only to the host it was issued for, like the app's `CookieScope`.
- Errors:
  - Retries a 5xx or a reset 3 times, with fixed backoff from an injected `sleep`.
  - 401/403 raise `AuthError`.
  - A 200, a mismatched range or a short body raises `X.FormatError`.
- `build_sdk_index.py --xip` accepts an http(s) URL as well as a path.
- Failing tests in `test_http_range.py`, run against `range_server.make_handler` on a `ThreadingHTTPServer` (port 0, in a thread) serving a temp file from `xip_synth.sample_xip()`:
  - The bytes match the file for a read at the start, at a chunk boundary and at the end; `total_size` is right.
  - The server counts the request in `with_cookie`, and the cookie value appears in no log line or exception text.
  - `build_index` over `HTTPRangeReader` gives the same canonical bytes as over `LocalFile`.
  - A redirect from `127.0.0.1` to `localhost` reaches the second host with no cookie.
  - A small fault handler in the test checks: 500 then 206 means one retry; a 200 for a Range request raises; a truncated body raises.
- Verify: `python3 -I -m unittest scripts/sdk-index/test_http_range.py`.

**2. Entry set from the previous index** (`build_sdk_index.py`)
- Split `build_index` into two functions so one scan serves both components:
  - `scan_xip(reader, workers, log) -> Scan`: xar, chunk table, entries, carriers, prefix, version, build.
  - `build_component(scan, reader, url, plan, expected) -> (index, Report)`.
- `plan` comes from `walk_slice` (as today) or from new `plan_from_index(prev)`: the files, dirs and symlinks the previous index lists.
- Slice mode stays strict: it compares bytes with the slice and raises on a missing file.
- Index mode has no reference bytes, so it reports instead of raising:
  - `Report.missing`: files not in the new archive. The file is left out; its dirs stay.
  - `Report.changed`: files whose sha256 differs from the previous index.
- CLI: `--slice-dir` XOR `--from-index <json>`; `--report <json>` writes paths only, never content.
- Failing tests in `test_build_sdk_index.py`:
  - Build from the slice → A; `--from-index A` on the same synthetic xip reproduces A byte for byte.
  - Dropping one file from the xip gives `missing == [that path]` and still a valid index.
  - Changing one file gives `changed == [that path]`.

**3. `--component sdk|testing`** (new `scripts/sdk-index/components.py`; `build_sdk_index.py`; `docs/sdk-index-format.md`)
- `components.py` holds the testing globs from `SETS["testing"]` in `testing-xip-cost.py` (on `spike/guest-tests`), plus `glob_match`:
  - the Testing.framework binary, Info.plist, `arm64-apple-ios` swiftmodule and swiftcrossimport;
  - `_Testing_*.framework/**`;
  - `usr/lib/lib_TestingInterop.dylib`.
- How the testing index is built:
  - Its prefix is the Developer root, `dirname(dirname(sdkPrefix))` = `…/iPhoneOS.platform/Developer`, written to `sdkPrefix`.
  - Its entry set comes from the archive through the globs, so it needs no slice and no previous index.
  - Matched archive symlinks become file entries with `src`, as `make-sdk-slice.py` does. Dirs are the files' parents. Hardlinks use the carrier rule.
- Format stays 1 with no new key, so the SDK index bytes don't change; the pin tells the two files apart.
- Output names: `iphoneos-<ver>.json` and `iphoneos-<ver>-testing.json`.
- Failing tests:
  - `xip_synth.sample_entries()` gains a Testing.framework tree, `_Testing_Foundation.framework`, `lib_TestingInterop.dylib`, one hardlink and one symlink.
  - The testing build gives the expected paths, a Developer-rooted prefix, `src` only where expected, and full chunk coverage.
  - The SDK build of the extended synthetic xip is unchanged.
  - Swift `SDKIndexTests`: the output of `make_fixture.py --component testing` loads and validates with the existing validator. Installing it is Step 1a.
- Verify: unit suite, then `swift test --package-path host/EditRunKit --filter SDKIndex`.

**4. 27.2 regression and the 27.2 Testing index** (new `test_regression_272.py` and `iphoneos-27.2-testing.json`)
- The test is skipped unless `SDK_INDEX_XIP` is set (a path, or a URL plus the cookie env). It does one scan and two builds:
  - **SDK:** `--from-index iphoneos-27.2.json`, using the committed `xip.url`, must equal the committed file byte for byte. Its sha256 must equal the pin in `SDKCatalog.swift`.
  - **Testing:** file count and installed bytes match the spike's numbers (`docs/history/SPIKE-guest-tests.md`), and every file hash matches the archive.
- No local xip exists, so it streams the real one: `SDK_INDEX_XIP=committed` reads the URL inside the committed index through `HTTPRangeReader`, under `with-apple-cookie` (one scan, ~2.05 GB). A local path also works.
- Verify, in the background: `heavy scripts/sdk-index/with-apple-cookie env SDK_INDEX_XIP=committed SDK_INDEX_OUT=scripts/sdk-index python3 -I -m unittest discover -s scripts/sdk-index -p test_regression_272.py`.
- Commit `iphoneos-27.2-testing.json` and record its sha256 for guest-tests Step 1a.

**App side:** a second component belongs to guest-tests Step 1a (see the note above the plan). This plan adds no app code beyond Step 5's test cleanup and Step 7's cookie flag.

## Phase 2: detect, build, verify, PR (one manual run)

**5. One place for the pinned version** (new `scripts/sdk-index/pins.py`; `scripts/bundle-resources.sh:25`; `INDEX` in `scripts/sdk-e2e.sh`; `SDKIndexTests.swift`)
- `pins.py read|update` reads and rewrites the `Pin(...)` literals in `SDKCatalog.swift`:
  - `iphoneos` always; `testing` only if Step 1a has added it.
  - `update` changes only `sdkVersion`, `indexSHA256` and `resourceName`, and fails on a shape it doesn't recognise.
- `bundle-resources.sh` and `sdk-e2e.sh` get the index file name from `pins.py read`.
- `theCommitted272IndexMatchesItsPinAndValidates` becomes a pinned-resource test with no 27.2-only counts. Its counts move to `test_regression_272.py`.
- Failing tests in `test_pins.py`:
  - `read` works on a copy of the real file.
  - An `update` round trip changes only those three literals.
  - An unknown shape raises.
  - A missing testing pin is reported as absent, not as an error.
- Verify: unit suite; `swift test --package-path host/EditRunKit --filter SDKIndex`; `bundle-resources.sh` into a scratch dir.

**6. Detect** (new `scripts/sdk-index/detect.py`; fixture `scripts/sdk-index/fixtures/xcodereleases-sample.json`)
- Fetches `https://xcodereleases.com/data.json`. The fetcher is injected; the fixture is a trimmed real capture with its date recorded.
- Picks the newest release that:
  - is final (`--include-rc` adds RCs; betas never count);
  - has an iOS SDK version above the pinned `sdkVersion` (numeric tuple compare);
  - has an `https://download.developer.apple.com/…xip` download URL;
  - has no PR in `gh pr list --repo blackpaw-studio/appwright --head sdk-index/<ver> --state all` (the `gh` call is injected).
- Output: JSON `{xcodeVersion, xcodeBuild, sdkVersion, url}`, or `{}` with exit 0.
- Failing tests:
  - The newest final release beats an older one.
  - A beta is skipped; an RC counts only with the flag.
  - An equal version gives nothing.
  - A malformed row is skipped and logged.
  - A non-Apple or plain-http URL is rejected.
  - An existing PR gives nothing.
  - A schema with no rows raises `DetectError`.

**7. Verify** (`host/EditRunKit/Sources/SDKFetchE2E/main.swift`; `scripts/sdk-e2e.sh`)
- `SDKFetchE2E --cookie-env NAME` uses an env-backed `AppleSessionProvider`. Without the flag it keeps the dummy cookie.
- `sdk-e2e.sh` gains `XIP_URL` (a remote xip, with the cookie env) and `SLICE=-`. With no slice it:
  - skips the diff;
  - compiles `samples/app.swift` and `samples/macros.swift` with `scripts/dryrun.sh ios`, `SDKDIR` set to the installed SDK;
  - runs the guest-tests sample if its script is on main, else prints `guest-tests sample: skipped (not on main)`.
- Verify runs in the PR worktree after `pins.py update`, so the pin `SDKFetchE2E` checks matches the new index.
- Failing test: a Swift unit test for the env session. It reads the cookie from env; an empty or missing value raises the same `SDKDownloadError` the app maps to sign-in.
- Verify, in the background:
  - `heavy scripts/sdk-e2e.sh` (27.2 local slice diff, unchanged);
  - `XIP_URL=http://127.0.0.1:<port>/Xcode_27.2.xip SLICE=- heavy scripts/sdk-e2e.sh`, through `range_server.py`.

**8. PR script** (new `scripts/sdk-index/open_pr.py`, with a body template beside it)
- Inputs: the detect JSON, the built files, the build report and the verify log.
- What it does:
  - Makes a scratch worktree of the public repo at `origin/main` on branch `sdk-index/<ver>`.
  - Adds the JSON files and runs `pins.py update`.
  - Commits `chore: SDK index for Xcode <ver> (<build>)`.
  - Pushes and runs `gh pr create`. It opens a draft when verify failed, with the log tail in a collapsed block.
- `GH_TOKEN` comes from `op run` (`op://…/Appwright SDK index PAT/credential`), never from argv.
- The PR body lists version, build, .xip URL and size, totals per component, missing and changed paths, and the verify result.
- If nothing differs from main, it opens no PR and reports "reproduces".
- `--dry-run` prints the body and the git/gh commands without running them.
- Failing tests in `test_open_pr.py`:
  - Body rendering lists missing paths, uses draft wording on failure, and truncates a 10k-path list.
  - The dry-run command list is right.
  - The no-diff case opens nothing.
  - `GH_TOKEN` appears only in env, never in the rendered argv.

**9. Driver** (new `scripts/sdk-index/run_update.sh`)
- Order: detect → `with-apple-cookie` → one scan with two builds (SDK from the pinned index, Testing by glob) → verify → `open_pr.py` → notify.
- Auth failure, unreachable xip, `FormatError` or a detect error: notify once and exit non-zero. No retry loop.
- `--version <x>` forces a version; `--dry-run` passes through to `open_pr.py`.
- Notify interface: `scripts/sdk-index/notify.sh <text> [file]`, with Leo Chat as the backend (open question 2).
- Manual run: `--version 27.2 --dry-run` must report "reproduces" for the SDK index, plus a Testing index equal to the committed one.
- Any real push to the public repo is shown to Evan as exact commands first.

## Phase 3: companion repo and runner

**10. Workflow** (new `scripts/sdk-index/companion/sdk-index.yml`, reviewed here, then copied to `blackpaw-studio/appwright-sdk-index`)
- Triggers: weekly `schedule` and `workflow_dispatch` with inputs `version`, `include_rc` and `dry_run`.
- Settings:
  - `permissions: {}`;
  - `concurrency: sdk-index`, so runs never overlap;
  - `runs-on: [self-hosted, macOS, ARM64, sdk-index]`;
  - a `timeout-minutes` bound.
- Steps: `actions/checkout` of the public repo (pinned SHA), then `heavy scripts/sdk-index/run_update.sh …` under `op run`.
- Inputs reach the script through `env:`, never interpolated into `run:`.
- The only secret it reads is the org secret `OP_SERVICE_ACCOUNT_TOKEN`, passed as an env var to the one step that runs `op run`. No use of `GITHUB_TOKEN` and no log artifacts.
- Verify: `actionlint` on the file, then one `workflow_dispatch` with `dry_run: true` once the runner is up.

**11. Runner setup doc** (new `docs/sdk-index-runner.md`)
- Covers:
  - the runner user, the `sdk-index` label, and a work dir on the data volume;
  - `svc.sh install` as a LaunchAgent, or a LaunchDaemon with `UserName` if the user has no GUI session;
  - no 1Password token on the runner: the workflow passes the org secret `OP_SERVICE_ACCOUNT_TOKEN` (restricted to `appwright-sdk-index`) to `op run` for the dedicated vault (decision 8);
  - access to `heavy`, Xcode and `gh`;
  - disk hygiene: clean the work dir after each job and run a `df` check before the 2 GB scan;
  - how to remove it all.
- Each setup action (private repo creation, runner registration, PAT, dedicated vault and service account, vault items, org secret) is written as an exact command or UI step for Evan to approve before it runs.
- Evan creates the fine-grained PAT, the dedicated vault and its service account in the UI, because the API can't create them. The org secret is set from the service-account token and restricted to `appwright-sdk-index`.
- Then enable the schedule and confirm a scheduled run ends in "no new release" without a notification.

## Risks
- **Full download per build:** every build scans the whole .xip, about 2.05 GB over HTTP, because cpio headers sit inside the compressed stream. One scan feeds both components, and it only happens when detect finds a new version.
- **Session lifetime:** `myacinfo` is a session cookie with an undocumented server-side lifetime. A non-200 from `listDownloads` triggers one `refresh_session` (one SMS) and one retry; a second failure notifies once and stops.
- **Byte identity needs the same URL:** the regression test passes the exact committed `xip.url` string, read from the committed index.
- **New SDK files:** a new SDK may need files outside the previous entry set. The build can't see that; verify's compile catches it, and the PR opens as a draft.
- **xcodereleases.com:** its schema or availability can change. Detect fails loudly, once, with the fixture date in the error.
- **Swift edited by pattern:** `pins.py` fails closed on an unknown shape, and the Swift pin test guards it.
- **`heavy` location:** it lives at `~evan/.local/bin/heavy` (a symlink into `~evan/Developer/heavy`). A dedicated runner user can't reach it without a change.

## Open questions
1. **Testing index file name:** the spec says `iphoneos-<ver>-testing.json`; the guest-tests plan Step 1a says `testing-27.2.json`. Recommend the spec's name, with Step 1a adopting it.
2. **Leo Chat from a runner job:** what non-agent interface (CLI or HTTP) can post from a job? If there is none, notify writes to the job log and opens a GitHub issue in the private repo.
3. **Toolchain mismatch check:** which host `swift-frontend` matches the on-device toolchain for `dryrun.sh`? Xcode's own frontend won't surface the mismatch the spec wants reported.
4. **Runner user:** a dedicated macOS user or `evan`. Recommend dedicated, which needs access to `heavy`, `op` and Xcode.
5. **Closed PRs:** should detect skip a version whose PR was closed without merging (`--state all`, the planned default), or only one with an open PR (the spec's wording)? Recommend `all`, so a rejected version doesn't come back every week; `--version` overrides.
6. **"A PR for 27.2" success criterion:** Step 4 commits the 27.2 Testing index, so a real 27.2 run would have nothing to change. Recommend counting a `--dry-run` that reports "reproduces" as meeting it.
## Orchestrator decisions (2026-12-13)
1. Testing index name: `iphoneos-<ver>-testing.json` (spec wins); guest-tests Step 1a adopts it.
2. Notify: GitHub issue in the private companion repo plus job log; Leo Chat bridge is a follow-up.
3. Toolchain check: use the vendored on-device toolchain's host build if one exists; otherwise report the compile with Xcode's frontend and note the gap in the PR.
4. Runner user: `evan` (has `heavy`, `op`, Xcode). Accepted risk: private repo, writers are Evan and his agents.
5. Detect skips versions with any PR (`--state all`); `--version` overrides.
6. A 27.2 `--dry-run` reporting "reproduces" meets the success criterion.
7. Phase 0 is **GO** (2026-12-13). The first spike used the `developerservices2` "mint", which 403s for Xcode; xcodes' `listDownloads.action` POST with the existing session works for releases and RCs, with no extra SMS login (spec, "Phase 0 result"). `with-apple-cookie` implements it. Steps 4 and 6–11 are unblocked.
8. The job uses a **dedicated 1Password vault** holding only its own items (team Apple ID password, its own `FASTLANE_SESSION`, a restricted Twilio key), with its own service account scoped to that vault. The service account's token is a GitHub **org secret restricted to `appwright-sdk-index`**, not a runner env file. `with-apple-cookie` reads the vault, item and field from `APPLE_OP_VAULT`, `APPLE_OP_ITEM` and `APPLE_OP_FIELD` (default: vault `appwright-sdk-index`, item `Apple`; the vault also holds `Twilio` and `GitHub Personal Access Token`).
9. Phase 2 as built (2026-12-13): `detect.py` adds `ref` to its JSON (the PR branch is `sdk-index/<ref>`: the Xcode version, plus `-rc<N>` for a candidate) and takes `--version` to force a release. `build_all.py` is the one-scan, two-build entry. `run_update.sh` verifies in a worktree at `--base` (default `origin/main`) with the new index and pin; `--base HEAD` lets a branch dry run use its own scripts. `open_pr.py` takes the same `--base`.
10. Notify needs a token that may create issues in the private repo. The PAT is scoped to the public repo and can't. `notify.sh` reads `NOTIFY_GH_TOKEN`; in the workflow that is the companion repo's `GITHUB_TOKEN` with `issues: write` (Step 10's `permissions: {}` becomes `issues: write` on the one job, and the token reaches only `notify.sh`). Unset, notify writes the job log only.
11. Review hardening (2026-12-13). `open_pr.py` asserts the pushed branch is exactly one commit on `origin/main` touching only the two index files and the catalog, force-pushes only that branch (a remote branch with no PR is an earlier run's leftover), clears stale local state first and always removes its scratch worktree and branch; `--base` is for `--dry-run` only. `detect.py` accepts only ASCII dotted versions, `[0-9A-Za-z]{1,16}` builds and query-free https URLs. The Apple cookie is minted after detect, only when there is work, and exists only inside `build_verify.sh`; `sdk-e2e.sh` hides the op, GitHub and notify tokens from builds and compiles and the cookie from everything but the remote install. The job runs blackpaw-fastlane from a dedicated clone pinned to a commit (`blackpaw-fastlane.ref`, v0.2.0; `BLACKPAW_FASTLANE_PATH`/`_REF` override), made by `ruby scripts/sdk-index/fastlane_checkout.rb ensure` as the workflow's first step and verified (HEAD at the pin, tracked files unmodified, not under `~/.leo/agents`) before `with-apple-cookie` loads any secret. `HTTPRangeReader` refuses https-to-http redirects. The PR body's log tail shows `~` for home paths.
