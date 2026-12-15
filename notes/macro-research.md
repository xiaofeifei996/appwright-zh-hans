# Macro research (explore, 2026-12-02)

Artifacts: `notes/macro-research/{macros-by-module.txt, Sample.swift, expand.err}`.
`expand.err` is Xcode 27.2's `-dump-macro-expansions` output for `Sample.swift`.

## Inventory (SDK 27.2 interfaces)
| Module | Macros | Plugin | Source |
|---|---|---|---|
| SwiftUICore | @State, @Entry, @Animatable, @AnimatableIgnored, ~19 `_` helpers | SwiftUIMacros | closed |
| SwiftUI/UIKit/WidgetKit | #Preview, @Previewable | PreviewsMacros | closed |
| Observation | @Observable, @ObservationTracked, @ObservationIgnored | ObservationMacros | open (swift `lib/Macros`) |
| SwiftData | @Model, @Attribute, @Relationship, … | SwiftDataMacros | closed |
| Foundation | #Predicate, #Expression, #bundle | FoundationMacros | open (swift-foundation) |
| Swift/_Concurrency | @DebugDescription, @TaskLocal, SwiftifyImport | SwiftMacros | open |
| AppIntents, TipKit, FoundationModels, StateReporting | various | closed | closed |

Xcode's host plugins are in
`iPhoneOS.platform/Developer/usr/lib/swift/host/plugins/` (and the toolchain's
`usr/lib/swift/host/plugins/`). `vtool` reports them as platform MACOS, minos 13.0.

## Loading path in swift 6.4.2 (`work/src/swift`)
- `-load-plugin-executable` spawns a subprocess, so it's unusable on device.
- `-load-plugin-library` goes through `lib/Sema/TypeCheckMacros.cpp:365` →
  `lib/AST/PluginRegistry.cpp:47` (`InProcessPlugins::create`). That `dlopen`s
  the server at `-in-process-plugin-server-path` (default
  `lib/swift/host/libSwiftInProcPluginServer.dylib`, `CompilerInvocation.cpp:146`)
  and `dlsym`s `swift_inproc_plugins_handle_message`.
- In the server, swift-syntax's
  `SwiftLibraryPluginProvider/LibraryPluginProvider.swift:92` `dlopen`s each
  plugin library. `resolveMacro` (line 113) then resolves the macro type with
  `_typeByName`.
- There is no static registry. A static path would need about 40 lines across
  `PluginRegistry.cpp`, `PluginLoader.cpp:248` and `LibraryPluginProvider.swift`.

## Expansions (closed SwiftUI macros)
- `@State var n = 0` → `SwiftUICore.State._makeStorage({ 0 })`, `_stateNil(of:)`,
  with a base64 `@_StatePropertyWrapperStorage` and `_StateInitialStoredValue`.
- `@Entry` → an `EnvironmentKey` struct named `__Key_<name>`, with accessors on
  `self[__Key_x.self]`.
- `#Preview` → a `PreviewRegistry` struct. Only needed by Xcode.

## Orchestrator notes
- The explorer concluded "Xcode plugins can't load on iOS (macOS platform)". That
  is an untested assumption. Re-tagging them is exactly what spike 2a tests.
- The likely zero-patch route is to use Apple's own
  `libSwiftInProcPluginServer.dylib` and the host swift-syntax dylibs the
  plugins link, all re-tagged together. That lets the plugins share
  swift-syntax types with a server built from the same revision. Our compiler
  then talks to that server through `swift_inproc_plugins_handle_message`. The
  plugin message protocol is versioned and meant to work across compiler and
  plugin versions, but verify that.
- Risk: there could be two Swift runtimes in one process. The app and Apple's
  dylibs should all use the OS `libswiftCore`, so check that nothing statically
  links its own copy.
