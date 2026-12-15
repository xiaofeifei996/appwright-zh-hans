# Plan: Settings redesign (Settings-app hub)

Spec: `docs/specs/2026-12-09-settings-redesign.md` (source of truth). Branch: `settings-redesign`. One `implement` dispatch runs steps 1–11 in order and commits after each step. Step 12 is the orchestrator's integration gate.

**Conventions**
- Unit tests: `cd host/EditRunKit && swift test --filter <Suite>`, using Swift Testing (`@Test`, `#expect`).
- App build (run as a background command; it queues through `heavy`): `cd host && xcodegen generate && heavy xcodebuild -project OnDeviceSwift.xcodeproj -scheme OnDeviceSwift -sdk iphonesimulator -destination id=$(cat ../work/sim-udid) -configuration Debug -derivedDataPath ../work/build/dd build`, then `xcrun simctl install` the `.app`, the same way `scripts/sim-package-build.sh` does.
- UI steps (5–11) are exempt from TDD as UI styling and glue. They are verified by a build plus one scene screenshot, which gets a HIG check before anyone sees it.
- New pure logic goes in `host/EditRunKit/Sources/EditRunKit/Agent/Settings/` and its tests in `Tests/EditRunKitTests/Agent/Settings/`.

---

## Step 1: Row status table (EditRunKit, TDD)
**Start from a failing test:** `SettingsRowStatusTests`, one `@Test` per spec table row, plus Web Search (On / Add Key), Signing (Ready / Needs Setup), and the two extra states in Q1.
**Add** `RowStatus.swift`:
- `struct RowStatus: Equatable, Sendable { text: String; tone: Tone; symbol: String?; isBusy: Bool }`, where `Tone` is `.secondary`, `.critical` or `.warning`.
- Pure constructors:
  - `provider(_ s: ProvidersSettingsModel.Status)`: `.noKey`→"Add Key", `.unchecked`→"Not Checked", `.valid(n,_)`→"N models" ("1 model" when n is 1), `.invalid`→"Key Rejected" (critical, `xmark.octagon.fill`), `.offline(n,_,_)`→"N models, offline", plus `.checking` and `.failed` as in Q1.
  - `anthropic(hasKey:testState:)`: idle with a key→"Not Checked", `.valid`→"Ready" (this check returns no model count), `.invalid`→"Key Rejected", `.testing` and `.failed` as in Q1.
  - `customServer(config:status:)`: nil when no config. "Needs Attention" (warning, `exclamationmark.triangle.fill`) when `CustomEndpointDraft(config).validated()` fails (Q3). Otherwise it is the same as `provider(status)`.
  - `webSearch(hasKey:)`.
  - `signing(hasCertificate:isRuntimeInstalled:)`: "Needs Setup" is a warning with an icon, because spec §Accessibility requires colour to come with an icon.
- **Verify:** `swift test --filter SettingsRowStatus`

## Step 2: KeyScreen rules (EditRunKit, TDD)
**Start from failing tests:** `KeyScreenRulesTests` covering:
- Save is enabled only when the trimmed draft is non-empty and nothing is busy.
- Check is visible only when the provider supports a check **and** a key is saved. It is disabled while a check runs.
- Remove is visible only when a key is saved (Q6).
- The prompt reads "Paste a new key" or "Paste your key".
- The mask is "••••" plus the last 4 characters. Keys of 8 characters or fewer show "••••" only, so no short key is mostly revealed.
- Brave never shows Check.

**Add:**
- `KeyScreenRules` as a pure struct built from `(supportsCheck, hasKey, draft, isBusy)`.
- `KeyScreenKind`: `.anthropic`, `.provider(ModelProvider)` or `.braveSearch`.
- `KeyScreenSpec`, holding title, placeholder, keys URL, `supportsCheck` and host. Hosts come from `ProviderEndpoint.builtIn(...).host`, plus `api.anthropic.com` and `api.search.brave.com`. Keys URLs: the 3 that exist today, Brave's dashboard, and a new Anthropic console URL (Q7).
- **Verify:** `swift test --filter KeyScreenRules`

