# SDK index automation

Status: approved 2026-12-13; runner amended to Ghast 2026-12-14 (see "Runner: Ghast")

## Problem

The app downloads the iOS SDK on device from Apple's Xcode .xip using a committed index
(`scripts/sdk-index/iphoneos-27.2.json`, pinned by sha256 in `SDKCatalog.swift`). Building
that index is manual: someone signs in to Apple, downloads the ~2 GB .xip, re-cuts the slice
with the matching Xcode, runs `build_sdk_index.py`, and pastes the hash. Every Xcode release
needs this again. Guest tests also need Swift Testing (Testing.framework, `_Testing_*`
overlays, `lib_TestingInterop.dylib`) indexed as a separate component, which is the same job.

## Goal

A scheduled job that notices a new Xcode release, builds the SDK and Testing indexes straight
from Apple's .xip with no one at the keyboard, and opens a PR. People review and merge the PR;
adopting a new index in a release stays a human decision.

## Non-goals

- Auto-merging, bumping the app's pin in a release, or publishing anything.
- Toolchain upgrades. A newer SDK may need a newer on-device compiler; the job reports that
  (see Verification) but does not fix it.
- Bundling any Apple binary in the IPA or the repo. Indexes hold only paths, offsets and hashes.

## Design

**Where it runs: a private companion repo on Ghast ephemeral runners.** A private repo,
`blackpaw-studio/appwright-sdk-index`, holds only the workflow (weekly `schedule` +
`workflow_dispatch`). It checks out the public appwright repo and runs its scripts. Why:
- One GitHub secret, and nothing else: the org secret `OP_SERVICE_ACCOUNT_TOKEN` (restricted to
  selected repos = `appwright-sdk-index`), for a service account scoped to the job's **dedicated
  1Password vault** (Apple ID password, the job's own `FASTLANE_SESSION`, a restricted Twilio key).
  Scripts only use `op://` references via `op run`.
- Private repo: no fork PRs, no public logs. Ghast runs on Evan's own hosts: no Actions minutes.

## Runner: Ghast (2026-12-14)

Replaces the Dionysus self-hosted runner (launchd service, `heavy` queue, `setup-runner.sh`).
- `runs-on: blackpaw-macos-tahoe-xcode-27-2`. Ghast runs each job in a fresh, ephemeral Tart macOS VM
  (clone, JIT-register, one job, delete). Hosts: Evan's laptop (Primary) and Dionysus (Standby).
- Nothing persists between jobs: no home-directory state, no cache, no `heavy`. The job installs the
  pinned `op` itself (SHA-256 verified) and a preflight step fails fast if the image lacks python3,
  ruby/bundler, git, gh or Xcode. Secrets arrive only as GitHub secrets/env; host access is blocked.
- Failure-issue de-duplication is per job (`$RUNNER_TEMP` marker); there is no cross-run state, so a
  failing week files one issue per run.
- Risk accepted: the Apple session cookie lives in a VM on whichever host picks up the job, and anyone
  with write access to the companion repo can run code in that VM with the dedicated vault's access.
  Writers today are Evan and his agents only.

**Apple auth: blackpaw-fastlane's session library, the job's own session.** The job keeps its own
`FASTLANE_SESSION` in the dedicated vault (it does not share the `blackpaw studio` item with
new-ios-app CI). blackpaw-fastlane's `refresh_session` (SMS 2FA through the vault's restricted
Twilio key, no prompts) renews it and writes the new session back to the job's item. The session
belongs to the paid team, so Xcode betas are in reach later. `scripts/sdk-index/with-apple-cookie`
turns the session into a download cookie (`ADCDownloadAuth` plus `myacinfo`) for
`download.developer.apple.com` with one `listDownloads` POST and runs the build with it in
`APPLE_DOWNLOAD_COOKIE`. The vault, item and field are set by `APPLE_OP_VAULT`, `APPLE_OP_ITEM` and
`APPLE_OP_FIELD`, and default to the dedicated vault (`appwright-sdk-index`, item `Apple`). The vault's
other items are `Twilio` (restricted key; `refresh_session` reads it through blackpaw-fastlane's own
`BP_OP_VAULT`/`APPLE_ITEM`/`TWILIO_ITEM`/`FASTLANE_USER`/`SMS_NUMBER` settings, so no library change) and
`GitHub Personal Access Token` (field `credential`; the PR script). Proven: see the Phase 0 result.

