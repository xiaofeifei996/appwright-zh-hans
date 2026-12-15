# Stage 3 step 4: Runestone + Tree-sitter Swift linking checks

Pins (exact): Runestone 0.5.2 (product `Runestone`), TreeSitterLanguages 0.1.10 (product `TreeSitterSwiftRunestone`; Swift grammar only). Transitive: tree-sitter 0.20.9 (C runtime). `host/Package.resolved` is a copy of the (gitignored) xcodeproj-resolved file.
Build: Debug iphonesimulator, `work/build/dd-s3`, log `work/app-sim-build-stage3.log`.

| # | Check | Result |
|---|---|---|
| 1 | Static link; `Frameworks/` identical to baseline (28 macro dylibs), no `Runestone.framework`, no lowercase `libswift*.dylib`; `ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES` untouched. Runestone/queries ship as resource `.bundle`s only. | PASS |
| 2 | One Swift runtime: `otool -L` has 0 `@rpath/libswift*`; running process maps a single `/usr/lib/swift/libswiftCore.dylib` (vmmap; app has no `_dyld_image_count` logger, so vmmap used); 0 "implemented in both" log lines. | PASS |
| 3 | `nm -gU libToolchainKit.a` `_ts_*` count: 0 (ios-arm64 and ios-arm64-simulator). tree-sitter `_ts_parser_new` defined once in the app. | PASS |
| 4 | swift-syntax in app package graph (Package.resolved): none (runestone, tree-sitter, treesitterlanguages only). | PASS |
| 5 | Size (Debug `OnDeviceSwift.debug.dylib`; stub exe unchanged): 179,340,336 -> 185,476,752 B (+6,136,416, +3.4%). | recorded |

Lab row: Runestone TextView with Swift highlighting; screenshot `work/dist/screens/stage3-runestone.png`.