## Step 3: Custom server form state (EditRunKit, TDD)
**Start from failing tests:** `CustomServerFormStateTests` covering:
- A new empty form is not dirty and cannot save.
- Editing any field makes the form dirty, and a typed key also counts as dirty.
- A dirty but invalid form cannot save. A dirty, valid form can.
- An unchanged saved config cannot save (Q8).
- `asksToDiscard` equals `isDirty`.
- `visibleErrors` shows only fields the user has edited and only after they changed. A preset (scene) shows all of them (Q2).
- A malformed non-empty key is a `.key` error before saving. Today that rule is only checked inside `saveCustom`.

**Add:** `CustomServerFormState`, a pure struct holding `baseline: CustomEndpointDraft?`, `draft` and `touched: Set<Field>`. Reuse `CustomEndpointDraft.validated()` and `ClaudeRequest.isWellFormed`. Do not change `ProvidersSettingsModel.saveCustom`: its Keychain errors still come back and are merged into the errors.
- **Verify:** `swift test --filter CustomServerFormState`

## Step 4: Key screen backings (EditRunKit, thin TDD)
**Start from failing tests** in `KeyScreenBackingTests`, using the in-memory stores already in `AgentSettingsModelTests` and `ProvidersSettingsModelTests`:
- `maskedSuffix` is nil when no key is saved and the last 4 characters after a save.
- Remove clears `hasKey`.
- The Anthropic backing's `check()` tests the stored key, never a draft.

**Add:**
- `@MainActor protocol KeyScreenBacking { hasKey; status: RowStatus?; detail: String?; errorMessage: String?; maskedSuffix() -> String?; save(_:) async -> Bool; check() async; remove() async }`
- Three conformers: `AnthropicKeyBacking(AgentSettingsModel)`, `BraveKeyBacking(AgentSettingsModel)` and `ProviderKeyBacking(ProvidersSettingsModel, provider)`. Each passes straight through to the existing model methods, so how keys are stored does not change.
- `detail` carries today's `ProviderStatusDetail` text: the "updated …" time, the offline reason and the failure message (Q4).
- `maskedSuffix` reads the key and returns only the suffix. The full key is never kept.
- **Verify:** `swift test --filter KeyScreenBacking`

## Step 5: Shared UI pieces (host, TDD-exempt: UI styling)
New `host/Sources/UI/Settings/` folder. Run `xcodegen` to check the folder is picked up.
- `SettingsIconTile`: a white SF Symbol on a continuous rounded square, with size from `@ScaledMetric` (29 pt base).
- `SettingsIcons`: one table of symbols and colours. Proposed:

| Row | Symbol | Colour |
|---|---|---|
| Model | `cpu` | pink |
| Anthropic | `sparkle` | orange |
| OpenAI | `circle.hexagongrid` | green |
| DeepSeek | `water.waves` | blue |
| OpenRouter | `arrow.triangle.branch` | purple |
| Custom | `server.rack` | gray |
| Web Search | `magnifyingglass` | teal |
| Signing & Runtime | `lock.shield` | indigo |
| Version | `info.circle` | gray |
| Acknowledgements | `doc.text` | gray |
| Developer | `hammer` | gray |

- `SettingsRow(icon, title, status: RowStatus?)`.
- `RowStatusView`, which shows a spinner when busy and a symbol plus tint for critical or warning statuses.
- `StackingLabeledContentStyle`: a `VStack(alignment: .leading)` when `dynamicTypeSize.isAccessibilitySize`, applied once at the Form roots.
- **Verify:** app build.

## Step 6: `KeyScreen` view (host)
`Settings/KeyScreen.swift`, under 200 lines.
- **Key section:**
  - The masked-key row is a `LabeledContent` with the masked key as its label and `RowStatusView` as its value. Directly underneath, in the same row, a caption shows `detail`. The row stays in place whatever the status.
  - Then the SecureField, the `errorMessage` footnote, Save, Check Key (when the rules allow), and Remove Key, destructive and last.
  - The confirmation dialog's title and button both say "Remove Key", and the dialog keeps today's message text.