**Detect:** read `https://xcodereleases.com/data.json`; take the newest release whose iOS SDK is
newer than the pinned one and which has no PR yet on branch `sdk-index/<ref>`. Final releases and release
candidates both count by default (scheduled runs always; a manual run can turn RCs off with `include_rc`);
betas never do. The pinned release is identified by the `xcodeBuild` in the pinned index file, so a pinned RC
is superseded by the final of its version (same SDK, different build) and by a later RC of it, and a pinned
final never moves back to an RC. The RC and its final use different branches (`sdk-index/27.3-rc1`,
`sdk-index/27.3`) and so get separate PRs; RC PRs are titled and labelled "release candidate". When a PR for a newer ref of the same Xcode version opens, the job closes the older open `sdk-index/<version>[-rc<N>]` PRs (its own branches only) with a comment linking the new one, and deletes their branches. A same-SDK point release (pin 27.2 build 27B52, Xcode 27.2.1 on SDK 27.2) counts as newer. The pinned RC is matched by build plus the index's xip URL, because an RC and its final can share a build.

**Build:** stream the .xip over HTTP range requests (new `HTTPRangeReader` for
`build_sdk_index.py`; nothing written to disk except the output JSON).
- Entry set without the matching Xcode installed: the previous index's paths, plus the Testing
  set (from `scripts/spike/testing-xip-cost.py`). Paths missing from the new archive are
  reported in the PR; new SDK files the compile needs are caught by Verification.
- `--component sdk|testing`: Testing files are rooted at `<platform>/Developer`, not the SDK.
  One JSON per component (`iphoneos-<ver>.json`, `iphoneos-<ver>-testing.json`).

**Verification before opening the PR:** assemble the SDK from the new index the same way the
device does, then run the existing host e2e compile (`scripts/sdk-e2e.sh`) and the guest-tests
sample against it. A failure still opens the PR, as a draft with the log, so a toolchain mismatch
is visible. A failed compile puts the log's `error:` lines (with their notes, about 40 lines) ahead of the
tail, in the verify output and the PR body; `time -l` stats are dropped. Verify compiles the samples with the app's own compiler
(a "frontend kit" fetched from the private repo's release assets and pinned by `scripts/sdk-index/frontend.json`; see
`2026-12-14-verify-with-app-frontend.md`), with Xcode's linker. `toolchain_check.py` compares the
`// swift-compiler-version:` header of the installed SDK's swiftinterfaces with the compiler pinned in `BuildArgs.swift`,
and `open_pr.py` decides from that and the result: same or older and passing is ready; newer and passing is ready with
"Built by swiftlang-A; verified with the app's compiler swiftlang-B."; a failure is a draft (titled "(needs toolchain
bump)" when the SDK's compiler is newer); an undeterminable comparison, or a kit that is missing or fails its hash
check, is a draft too (fail closed).

**PR:** opened on the public repo with a fine-grained PAT (contents + pull requests on
`blackpaw-studio/appwright` only), held in 1Password. Branch `sdk-index/<ver>`, adds the JSON files and updates the pinned hashes in
`SDKCatalog.swift`, body lists version, .xip URL/size, missing paths and verification result.
Then a Leo Chat post to Evan.

**Failure handling:** an auth failure, an unreachable .xip or a changed archive format posts once
to Leo Chat and stops; the job never retries in a loop.

## Phases

0. **Auth spike (gate) — GO, see the Phase 0 result.** On Dionysus, under `op run`: can the fastlane session (after
   `refresh_session`) fetch `Range: bytes=0-0` of the Xcode 27.2 .xip? Try xcodes'
   `--use-fastlane-auth` path, then the `developerservices2` download-path call. If neither
   works, try xcodes' own Developer-portal sign-in with the same Twilio SMS reader. If none
   works, stop and bring it back.
1. `HTTPRangeReader` + `--component` + Testing index for 27.2 (unblocks guest tests Step 1a).
2. Detect/build/verify/PR script, run by hand once.
3. Companion repo, Ghast runner label, PAT, weekly workflow. Each setup step (repo creation,
   secret, PAT) is shown to Evan before it runs.

## Success criteria

- One manual run produces a PR for Xcode 27.2 whose SDK index is byte-identical to the
  committed one, plus a Testing index that the guest-tests sample builds and runs against.
