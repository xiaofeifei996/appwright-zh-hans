# Appwright

Appwright builds SwiftUI apps on your iPhone. You write Swift in the editor, Appwright compiles it on the device with the real Swift compiler, and the result runs as its own app. An optional AI agent can write, build and fix the code for you.

It is sideloaded with SideStore or AltStore Classic. It is not on the App Store.

<p>
  <img src="site/screenshots/02-projects.png" width="180" alt="Project list">
  <img src="site/screenshots/03-editor.png" width="180" alt="Editor with a running app">
  <img src="site/screenshots/04-agent-chat.png" width="180" alt="Agent chat">
  <img src="site/screenshots/05-build-settings.png" width="180" alt="Build Settings">
  <img src="site/screenshots/01-welcome.png" width="180" alt="Welcome screen">
</p>

## Requirements

- An iPhone running iOS 17 or later. Appwright is developed and tested on iOS 27.
- **SideStore** (recommended) or **AltStore Classic**.
  - Background agent runs need iOS 26 or later and a recent SideStore build. With AltStore Classic, the agent works only while Appwright is open.
  - AltStore PAL is not supported: it installs only notarized apps. In the EU, install AltStore Classic through PAL, then install Appwright through Classic.
  - When an install can't run the agent in the background, the agent chat says so and you keep Appwright open while it works.