- **Get a key:** `Link` section.
- **Footer:** "Sent only to <host>." The masked suffix is cached in `@State`, refreshed on appear, after a save and after a removal.
- **Delete** `ProviderKeyView`, `SavedKeyRow`, `ProviderStatusLabel` and `ProviderStatusDetail`. Keep `IconLine` only if another file uses it (grep), otherwise delete it. `ProvidersSettingsViews.swift` then goes away.
- Search all sources for "Test", "Delete" and "Clear" key wording and replace any left.
- **Verify:** build, then screenshot the `key-deepseek-rejected` scene (step 11 adds the scenes; until then, push the screen by hand in a debug scene).

## Step 7: Custom server form (host)
Rewrite `CustomEndpointView` as `Settings/CustomServerView.swift`, under 250 lines, backed by `CustomServerFormState`.
- **Server section:** Name and Format keep today's AX5 layouts. Then "Server address", which keeps the wrapping field and the URL guidance as a caption under it. Then API key (optional), keeping `keyFooter`'s saved-key-origin text as a caption.
- **Model section:** the picker or the text field, "Load Models", and the "didn't list its models" note.
- **Advanced section:** the spec's footer text.
- Remove Server at the end, confirmed by "Remove Server".
- **Toolbar:** Save, `.disabled(!state.canSave)`.
- **Discard prompt:**
  - While the form is dirty: `navigationBarBackButtonHidden(state.isDirty)` with a custom back button that shows a "Discard changes?" confirmation, plus `.interactiveDismissDisabled(state.isDirty)` so a swipe-down can't drop edits.
- **Verify:** build, then screenshot custom-server-errors.

## Step 8: Signing & Runtime screen (host)
Turn `RuntimeSettingsSections` into `Settings/SigningRuntimeView.swift`.
- "Import Again" label.
- Footer shortened to 2 sentences: "Run signs your app with SideStore's certificate for Appwright. It stays in this device's Keychain and is never shared."
- Runtime Installed / Missing, with the reinstall footer only when the runtime is missing.
- **Verify:** build.

## Step 9: Developer screen (host)
`DeveloperToolsSection` becomes `Settings/DeveloperView.swift`, a Form.
- Build Status is a `NavigationLink`. Check `BuildStatusView` for its own `NavigationStack` or close button and strip them when pushed (Risk 1).
- Share All Runs is a `Button` with a share `Label`, so it has no chevron.
- Run Eval stays disabled without a key, and the footer is kept.
- Lab stays a full-screen cover. Background Spike and Framework Probe stay pushes.
- **"Hide Developer Tools"** is a plain button at the bottom, shown only when `!isAlwaysVisible`. It runs `developerTools.lock()` and then pops to the root.
- `DeveloperPresentations` attaches to this Form: the screen stays mounted while pushed, which keeps the share sheet from closing as it opens.
- Keep `DeveloperUnlockedToast` and the gate's `live()` in a small `DeveloperSupport.swift`.
- **Verify:** build.

## Step 10: Root screen and navigation (host)
- `SettingsDestination: Hashable` replaces `SettingsRoute`. Cases: `.model(query:)`, `.key(KeyScreenKind)`, `.customServer(preset: CustomEndpointDraft?)`, `.signingRuntime`, `.acknowledgements`, `.developer`, `.buildStatus`.
- `SettingsStack(settings:developer:initialPath:)` owns `NavigationStack(path:)` and puts a pop-to-root action in the environment.
- `AgentSettingsView` becomes the root `Settings/SettingsRootView.swift`, under 200 lines:
  - The 5 spec sections, with value-based `NavigationLink`s.
  - With `providers == nil`, only the Anthropic row shows under Providers.
  - Version row: 7 taps, haptic, toast and the VoiceOver announcement, moved over unchanged.
  - Delete the `scrollsToBottom` and `scrollsToWebSearch` scroll anchors and every `Task.sleep` scroll.
