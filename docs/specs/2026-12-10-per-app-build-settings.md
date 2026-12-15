# Per-app build settings

Status: approved by Evan, 2026-12-10

## Goal

Let each project choose a few compiler settings. The minimum iOS follows the phone instead of being stuck at 17.0.

## Today

- `GuestTarget.minOS = "17.0"` (`EditRunKit/Agent/GuestTarget.swift:6`) feeds four things: the triple, `-platform_version`, the guest's `MinimumOSVersion` and the agent prompt.
- `host/Sources/Runner.swift:25` has a second copy of the min OS.
- `-swift-version 5` and `-Onone` are hard-coded (`BuildArgs.swift:60,81`, `Runner.swift:152`).
- There's no strict-concurrency flag and no user `-D` flags.
- `Project` (`project.json`) has no build settings.

## Behaviour

### Minimum iOS (not a setting)

- Minimum iOS = min(the phone's iOS major.minor, the installed SDK's version), resolved for each build.
- It's shown read-only in Build Settings as "Minimum iOS: 27.2 (this iPhone)".
- One resolver feeds all four uses: triple, `-platform_version`, `MinimumOSVersion` and the agent prompt. It replaces both 17.0 copies.
- The simulator uses the simulator runtime's version.

### Per-project settings

These are stored in `project.json` under `build`. A key that's missing uses its default, so existing projects behave exactly as they do today.

| Setting | Options | Default |
|---|---|---|
| Swift language mode | 5, 6 | 5 |
| Strict concurrency | Minimal, Targeted, Complete | Minimal (Complete is forced on in mode 6) |
| Optimization | Debug (`-Onone`), Release (`-O`) | Debug |
| Custom flags | Active compilation conditions (`-D NAME` list) | none |

- Custom flags are names only, validated as `[A-Za-z_][A-Za-z0-9_]*`. No arbitrary compiler flags, because those can break the build or escape the sandbox paths.
- Package dependencies keep their own manifest settings. Project settings apply only to the app module.
- Changing any setting invalidates the incremental build cache for that project.

### UI

- The project's ⋯ menu gets a "Build Settings" entry, which opens a grouped Form following the Settings patterns.
- Each row has a one-line plain-copy footer explaining it.
- At Swift mode 6, the concurrency picker shows "Complete" and is disabled.

### Agent

- The system prompt states the project's resolved minimum iOS and its settings.
- A new tool, `set_build_setting(key, value)`, uses the same validation. The agent uses it when a build fails because of a setting, and says so in the chat.
- It's not a strict tool unless the 20-tool strict limit allows it.

## Out of scope

Multiple SDKs or SDK choice, other targets or extensions, signing settings, arbitrary `OTHER_SWIFT_FLAGS`.

## Testing

- Unit tests for:
  - the minimum-iOS resolver (phone newer than the SDK, older, equal, simulator);
  - the build arguments for each setting;
  - decoding old `project.json` files with no `build` key;
  - flag-name validation;
  - the tool.
- Sim screenshots of Build Settings in light, dark and AX5.
- A device check: an app using an iOS 18+ API with no `#available` check builds on the phone.
