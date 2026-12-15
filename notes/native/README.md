# Step 4 — native gate (our swift-6.4.2-RELEASE frontend + lld, on macOS)

Frontend: `work/build/host/swift-macosx-arm64/bin/swift-frontend`
("Swift version 6.4.2 (swift-6.4.2-RELEASE)"), Swift-in-Swift via HOSTTOOLS,
swift-syntax ON. Linker: `ld64.lld` from the same llvm-project (fb5f84d) +
patch llvm-0001, with `-fixup_chains`. SDK = traced slices; resource dir =
our LLVM's `clang/include` + Xcode's `libclang_rt.ios{,sim}.a`.

**Kill/decision verdict:** open-source 6.4.2 accepts the Xcode 27.2 SDK
interfaces (built by swiftlang-6.4.2.1.4) — no need for release/6.4.2 HEAD.

| run | frontend ms | frontend peak footprint | lld ms | lld footprint | cache |
|---|---|---|---|---|---|
| ios hello cold | 80 881 | 886 MB | 99 | 15 MB | 16 MB |
| ios app cold | 276 639 | 890 MB | 705 | 69 MB | 182 MB |
| sim hello cold | 78 132 | 881 MB | 131 | 17 MB | 16 MB |
| sim app cold | 199 336 | 884 MB | 780 | 75 MB | 176 MB |
| ios hello warm | 173 | 12 MB | 105 | 15 MB | |
| ios app warm | 629 | 58 MB | 883 | 69 MB | |
| sim hello warm | 166 | 12 MB | 119 | 17 MB | |
| sim app warm | 805 | 58 MB | 1 128 | 75 MB | |

(Load average 46–170 during cold runs — wall times inflated. lld needs ~3×
less memory than ld64 for the SwiftUI link: 69 MB vs 223 MB.)

Verification vs the Xcode/ld64 reference (step 1): `file` = Mach-O 64-bit
executable arm64; MH_EXECUTE, CPU_TYPE_ARM64 (16777228) subtype 0; LC_MAIN;
LC_BUILD_VERSION platform 2/7, minos 17.0, sdk 27.2; LC_DYLD_CHAINED_FIXUPS;
`otool -L` same dylib set (lld orders differently); `nm -u` identical except
lld's extra `dyld_stub_binder` (exported by libSystem; benign).
`simctl spawn` sim-hello → `hello from on-device swift`.

Blockers resolved here: macro declarations in `Swift.swiftinterface` need
swift-syntax; swiftlang fork's lld platform kill-switch (patch llvm-0001);
arm64e-only device tbds (slice tbd normalization); lld eagerly loads tbd
re-exports (slice re-export closure). See `notes/patch-tally.md`.