- Update the call sites in `AppsHomeView:51`, `ProjectListView:207,258`, `AgentChatSheet:73` and `AgentEvalView:72` to present `SettingsStack`. The chat and eval call sites pass `developer: nil`.
- Leave the internals of `ModelPickerView` untouched.
- Remove `scrollsSettingsToBottom` and `scrollsSettingsToWebSearch` from the scenario protocol (`ProjectListView:52-58,87-90`).
- **Verify:** build. Grep for the old names (`SettingsRoute`, `scrollsSettings`, `RuntimeSettingsSections`, `ProviderKeyView`); none should remain.

## Step 11: Route-based scenes and scripts (host and scripts)
- New `SettingsDemo.swift` (`-settings-demo <scene>`) exposes `settingsPath: [SettingsDestination]`. It absorbs the Settings scenes from `ProvidersDemo` and the `settings*` / `acknowledgements` scenes from `UIDemo`, and `UIDemo` shrinks to match.

| Scene | Opens |
|---|---|
| root-empty | root, no keys |
| root-filled | root, every state |
| key-anthropic-valid | demo checker returns `.valid`; the scene runs the check before the shot |
| key-deepseek-rejected | DeepSeek key screen, rejected |
| key-brave | Brave key screen |
| custom-server-empty | custom server form, empty |
| custom-server-filled | custom server form, filled |
| custom-server-errors | custom server form with field errors |
| signing-imported | Signing & Runtime, certificate imported |
| signing-not-imported | Signing & Runtime, no certificate |
| developer | Developer screen |
| model-picker | model picker |
| model-picker-search | model picker with a search |
| acknowledgements | Acknowledgements |
| settings-locked | release gate, Developer hidden |
| settings-unlocked | release gate, unlocked |
| settings-share-runs | Developer, Share All Runs opened |
| settings-build-status | Developer → Build Status |
| settings-lab | Developer, Lab opened |

- Signing scenes need an injectable demo `RuntimeServices` state (`hasCertificate`, runtime installed or missing). Add it if it is absent (Risk 4).
- New `scripts/sim-settings-screens.sh` shoots every spec scene in light, dark and AX5, writing `work/dist/screens/settings-*.png`.
- Update the existing scripts to the new scenes:
  - `sim-stage6-screens.sh`: root-filled and acknowledgements.
  - `sim-web-screens.sh`: Brave scenes become `-settings-demo key-brave`, plus a saved variant. The feed scenes are unchanged.
  - `sim-agent-providers-screens.sh`: provider and custom scenes.
- **Verify:** build, then `sim-settings-screens.sh` for the root-filled scene only.

## Step 12: Integration gate (orchestrator)
1. Check load average and disk (`df -h /System/Volumes/Data`) first.
2. Full suite: `cd host/EditRunKit && heavy swift test`, in the background.
3. Build and install, then run under `heavy` in the background: `sim-settings-screens.sh`, `sim-stage6-screens.sh`, `sim-web-screens.sh`, `sim-agent-providers-screens.sh`, plus the e2e scripts for the screens that open Settings: `sim-home-e2e.sh` and `sim-agent-chat-e2e.sh`.
4. HIG check every screenshot. Light, dark and AX5 must show no truncation mid-word, no clipping, stacked `LabeledContent`, tiles that scale, and colour always paired with an icon or text.
5. Acceptance check: the root fits on one screen at default size with Developer hidden (`settings-locked` scene). The 5 key UIs are one view (grep shows one `KeyScreen`). Walk the capability checklist below.
6. Run `review` on `git diff main...HEAD`. Bar: P0/P1 plus anything a user can hit. Then post the screenshots to Evan.

---

## Capability checklist (old → new)