- A signing certificate for the apps you build. Import it once in Settings → Signing & Runtime (see [Signing certificate](#signing-certificate)). With AltStore Classic, use Import from AltStore, or a .p12 file if that fails.
- About 309 MB of downloads and 1.5 times that in free space on first run, for Apple's iOS SDK.
- An API key from an AI provider, only if you want the agent.

Installing Appwright through SideStore is the whole setup. There is no JIT enabler to run and no LiveContainer to install or configure: Appwright runs the apps you build in its own built-in multitask runtime, signed with your certificate.

## Install

<p>
<a href="https://apps.blackpaw.studio/add/sidestore.html"><picture><source media="(prefers-color-scheme: dark)" srcset="site/badges/dark/sidestore.svg"><source media="(prefers-color-scheme: light)" srcset="site/badges/light/sidestore.svg"><img alt="Add to SideStore" src="site/badges/light/sidestore.svg" height="56"></picture></a>
<a href="https://apps.blackpaw.studio/add/altstore.html"><picture><source media="(prefers-color-scheme: dark)" srcset="site/badges/dark/altstore.svg"><source media="(prefers-color-scheme: light)" srcset="site/badges/light/altstore.svg"><img alt="Add to AltStore" src="site/badges/light/altstore.svg" height="56"></picture></a>
</p>

On your iPhone, tap a button to add the source in one step, or add it by hand:

1. In SideStore (Sources → `+`) or AltStore Classic (Browse → Sources → `+`), add this source:

   ```
   https://apps.blackpaw.studio/source.json
   ```

2. Open the source and install Appwright. New builds show up as updates.
3. Keep the app's extensions when your store asks. Appwright needs them to run the apps you build.
4. Open Appwright and follow the welcome flow. Nothing else needs setting up outside the app.

## First run

A welcome flow runs once.

### iOS SDK

Appwright can't ship Apple's SDK, so you get it from Apple with your own Apple ID. A free Apple ID works.

1. Tap **Get the iOS SDK** and sign in to Apple in the web view that opens, including two-factor.
2. Appwright downloads only the parts of Xcode it needs, about 309 MB, and installs them. You can pause, cancel and resume.
3. Building and the agent's build tools stay off until this is done. You can still browse and edit projects.

The sign-in cookie is kept in memory and goes only to `download.developer.apple.com`. See the [privacy policy](PRIVACY.md).

If you have a Mac, you can import the SDK instead: run `scripts/make-sdk-slice.py` against your own Xcode and choose **Import from a Mac** on the same screen. The import runs the same checks as the download.

### Signing certificate

Appwright signs the apps you build with a certificate you give it. In Settings → Signing & Runtime, choose one:

- **Import from SideStore** or **Import from AltStore**. The store that installed Appwright is listed first.
- **Import .p12 File…** and enter its password. Use this if the callback doesn't work for you.

The certificate and its password stay in this iPhone's Keychain.

### AI agent (optional)

Skip this if you only want the editor. See [AI agent](#ai-agent).

## Using it

- **Projects** holds your SwiftUI projects. Tap **+** for a new one, or the sparkle button to start one with the agent.
- **Build & Run** compiles the project and opens the app full screen. A floating control lets you go back to the editor, stop or rebuild. A crash ends only the app you built, never the editor.
- **Apps** shows what you've built. You can add one to your Home Screen, change its icon, or export it as an IPA.
- The project's menu (⋯) also has Packages (Swift packages from GitHub), Network Access, Notifications, Notes, Checkpoints, Share Source, Build Settings and Add to Home Screen.

### Build settings

Each project has its own Build Settings (project menu → Build Settings):

| Setting | Options |
| --- | --- |
| Minimum iOS | Defaults to your iPhone's iOS. Your app can use any API up to this version without an availability check. |
| Swift language mode | Swift 5 or Swift 6. Swift 6 turns data-race warnings into errors. |
| Strict concurrency | Minimal, Targeted or Complete. Swift 6 always uses Complete. |
| Optimization | Debug or Release. |
| Custom flags | Names you can test with `#if`, like `SHOW_DEBUG_MENU`. |

## AI agent

The agent edits your project, builds it, reads the compiler errors and tries again. It is optional and off until you add a key.

- **Bring your own key.** You pay the provider directly. Providers:
  - Anthropic
  - OpenAI
  - DeepSeek
  - OpenRouter
  - A custom server you run, such as Ollama, LM Studio, vLLM or LiteLLM
- **Keys stay in the Keychain** of this iPhone, readable only while it is unlocked. A key is sent only to its provider's host.
- Add keys in Settings, or from the prompt the first time you start the agent.
- The agent can read web pages. It can search the web if you add your own [Brave Search](https://brave.com/search/api/) key.
- Your prompts and project code go to the provider you pick, under that provider's terms. See the [privacy policy](PRIVACY.md).

## Building from source

The full recipe, from a fresh clone to an IPA, is in [docs/building.md](docs/building.md). In short:

1. Check out Swift and LLVM at `swift-6.4.2-RELEASE`, apply the two patches in `patches/`, and build them for iOS with `scripts/build-host.sh`, `scripts/build-ios.sh` and `scripts/package-toolchain.sh`. This is the long step.
2. Assemble the rest of `work/dist` (`scripts/make-resource-dir.sh`, `scripts/retag-plugins.sh`, and for the simulator `scripts/build-slice.sh`).
3. Run `scripts/build-device-ipa.sh s1` for an IPA, or `xcodegen generate` in `host/` and build the `OnDeviceSwift` scheme.

You need Xcode 27.2, CMake, Ninja, XcodeGen, Python 3 and about 60 GB of free disk.

The `scripts/sim-*.sh` scripts run the app in the simulator, including the DEBUG demo scenes behind the screenshots in `site/screenshots/`.

Tests:

```sh
python3 -I -m unittest discover -s scripts/sideload/tests   # source.json generator
cd host/EditRunKit && swift test                            # app logic
```

More notes are in `docs/`: [specs](docs/specs/), [sideload source](docs/sideload.md), [entitlements and usage strings](docs/release/entitlements.md).

## License

Appwright is licensed under the [GNU Affero General Public License v3.0](LICENSE). It embeds the [LiveContainer](https://github.com/LiveContainer/LiveContainer) runtime, which is AGPL-3.0, so the combined app is AGPL-3.0-only. The corresponding source for every release is this repository.

Third-party components keep their own licences: LiveContainer, zsign, litehook, OpenSSL, Runestone, SwiftSoup, swift-syntax, tree-sitter, cmark-gfm, and the Swift and LLVM projects. They are listed in [NOTICE](NOTICE), with their licence texts in `third-party-licenses/` and `vendor/LiveContainer/LICENSES/`.

Apple's iOS SDK is not part of Appwright. You download it from Apple under Apple's own licence.

## Contact

Questions and bug reports: [open an issue](https://github.com/blackpaw-studio/appwright/issues).