- After the schedule is on, a new Xcode release produces a PR (or one Leo Chat failure post)
  within a week, with no human steps except reviewing it.
- No secret appears in argv on shared machines, logs, the repo, or the PR.

## Phase 0 result (2026-12-13)

**GO for both targets, with the existing `FASTLANE_SESSION` and no extra SMS login.** Probe:
`scripts/sdk-index/probe_xip_auth.rb` (run under `op run` with the session as an `op://` reference).

| Target | Result |
|---|---|
| (a) Xcode 27.2 .xip | `Range: bytes=0-1023` returns 206, bytes start `xar!`, Content-Range total 2,045,843,072 (matches) |
| (b) newest RC, Xcode 27.3 RC (from xcodereleases `data.json`) | 206, `xar!`, total 2,072,504,600 |

**Method (xcodes' own, read from XcodesKit/XcodesLoginKit source).** POST
`https://developer.apple.com/services-account/QH65B2/downloadws/listDownloads.action` with the session
cookies. The 200 response (~1.8 MB JSON, the download list) sets `ADCDownloadAuth` and `DSESSIONID`;
sending those plus `myacinfo` to `download.developer.apple.com` authorizes the .xip. Nothing else is needed.

**Why the first spike failed.** It used `developerservices2.apple.com/services/download?path=...` (the "mint").
xcodes itself notes that call returns 403 for Xcode versions since Nov 2022 (it works for runtimes) and
replaced it with the listDownloads POST. The session was never the problem, so the xcodes SRP login and
the extra SMS login were not needed and were not spent. (Earlier in this spike, two SMS logins went to
`refresh_session` and a spaceship `Portal.login`; the 1Password session is fresh as of 00:26 UTC.)

**Cookies, by name.**
- From `FASTLANE_SESSION`; only `myacinfo` (domain `apple.com`, session cookie) is sent to the download
  hosts. `DES<hash>` (`idmsa.apple.com`, 30 days) and `dqsid` (`appstoreconnect.apple.com`, ~30 min) are not
  used by this path.
- Minted per run: `ADCDownloadAuth` (`apple.com`, expires ~30 h after issue), `DSESSIONID`
  (`developer.apple.com`, session). Mint them fresh at the start of each job run (one POST); never persist them.

**Session lifetime and SMS.** `myacinfo` is a session cookie: its server-side lifetime is not documented
and was not measured here (the first spike's 5-day-old session was not retried with listDownloads). The `DES`
cookie is the trusted-device token (30 days) but spaceship's login does not present it back, so each
`refresh_session` costs one SMS. Treat the session as valid until listDownloads returns non-200.

**Persistence for the job.** The job reads `FASTLANE_SESSION` from its own item in the dedicated
vault (`appwright-sdk-index`/`Apple`), and when listDownloads is not 200 run `refresh_session` once (it writes the new session
back via `op item edit`, as blackpaw-fastlane's `op_secret_store` does) and retry once; a second failure is
the "post once to Leo Chat and stop" case. Phase 1 `HTTPRangeReader` should send the three cookies above as one
`Cookie` header and re-run listDownloads if a range request returns 302/401 mid-run. The .xip URL stays
`links.download.url` from xcodereleases.com.

## Implementation notes (2026-12-13)

- `with-apple-cookie` is `op run` plus `apple_cookie.rb`, run in the blackpaw-fastlane bundle
  (HTTP::Cookie parses the session). It sends `myacinfo`, `DSESSIONID` and `ADCDownloadAuth` when the
  cookie jar scopes them to the download host, and requires the first and last.
- Apple's download CDN answers 401 to a request with no `User-Agent`, even with a valid cookie
  (found streaming the real 27.2 .xip). `HTTPRangeReader` sends a fixed `Appwright-sdk-index`.
- A local run on Dionysus can't use the default `op` token (it can't see the vault). Pass the job's token to the inner
  wrapper without overriding the outer `op`:
  `NEW_TOK="op://<vault>/<sdk-index vault token item>/credential" op run -- sh -c 'OP_SERVICE_ACCOUNT_TOKEN="$NEW_TOK" <cmd>'`.
  Verified 2026-12-13: a live cookie mint from the copied session, then a ranged read of the 27.2 .xip (206, `xar!`).
