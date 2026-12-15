> **Superseded by Stage 6.** The embedded runtime (`vendor/LiveContainer`, `docs/specs/2026-12-04-embedded-runtime.md`)
> replaced the hand-off to a stock LiveContainer app. This research is kept as background; the live behaviour is
> in the spec and `vendor/LiveContainer/PATCHES.md`.

# LiveContainer research (explore, 2026-12-02)

Paths are in the LiveContainer/LiveContainer repo.

## How LC runs a guest
- **Patch and load:** `LCPatchExecSlice` (`LiveContainer/LCMachOUtils.m:112-135`)
  turns the executable into a dylib:
  - flips MH_EXECUTE to MH_DYLIB and clears MH_PIE;
  - shrinks `__PAGEZERO`;
  - injects `LC_ID_DYLIB`, rpaths and the TweakLoader.

  It is then `dlopen`ed (`LCBootstrap.m:657`, `RTLD_LAZY|GLOBAL|FIRST`).
- **Entry point:** `getAppEntryPoint` (`LCBootstrap.m:233`) needs `LC_MAIN` with
  `entryoff > 0`. `appMain(argc, argv, environ)` is called in-process
  (`LCBootstrap.m:731`). A SwiftUI `@main` works because its `main` calls
  `UIApplicationMain`.
- **Relaunch:** `launchToGuestApp` (`LCSharedUtils.m:126-165`) writes `selected`,
  reopens LC through LSApplicationWorkspace, and SIGKILLs the old process.
- **Signing:** iOS 26+ needs JIT-less mode (`LCBootstrap.m:337-341`). LC
  signs guests with its bundled ZSign (`LCUtils.m:131-145`) using LC's
  bundle ID and the certificate imported from SideStore.
- **Entitlements:** the guest inherits LC's entitlements, which include
  increased-memory-limit, get-task-allow and app groups.

## Handing off a build (`LCTabView.swift:117-146`, `LCAppListView.swift:1160-1230`)
- **Install:** `livecontainer://install?url=<url>`. A `file://` URL must end in
  `.ipa`/`.tipa` and be readable by LC; our Documents folder is not. LC's
  Info.plist allows arbitrary loads and local networking, so http to
  127.0.0.1 works.
- **Launch:** `livecontainer://livecontainer-launch?bundle-name=<id>&container-folder-name=<c>&jit=…&open-url=<base64>`.
  Correction (spike 2b, `LCAppListView.swift` `launchAppWithBundleId`): `bundle-name`
  is matched against `relativeBundlePath`, i.e. the install folder `<bundleId>.app`
  (or `<bundleId>_<time>.app` after "install as new"), not the bare bundle ID.
  Installing via URL never auto-launches, and an install request is ignored while
  another install is in progress.
- **Same bundle ID:** installing over an existing app shows `installReplaceAlert`
  (`LCAppListView.swift:~665`), so the user gets a prompt.
- **No shared container:** SideStore rewrites app-group IDs per team.
- **Open in:** LC accepts `public.item`. The file lands in Documents/Inbox,
  and LC deletes the IPA after install.

## Guest requirements
- `LC_MAIN` must be present, plus header padding for the injected load
  commands (`-headerpad`).
- Swift runtime from `/usr/lib/swift`. Anything else is embedded in
  `Frameworks/`.
- `CFBundleIdentifier` is preserved, and each guest gets its own data
  container.

## Status
- License: AGPL-3.0, which is why Evan chose the stock app rather than a fork.
- Latest release: 3.8.0 (2026-07-17), with nightlies through 2026-11-27.
- Issue #1768 (crash on 27.0) is closed. Issue #1735 (crash on iPhone 18 Pro) is open.
