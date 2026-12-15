# Outreach drafts (not sent)

## 1. LiveContainer maintainers: GitHub Discussion on LiveContainer/LiveContainer

**Title:** Appwright: an open-source (AGPL) app that embeds LiveContainer to run user-built SwiftUI apps

Hi! I've released Appwright, an iOS app that compiles SwiftUI projects on the device and runs them through an embedded LiveContainer runtime. It's open source under AGPL-3.0, the same licence as LiveContainer:

- Source: https://github.com/blackpaw-studio/appwright
- Our LiveContainer changes are listed in `vendor/LiveContainer/PATCHES.md`, and the upstream commit is pinned in `UPSTREAM.md`.
- The SideStore source is https://apps.blackpaw.studio/source.json.

Your README asks third-party builds to stay open, which is why I'm posting here before I list the source anywhere. If you'd like anything changed (attribution, naming, how we describe LiveContainer), or you'd rather we upstream some of the patches, I'm happy to do it.

Thanks for LiveContainer. Appwright wouldn't exist without it.

## 2. SideStore Community-Source: issue on the SideStore community-source repo

**Title:** Add source: Appwright (Blackpaw Studio)

- **Source URL:** https://apps.blackpaw.studio/source.json
- **Identifier:** studio.blackpaw.source
- **App:** Appwright 1.0. It builds SwiftUI apps on iPhone and runs them in-app via an embedded LiveContainer, with an optional AI agent that uses your own API key.
- **Source code:** https://github.com/blackpaw-studio/appwright (AGPL-3.0)
- **Privacy:** https://apps.blackpaw.studio/privacy.html. No account, analytics or tracking.
- **Notes:**
  - It needs iOS 17+. Background agent runs need iOS 26+ and a recent SideStore build (BG task identifier rewrite, #1475).
  - The app doesn't bundle any Apple SDK. Users download the iOS SDK from Apple in the app with their own Apple ID.

## 3. awesome-altstore: pull request adding one line

**Line, under the Developer Tools section, or the nearest match:**
`- [Appwright](https://apps.blackpaw.studio/source.json) – Build and run SwiftUI apps on your iPhone, with an optional bring-your-own-key AI agent. Open source ([GitHub](https://github.com/blackpaw-studio/appwright)).`

**PR body:** Adds the Appwright source. It's open source under AGPL-3.0, has no account or tracking, and needs no Apple SDK redistribution, because the SDK is downloaded from Apple in the app.
