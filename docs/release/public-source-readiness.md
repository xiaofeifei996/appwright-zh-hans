# Public AltStore/SideStore release — readiness (2026-12-09)

## Blockers (decisions needed)

1. **Apple SDK slice ships in the IPA.** About 121 `.tbd` files plus about 3k headers and `.swiftmodule` files from iPhoneOS.sdk (`scripts/bundle-resources.sh:23`).
   - The Xcode/SDK licence forbids redistributing "the Apple Software… in whole or in part" (apple.com/legal/sla/docs/xcode.pdf).
   - Options:
     - a. Ship it anyway. Accept the risk, citing precedent from the jailbreak/Theos community, which publicly hosts SDKs. Fastest, but the legal exposure rests on the studio's name.
     - b. The user supplies the SDK. The app ships with no SDK. A first-run import takes a slice the user makes from their own Xcode, using a script or a small Mac helper we publish. Clean, but it adds setup friction, and SideStore users usually have a computer anyway.
     - c. A hybrid: ship only the open-source parts (the Swift stdlib modules, Apache-2.0) and import the rest. In practice this is option b, because SwiftUI and UIKit interfaces are required.
2. **The AGPL-3.0 source offer.** The app is AGPL because LiveContainer is AGPL, which requires a public corresponding-source repo.
   - Needs: a public repo (no remote exists today), a source link in Settings → Acknowledgements and in source.json, and the LLVM/Swift patches published.
   - Locks out a future closed App Store build unless LiveContainer is removed.
   - Before going public, clean the repo of tracked `work/`, `docs/sim-runs` and screenshots.
3. **No README or privacy policy.**
   - Prompts, project files and tool results go to the provider the user picks. `read_page` fetches URLs. Brave Search is used if a key is set. There is no telemetry. Keys are kept in the Keychain on this device only.
   - The policy needs to say all of this.

## Should-fix

4. **source.json.** Add the top-level `identifier` (required by current AltStore/SideStore), `website`, `description`, `localizedDescription`, `screenshots`, and a `news` item for the launch. Prune the 41 internal versions to one public 1.0.
5. **Hosting.** Serve it from a custom domain (e.g. apps.blackpaw.studio), not `pub-*.r2.dev`. GitHub Pages or R2 both work.
6. **Team ID** `52M9C6892K` is hardcoded in project.yml and Info.plist BG-task IDs. Check that a different user's install (SideStore appends their own team ID) still schedules background tasks.
7. **First run.** Add onboarding for users with no API key. Document the JIT, multitask-mode and certificate-import setup, and that AltStore PAL is not supported.
8. **Release hygiene.** Guard the remaining launch-arg reads with `#if DEBUG` (6 sites). Confirm the E2E files are compiled out. Document `get-task-allow` on LiveProcess, which appears in appPermissions.
9. **Versioning.** Ship as 1.0 (1); keep the build number increasing.

## Nice-to-have

- Screenshots and a header image for the source page. Trim the 15 guest-facing usage strings if reviewers object.
- Ask the LiveContainer maintainers before listing; their README discourages closed third-party builds, and being open source covers that.
- List the source: SideStore Community-Source (GitHub ticket), awesome-altstore. AltStore's "Trusted Sources" has no public process.
- A Swift logo/trademark check on the name and icon (not researched).
