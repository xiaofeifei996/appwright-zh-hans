# Plan: AltStore Classic support (spec `docs/specs/2026-12-09-altstore-support.md`)

**Key findings that shape the plan**
- **p12 validation exists already.** `SigningCertificateValidator.validate` (`EditRunKit/Runtime/SigningCertificateValidator.swift:16`) uses an injected `readTeamId`; the live one is LiveContainer's ZSign/OpenSSL reader (`RuntimeServices.swift:44`). Reuse it: its `readTeamId` closure is the "injectable importer seam".
  - **Do not use `SecPKCS12Import`.** It rejects SideStore's export (errSecDecode, `docs/history/RESULTS.md:763-771`).
  - ZSign returns nil for both a wrong password and a non-p12 file. A cheap PFX shape check (below) tells them apart.
- **The gate and coordinator** (`CertificateImportGate`, `CertificateImportCoordinator`) already split claim → detached validation → `complete` → save. The file path reuses `complete()`.
- **The keychain is host-only** (`KeychainCertificateStore.swift`) and has no tests. Migration logic moves into EditRunKit behind a seam.
- **The vendored LiveContainer trimmed its store detection** (`LCUtils.h:6`). Nothing in the repo uses `canOpenURL`. Detection is new code that mirrors upstream (`UTType(identifier) != nil`).
- **`UTType.pkcs12` (`com.rsa.pkcs-12`) already covers .p12 and .pfx**, so no UTType registration is needed (answers the spec's "only if needed").
- **`publish.sh` never prints the source URL today**, and there is no "SideStore add-source link" in its output. See Q1.

## Steps
Each step is one commit. EditRunKit tests use Swift Testing under `host/EditRunKit/Tests/EditRunKitTests/Runtime/`. Targeted run: `cd host/EditRunKit && swift test --filter <Suite>`.

### 1. Store model + callback URL builder (EditRunKit)
- **Failing test:** `SigningStoreTests` / extend `CertificateCallbackTests`.
  - `importURL(for: .altStore)` equals `altstore-classic://certificate?callback_template=<encoded appwright://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)>`.
  - `.sideStore` stays byte-identical to today's URL.
  - The decoded template round-trips through `parse` for both stores.
- **Implement:**
  - `public enum SigningStore: String, CaseIterable, Sendable { case sideStore, altStore }` with `displayName`, `certificateScheme` (`sidestore`, `altstore-classic`), `installedTypePrefix` (`io.sidestore.Installed.`, `io.altstore.Installed.`), and `querySchemes` (`[sidestore]`, `[altstore-classic, altstore]`).
  - `CertificateCallback.importURL(for:callbackScheme:)`.
  - Parser unchanged.

### 2. Store detection (EditRunKit)
- **Failing test:** `StoreDetectorTests`, with injected `isTypeDeclared: (String) -> Bool` and `canOpen: (String scheme) -> Bool`.
  - SideStore UTType alone → `.sideStore`. AltStore UTType alone → `.altStore`.
  - Both UTTypes → SideStore (same order as upstream LiveContainer).
  - No UTType, only canOpen `altstore-classic` → `.altStore`.
  - Nothing → nil.
  - The UTType probe gets `prefix + bundleId` built from the injected runtime bundle ID, team-ID suffix included.
  - `importOptions(detected:)` returns the detected store, then the other store, then `.file`. With nothing detected: SideStore, AltStore, File.
- **Implement:** `StoreDetector` struct (pure) and `CertificateImportOption` enum `{ store(SigningStore), file }`.

### 3. Copy helper (EditRunKit)
- **Failing test:** `StoreCopyTests`.
  - `storeName(nil)` == "SideStore or AltStore"; `storeName(.altStore)` == "AltStore".
  - `reinstallHint(nil)` == "Reinstall Appwright from SideStore or AltStore".
  - `shareHint(.altStore)` contains "Share → AltStore".
  - `openFailed(.altStore)` == the spec's exact string ("Couldn't open AltStore. Update to the latest AltStore Classic, or import a .p12 file instead.").
  - `retryHint(store)` gives "Tap Import from X again".
- **Implement:** `StoreCopy` namespace of pure functions. Views and `RuntimeServices` use only this for store-dependent text.

### 4. Keychain account migration (EditRunKit + host adapter)
- **Failing test:** `CertificateKeychainTests`, with an in-memory `FakeKeychainItems`.
  1. Only legacy `"sidestore"` exists → `load` returns the cert, the item now lives under `"signing"`, and legacy is deleted.
  2. Both exist → `"signing"` wins and legacy is removed.
  3. Neither → nil.
  4. Writing `"signing"` fails → `load` still returns the legacy cert and legacy is **kept**.
  5. `delete()` removes **both** accounts, so a removed certificate can't come back through migration.
  6. `save` writes `"signing"` only.
  7. A corrupt legacy plist → throws `CorruptItem`, nothing deleted.
- **Implement:**
  - EditRunKit: `protocol KeychainItems: Sendable { read(account:), write(account:data:), remove(account:) }`.
  - EditRunKit: `CertificateKeychain: CertificateStore`, which owns the plist encode/decode (moved out of the host), the accounts `signing`/`sidestore`, and the migration on `load`.
  - Extend `CertificateStore` with `load`/`delete`.
  - Host: `KeychainCertificateStore` becomes a thin `SecItemKeychainItems` (same service, `WhenUnlockedThisDeviceOnly`). Its `write` treats `errSecDuplicateItem` from Add as a retry-Update, because the LiveContainer provider and the launcher can both call the first `load` at once.

### 5. p12 file import (EditRunKit)
- **Failing test:** extend `CertificateImportCoordinatorTests` with a stub `readTeamId` and a fake store. Use `SideStoreCertificateFixture` as the valid p12.
  - **valid:** `.imported(teamId)` and the store is saved.
  - **wrong password:** the stub returns nil → `.rejected(.openP12)`, the store is untouched, and the message says "wrong password or damaged file".
  - **not a p12:** PNG or random bytes → `.rejected(.notP12)` and the validator is **never called**.
  - **empty file** → `.notP12`. **Over the size cap** (256 KB) → `.fileTooLarge`.
  - **disarms the gate:** `arm()` → `importFile` → callback URL gives `.ignored(.notPending)`.
  - **redaction:** no rejection's `errorDescription` or `stage` contains the password or base64.
- **Implement:**
  - `PFXShape.looksLikePFX(_ data:)`: DER `SEQUENCE` (0x30, valid length) followed by `INTEGER 3`. It is a structural pre-check only. ZSign still decides.
  - `CertificateImportCoordinator.importFile(_ data: Data, password: String) async -> CertificateImportOutcome`: disarm, shape/size check, detached `validate`, `gate.complete`. It shares `isImporting`.
  - New rejection cases `.notP12` and `.fileTooLarge`.
  - Make all `CertificateImportRejection` / `CertificateCallbackError` copy store-neutral ("The signer couldn't open the certificate with that password.").

### 6. Host wiring (no new logic; build-verified)
- **`RuntimeServices`:**
  - At init, `installingStore = StoreDetector(live probes).detect()`. Live probes: `UTType($0) != nil`, and `UIApplication.shared.canOpenURL` for the scheme. The bundle ID is `Bundle.main.bundleIdentifier`.
  - `importOptions`.
  - `beginImport(_ store: SigningStore)` remembers `armedStore`, so the expiry message names it. Failure copy comes from `StoreCopy.openFailed`.
  - `importFile(data:password:)` logs the stage only, through the existing `Logger` pattern.
- **`host/project.yml`:**
  - `LSApplicationQueriesSchemes: [sidestore, altstore-classic, altstore]`.
  - `SIDESTORE_TEAM_ID` → `SIGNING_TEAM_ID` at :18 and :126.
  - Run `xcodegen generate` and check that the `host/Info.plist` diff (lines 8 and 42) shows only these keys.
- **Comments:** `ContinuedProcessingTaskRunner.swift:75` and the file header comments.

### 7. Signing & Runtime UI (TDD-exempt: UI)
- **`SigningRuntimeView`:**
  - Renders `importOptions` in order: "Import from SideStore", "Import from AltStore", "Import .p12 File…".
  - Adds one help line about AltStore PAL.
  - Shows the store-aware copy from `StoreCopy`.
- **`.fileImporter(allowedContentTypes: [.pkcs12])`:**
  - Read the file under `startAccessingSecurityScopedResource`, through a bounded read (size cap before loading).
  - Then present the password sheet:
    - `SecureField`, `.privacySensitive()`, autocorrect and autocapitalization off.
    - The error shows inline in the sheet.
    - Clear the `@State` data and password on success, cancel and dismiss.
    - Never copy the file into the app container.
- **`SettingsDemo.Scene` gets new scenes:** `signing-store-sidestore`, `signing-store-altstore`, `signing-store-none`, `signing-p12-password`, `signing-p12-error`.
  - The demo injects `installingStore` and `importOptions`; there is no live probing in demos.
  - Add the scenes to the default `SCENES` in `scripts/sim-settings-screens.sh:14-17`.

### 8. Copy sweep + export renames (TDD-exempt: copy/rename)
- **Copy:** `PipelineNoticeView:28,77-79`, `ProjectView:225`, `AppsHomeView:149`, `LaunchStatus:40`, `GuestLaunchRecord:26` (doc comments), `ExportHandoff.swift:6` (its text takes a `SigningStore?`), and `ExportHandoffViews`.
- **Rename:** `git mv ExportToSideStoreSheet.swift ExportToStoreSheet.swift` and rename the types (`ExportToStoreSheet`, plus any `*SideStore*` export types).
  - Keep accessibility identifiers, or update `sim-export-e2e.sh` / `ExportE2E.swift` in the same commit.
  - Button label: "Export to SideStore or AltStore…" (see Q3).
- **Demo scene:** `export-sheet-altstore`, added to `scripts/sim-export-screens.sh`.
- **Check:** `grep -rn "SideStore" host/Sources host/EditRunKit/Sources`. Every remaining hit is a store-specific name or a reviewed comment.

### 9. Distribution
- **`scripts/build-device-ipa.sh:3,18`:** the IPA is `$APP_NAME_SAFE-$TAG.ipa`. Update the comments in `build-device-ipa.sh`, `package-ipa.sh` and `docs/sideload.md` to cover both stores.
- **`scripts/sideload/publish.sh:5,31`:** consume the new name.
- **Q1:** there is no add-source link to sit next to yet; see Q1 for how to handle the AltStore link.
- **Never** print `$BASE`, the prefix, or any URL that contains them.
- `source.json` unchanged.

### 10. Review + gate
1. **Review.** Dispatch `review.security` on steps 4–6 (Keychain, p12, password handling) and `review` on the rest.
   - **Severity bar:** fix any leak of secret material, any lost certificate, and anything a real user can hit. Record the rest as accepted risks.
   - Per memory, cap the `review.security` timeout and fall back to an Opus review if it stalls.
2. **Load check.** `uptime`: run targeted checks only if the load is above ~30.
3. **Full suite** (background): `heavy swift test --package-path host/EditRunKit`.
4. **Screenshots** (background): `scripts/sim-settings-screens.sh` (all default scenes, including the 5 new ones, in light/dark/AX5) and `scripts/sim-export-screens.sh` (including `export-sheet-altstore`). Inspect every PNG against the HIG before posting (memory).
5. **E2E:** every `scripts/sim-*-e2e.sh`, `sim-export-e2e.sh` first.
6. **IPA naming dry run:**
   - `df -h /System/Volumes/Data` first.
   - `scripts/build-device-ipa.sh s40`, in the background, **without** an outer `heavy` (it self-queues), then assert `work/dist/Appwright-s40.ipa` exists. That build output comes from the tag (`Appwright-s40.ipa`), not the `Appwright-0.40-40.ipa` the spec wrote (Q5).
   - `SIDELOAD_PUBLIC_BASE=https://example.invalid/fakeprefix scripts/sideload/publish.sh s40 "dry" --dry-run`: it must find the new IPA and print `source.json` with the fake base only.
   - Never run the dry run with the real `public_base`: `--dry-run` prints `source.json`, which contains it.
   - Move any old `*-sidestore.ipa` out of the way first so a stale file can't satisfy the check.
7. **Cleanup:** simulators, the `.xcarchive`, and stray `/tmp` DerivedData.

Publishing s40 stays with the orchestrator and Evan's approval. It is never done by a dispatch.

## Risks
- **AltStore's `certificate` route is unverified.** If AltStore opens but ignores the route, the gate expires after 5 min with the store-named retry message. The file import is the fallback; Evan's device test decides.
- **UTType probe semantics.** Unclear whether `UTType(id)` is non-nil only when the store injected `UTExportedTypeDeclarations`. Fallback probe: read `Bundle.main.infoDictionary["UTExportedTypeDeclarations"]`. Verify on device.
- **SideStore may also answer the `altstore` scheme.** canOpen therefore checks SideStore's schemes first. With both stores installed and no UTType, SideStore wins.
- **ZSign may accept a malformed p12** that passes the shape check, giving a confusing message. Acceptable: the save still needs a team ID.
- **Migration under concurrent first `load`** is handled by update-or-add and idempotent migration. A crash between write and delete leaves both items; the next load cleans up.
- **Passwords can stay in memory** briefly in SwiftUI `@State` and the plist buffer. Accepted: same as the callback path today.
- **The rename touches e2e identifiers.** Keep IDs stable to avoid churn.

## Open questions (not settled by the spec)
1. **AltStore add-source link in `publish.sh`.** The spec says to print it "next to the SideStore add-source link", but no such link is printed today, and the publish rule forbids echoing the URL. Recommendation: a separate owner-run `scripts/sideload/print-source-links.sh` that prints both `sidestore://source?url=` and `altstore://source?url=`. It refuses unless stdout is a TTY, and publish.sh only mentions that the helper exists.
2. **Pipeline-notice "Import from SideStore" button.** Recommendation: label it with the first import option. It arms that store's import directly when a store is detected, and otherwise opens Signing & Runtime.
3. **Export menu label.** "Export to SideStore or AltStore…" is long. Alternatives: the detected store name, or "Export IPA…" when a store is detected.
4. **Empty p12 passwords.** Allowed? Some exports use them. Recommendation: allow.
5. **IPA filename.** The spec's example is `Appwright-0.40-40.ipa`, but the script names files by tag (`Appwright-s40.ipa`). Recommendation: keep tag-based naming and just drop the suffix.

## Resolved (orchestrator)
- **Q1:** No source-link printing at all. Evan adds the source manually in AltStore. Drop the add-source link part of the spec; `publish.sh` output is unchanged apart from the IPA name.
- **Q2:** Yes. The pipeline-notice button arms the detected store's import directly, or opens Signing & Runtime when no store is detected.
- **Q3:** "Export to <detected store>…". When no store is detected, "Export IPA…".
- **Q4:** Allow empty p12 passwords.
- **Q5:** Keep tag-based IPA names; drop only the `-sidestore` suffix.
- **Review:** `review.security` uses a capped timeout, falling back to an Opus `review`.