| Today | New location |
|---|---|
| Signing: Team ID, Import from SideStore / Import Again (progress), import message, footer | Signing & Runtime → Signing |
| Runtime Installed / Missing, reinstall footer | Signing & Runtime → Runtime |
| Anthropic paste / Save Key / malformed-key error | Providers → Anthropic → KeyScreen |
| Anthropic Saved key row + Test result (valid / rejected / failed / testing) | masked row status and caption |
| Anthropic Test Key | Check Key (stored key only; Q10) |
| Anthropic Delete Key + confirm | Remove Key + confirm |
| Model row + picker push, with query | Model row → `ModelPickerView` |
| Other providers rows with status | Providers rows (status from `RowStatus`) |
| Provider key: paste/save (auto-check), Check Key, detail line, Get a key link, Delete Key | KeyScreen (Remove Key) |
| Custom Endpoint row: name or "Not set" | custom row: name or "Add Custom Server" |
| Custom form: Name, Format, Base URL, key, saved-key footer, model picker/ID, Load Models, details, images, Save, Remove, errors | Custom server form (renamed per spec) |
| Brave key: paste/save/error, saved state, Clear Key + confirm, dashboard link, footer | Tools → Web Search → KeyScreen (Remove Key) |
| Acknowledgements | About → Acknowledgements |
| Version + 7-tap unlock, toast, haptic, VO announcement | About → Version |
| Developer: Share All Runs (+ "Nothing to Share" alert), Build Status, Run Eval (key-gated + footer), Lab, Background Spike, Framework Probe | About → Developer screen |
| Hide Developer Tools toggle | button at the bottom of Developer (pops to root) |
| Close button | root toolbar |
| Scenes opening a Developer tool | `settingsPath` into Developer |

## Risks
1. `BuildStatusView` may have been built as a sheet, with its own stack or close button. Pushed, it could show a double navigation bar.
2. Hiding the back button to get the discard prompt also turns off swipe-back on the custom form, but only while it has unsaved changes. Accepted.
3. With 5 sections and 2 footers, the root may not fit on one iPhone screen at default size. If `settings-locked` overflows, raise it rather than cutting footers.
4. The signing scenes need demo `RuntimeServices` state, which may need a small injection seam.
5. `maskedSuffix` reads the Keychain. It is cached per appear, so there is no read on every render.
6. Moving the scenes changes the names the scripts use. Grep `scripts/` for `-ui-demo settings` and `-providers-demo` before deleting the old scenes.

## Questions the spec doesn't settle (defaults the plan uses)
1. The table has no row for "checking" or "check failed". Default: "Checking…" with a spinner, and "Check Failed" in orange with `exclamationmark.triangle.fill`. Without them two of today's states would be lost.
2. Save is disabled while the form is invalid, so a failed Save can no longer reveal errors. Default: errors appear live under each field the user has changed. "Field errors appear under their field" still holds.
3. "Custom server with invalid settings" is undefined. Default: the saved config no longer validates. A rejected key or a failed fetch uses the normal rows.
4. Where today's detail text goes (the "updated 5 min ago" time, the offline reason, the failure message). Default: a caption inside the masked-key row, so the row still never moves.
5. Brave's masked-row status. Default: "On", matching the root row.
6. Remove Key appears only when a key is saved.
7. Anthropic has no "Get a key" link today. Default: the Anthropic console's API-keys page, with the URL checked by research before use.
8. Save needs dirty **and** valid. An unchanged saved config cannot be re-saved.
9. Testing an unsaved Anthropic draft goes away, because Check needs a saved key per the spec. Anthropic Save stays as it is today, with no automatic check. Flagging in case Evan wants Save to auto-check, as the other providers do.

## Resolved (orchestrator)
- **Q1:** Yes. "Checking…" with a spinner, and "Check Failed" in orange with a warning icon.
- **Q2:** Yes. Errors show live under each field the user has edited. Preset scenes show all errors.
- **Q3:** Yes. "Needs Attention" appears only when the saved config no longer validates.
- **Q4:** Yes. The detail text goes in a caption inside the masked-key row.
- **Q5:** The status on Brave's masked-key row is "Saved". The root Web Search row still says "On".
- **Q6:** Yes. Remove Key appears only when a key is saved.
- **Q7:** Add the Anthropic link only after checking the current console API-keys URL against Anthropic's docs. If it can't be confirmed, leave the link out.
- **Q8:** Yes.
- **Q9:** Keep Anthropic Save without an automatic check. A check costs an API request, and Evan wants credits used conservatively. Check needs a saved key.
- **Icons:** Use the plan's table. No brand logos.
