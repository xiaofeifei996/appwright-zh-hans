# Step 9 — in-process compile + link inside the iOS simulator app

Host app `OnDeviceSwift` (Release, iOS 17.0 deployment, iOS 27.2 simulator
"ondevice-swift-spike", iPhone 17 Pro type) links `ToolchainKit.xcframework`
(swift-frontend + lld static libs + shim) and runs `otc_frontend` then
`otc_link` on a 32 MB-stack pthread inside the app process. Driven by
`scripts/sim-run.sh <ios|sim>`; raw `result.json` per run here.

Memory = `task_vm_info.phys_footprint` sampled every 5 ms per stage (includes
the app's own ~30 MB baseline); ledgerPeak = `ledger_phys_footprint_peak` for
the whole process. The simulator enforces no jetsam limit
(`os_proc_available_memory` = 0) and no spawn sandbox — device gives those verdicts.
Load average on the host was ~100–150 during these runs.

| target | sample | cache | frontend | frontend peak | link | link peak | process ledger peak | module cache | output |
|---|---|---|---|---|---|---|---|---|---|
| ios | hello | cold | 12 316 ms | 735 MB | 18 ms | 32 MB | 738 MB | 16 MB | 50 280 B |
| ios | hello | warm | 30 ms | 32 MB | 20 ms | 30 MB | 33 MB | 16 MB | 50 280 B |
| ios | app | cold | 32 865 ms | 735 MB | 210 ms | 42 MB | 738 MB | 171 MB | 83 648 B |
| ios | app | warm | 178 ms | 67 MB | 173 ms | 47 MB | 70 MB | 171 MB | 83 648 B |
| sim | hello | cold | 12 264 ms | 739 MB | 23 ms | 32 MB | 742 MB | 16 MB | 34 304 B |
| sim | hello | warm | 30 ms | 32 MB | 19 ms | 31 MB | 33 MB | 16 MB | 34 304 B |
| sim | app | cold | 33 071 ms | 741 MB | 198 ms | 42 MB | 742 MB | 170 MB | 84 592 B |
| sim | app | warm | 163 ms | 67 MB | 165 ms | 47 MB | 70 MB | 170 MB | 84 592 B |

(MB = MiB.)

## Output verification (all 8)
`file`: Mach-O 64-bit executable arm64; header cputype 16777228 (ARM64)
subtype 0, filetype 2 (MH_EXECUTE); LC_MAIN; LC_DYLD_CHAINED_FIXUPS;
LC_BUILD_VERSION platform 2 (IOS) for `-target ios`, 7 (IOSSIMULATOR) for
`-target sim`, minos 17.0, sdk 27.2. `otool -L` = same dylib set as the step-1
Xcode reference; `nm -u` identical except lld's extra `dyld_stub_binder`.
`ios-*` outputs are unsigned (signing is stage 2).

## Bonus: the outputs run
- `simctl spawn … sim-hello-cold/out` → `hello from on-device swift`.
- `sim-app-cold/out` wrapped as `Hello.app` (minimal Info.plist), `codesign -f -s -`,
  installed and launched: `sim-hello-app.png` shows "Hello" + "Tapped 0" button.

## Spawn probe (simulator)
`posix_spawn(self, -spawnprobe-child)` → rc 0, child exit 42 (simulator does
not sandbox spawn; the device run gives the real verdict). The hello path
never spawns: frontend and linker run in-process.

## Bug found during integration
First in-app run died with a SIL ownership-verifier fatal error while
building the stdlib interface, though the same argv worked as a process.
Root cause: swift-frontend's `run_driver` calls `initializeSwiftModules()`
(registers the Swift-implemented SIL passes) before `performFrontend`; the shim
didn't. Fixed in `ToolchainShim.cpp`.

## One run per process (device prep)
`ledger_phys_footprint_peak` is process-lifetime, so the app allows one compile
per launch: after a run the button reads "Done — force-quit (swipe up) and
reopen for the next run" and `result.json` carries `runIndexInProcess` (1 = clean
ledger peak). Sample/cache choices persist in UserDefaults; target is fixed to
`ios` on device. "Share all runs (.zip)" exports every run's result.json +
log.txt (`sim-ui-done.png`). Autorun accepts `-stay` to keep the app open.

**Reinstall invalidates the module cache.** The SDK path lives in the app
bundle, whose container path changes on every install, so the first "warm"
run after a reinstall rebuilds everything (12.5 s, 734 MB on sim). A plain
relaunch stays warm (hello 31 ms). On device: do cold → warm without a
reinstall between them.
