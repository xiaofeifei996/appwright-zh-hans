# Multiple iOS SDKs: install several, global default, per-project SDK

Status: draft, 2026-12-14. Decisions by Evan (Leo Chat): bundled catalog; a missing SDK asks;
projects snapshot the default.

## Goal

Users can install more than one iOS SDK, pick a global default used for new projects, and set
each project's SDK. Today the app knows one pin (`SDKCatalog.iphoneos`, 27.2) and installing
an SDK deletes every other version (`StagingArea.removeOtherVersions`).

## Decisions

1. **Bundled catalog.** `SDKCatalog` becomes a list of pins, each with sdkName, sdkVersion,
   indexSHA256 and resourceName, newest first. It ships with the app. The catalog only lists
   SDKs the bundled compiler can read; the index automation's toolchain check keeps
   incompatible ones out. Until the toolchain bump, the list is just 27.2.
2. **Snapshot.** `BuildSettings` gets `sdkVersion: String`. A new project gets the global
   default written in. Changing the default later never changes existing projects. A project
   from before this feature (no key) decodes as `"27.2"`, the only SDK there was.
3. **A missing SDK asks.** Building a project whose SDK isn't installed stops before compiling
   and shows "This project uses the iOS <v> SDK" with two actions: **Download <v>**, or
   **Use <default> for this project**. The second writes the default into the project. If <v>
   isn't in the catalog at all, e.g. a project imported from a newer Appwright, only the second
   action is offered and the message says this version of Appwright can't download that SDK.

## Behaviour

- **Global default.** Stored in app preferences. It defaults to the newest installed SDK, or
  the newest catalog SDK if none is installed. It must be installed: you can't delete the
  default; the delete action says "Choose another default first". When the only installed SDK
  is deleted, the default falls back to the newest catalog SDK, and new projects hit the
  missing-SDK prompt.
- **Install.** Each version installs side by side under `Application Support/SDK/iphoneos-<v>/`.
  `removeOtherVersions` goes away. Staging, the journal and the atomic commit stay per version.
  The storage check runs per download.
- **Delete.** It lists the projects that use that SDK ("Used by 3 projects: …") before
  confirming, and it's blocked while a build holds `ToolchainLock`, as today. Those projects
  then get the missing-SDK prompt on their next build.
- **First launch / welcome.** It offers the default SDK, i.e. the newest catalog entry. It
  doesn't offer one download per catalog entry.
- **Build.** `ToolchainLayout.environment` and `GuestTarget.resolve` take the project's SDK.
  The deployment target is min(phone iOS, project SDK), as today. The module cache moves to
  `caches/ModuleCache-<target>-<sdkVersion>`. The package build cache already keys on
  sdkVersion. The reserved module names are read from the project's SDK.
- **Agent.** The prompt's build-settings summary includes the SDK version. The agent can't
  change it: `set_build_setting` rejects `sdkVersion` with a message pointing the user to Build
  Settings. The change needs a download the user should approve.
- **Import/export.** `sdkVersion` travels in `BuildSettings` (manifest v2, unknown keys
  ignored). `ImportMapper.sanitized` accepts any version string matching `\d+(\.\d+){0,2}`. A
  version that isn't installed is handled by decision 3 at build time, not at import.
- **Testing component.** It isn't on main yet. When guest tests land, it installs per SDK
  version alongside its SDK under the same rules.

## UI

- **Settings → iOS SDKs** (replaces the single-SDK `IOSSDKView` phases) lists every catalog
  version. Each row shows the version, its state (installed size / not installed /
  downloading with progress and pause / failed with retry), and Download or Delete. The default
  shows a checkmark, and "Make default" is a row action on installed versions. "Import from a
  Mac" (slice zip) stays and installs into the version the slice declares.
- **Project → Build Settings** gains an "iOS SDK" picker. It lists installed versions; catalog
  versions that aren't installed are listed with a download badge, and picking one starts the
  download. The min iOS label reflects the chosen SDK. It's locked while the agent works, like
  the other settings.
- The missing-SDK prompt is a sheet from the build/run path, styled like the existing
  SDK-missing message.

## Out of scope

- A remote catalog.
- Bundling more than one compiler.
- Greying out incompatible SDKs (the catalog never lists them).
- Simulator SDKs.

## Testing

- EditRunKit unit tests: catalog lookup by version, side-by-side install (installing 27.3
  keeps 27.2, using a fake second pin), per-version status, delete blocked for the default
  and while locked, the "used by" project list, legacy decode → "27.2", snapshot on create,
  the missing-SDK resolution actions, import sanitizing, the module-cache path including the
  version, and the agent tool rejecting sdkVersion.
- UI: screenshot the SDK list (one installed + one not, one downloading) and the Build
  Settings picker on a simulator, using a fake second catalog entry behind a DEBUG launch arg.
- Acceptance: with a fake second pin in a DEBUG build, install both, set a project to each in
  turn, and both build. Delete one: its project prompts and the other still builds.
