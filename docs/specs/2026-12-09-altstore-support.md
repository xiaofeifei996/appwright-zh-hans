# AltStore Classic support, equal to SideStore

Status: approved by Evan 2026-12-09.

## Goal
Appwright installs and works the same way through AltStore Classic as through SideStore. That covers four things: importing the signing certificate, the wording on screen, exporting built apps, and the install source.

## Not supported
**AltStore PAL.** It installs only Apple-notarized apps, and Apple would not notarize an app that runs guest apps. EU users can install AltStore Classic through PAL, and then install Appwright through Classic. The help copy says this in one line.

## Certificate import
The Signing & Runtime screen offers three import options:
1. **Import from SideStore.** Unchanged: `sidestore://certificate?callback_template=…`.
2. **Import from AltStore.** New. It opens `altstore-classic://certificate?callback_template=…` with the same `appwright://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)` template, the same one-use gate and the same parser. This mirrors LiveContainer's `LCSettingsView`.
   - If the scheme can't be opened, the message is "Couldn't open AltStore. Update to the latest AltStore Classic, or import a .p12 file instead."
   - Whether released AltStore builds support this route is **unverified until a device test**.
3. **Import .p12 File.** New. It opens a file importer for `.p12`/`.pfx` files, then asks for the password in a secure field.
   - The p12 goes through the same validation and Keychain store as the callback path.
   - The password is never logged or persisted outside the Keychain item.
   - A wrong password or an invalid file shows an inline error.

**Ordering:** the store that installed Appwright is listed first. It is detected at runtime from UTTypes `io.sidestore.Installed.<bundleId>` and `io.altstore.Installed.<bundleId>`, then from `canOpenURL`. The file option is always last.

**Keychain:** the account name changes from `"sidestore"` to a neutral `"signing"`. An existing item migrates on first read, so current users keep their certificate.

## Info.plist
Add `altstore-classic` and `altstore` to `LSApplicationQueriesSchemes`, next to `sidestore`. Register a UTType for the p12 import only if the file importer needs it.

## Wording
- Store-neutral copy everywhere SideStore is named today. The inventory: `SigningRuntimeView`, `PipelineNoticeView`, `ExportToSideStoreSheet`, `ExportHandoff`, `AppsHomeView`, `ProjectView`, `CertificateImportGate`, `CertificateCallback`, `LaunchStatus`, `GuestLaunchRecord`.
- Where an instruction depends on the store, name the detected store and fall back to "SideStore or AltStore". Examples:
  - "Reinstall Appwright via SideStore" becomes "Reinstall Appwright from SideStore or AltStore".
  - The export handoff says "Share → AltStore" when AltStore installed us.
- Rename the export types to store-neutral names (`ExportToStoreSheet`, etc.). The behavior is unchanged: `UIDocumentInteractionController` already lets the user pick either store.

## Distribution
- The IPA filename drops the `-sidestore` suffix (`Appwright-0.40-40.ipa`).
- Update comments in `build-device-ipa.sh`, `package-ipa.sh` and `docs/sideload.md` to cover both stores.
- `source.json` is unchanged. It is already in the AltStore format, and `downloadURL` points at the IPA, which Classic accepts. `marketplaceID` is not needed for Classic.
- The publish summary prints `altstore://source?url=…` next to the SideStore add-source link, for the owner's eyes only. Never echo the URL in logs, per the existing publish rules.

## Unchanged
- `SIDESTORE_TEAM_ID` / BGTask identifiers: the build-time team ID is the owner's. Rename the setting to `SIGNING_TEAM_ID`. Runtime derivation already handles the appended team ID.
- Guest signing (ZSigner with the imported p12).
- LiveContainer vendored code. LiveContainer already knows both app groups.

## Testing
- **Unit tests in EditRunKit:**
  - The callback URL builder for both stores.
  - Store detection order, driven by injected UTType and canOpenURL checks.
  - p12 file import: valid, wrong password, not a p12.
  - Keychain account migration from `"sidestore"` to `"signing"`.
  - The copy helper picking the detected store's name.
- **Screenshots:** the Signing & Runtime screen with SideStore detected, AltStore detected, and neither, plus the password prompt. Each in light, dark and AX5.
- **Regression:** the existing e2e scripts pass.
- **Device test (Evan, batch):**
  - Install s40 via AltStore Classic.
  - Import from AltStore.
  - Import a .p12 file.
  - Run a guest app.
