# Get the iOS SDK from Apple, on device

Status: approved by Evan, 2026-12-09

## Why
A public release can't ship Apple's SDK files: the Xcode licence forbids redistributing them. The user gets them from Apple with their own Apple ID, and the app downloads only the slices of Xcode that hold the files it needs.

Measured on Xcode 27.2: we need 2,932 SDK entries, which sit in 157 of the 620 pbzx chunks. That is about 302 MB compressed, fetched as 61 HTTP Range requests, instead of 2.0 GB. Apple's CDN returns 206 for Range requests sent with the signed-in session cookie. Linking without the stubs was rejected because it saves only 23 MB and adds device risk (SPIKE-stubless-link.md, on its branch).

## What the user sees
- **First run, or any time the SDK is missing:**
  - A "Get the iOS SDK" screen explains why the step exists ("Apple's developer files come from Apple, using your Apple ID"), the size (about 300 MB) and the free storage it needs.
  - Building and the agent's build tools are disabled until the step is done. Browsing projects and editing stay available.
- **Sign in:**
  - An in-app web view opens developer.apple.com, where the user signs in, including 2FA. A free Apple ID works.
  - The app reads only Apple's download-session cookie, from the web view's cookie store, and keeps it in memory only. It never stores or logs the cookie.
- **Download:**
  - Shows progress (MB of the total) and can be paused or cancelled. A download that is interrupted, by the app being killed or by a network drop, resumes at chunk granularity.
  - It needs roughly 1.5× the download size free while it runs.
- **Errors:**
  - Plain messages for: session expired (sign in again), the Apple agreement isn't accepted (open the page), no network, not enough storage, and a checksum mismatch (retry).
- **Alternative, the Mac import:**
  - "Import from a Mac" accepts a slice zip made by `scripts/make-sdk-slice.py` from the user's own Xcode. It runs the same per-file checksum verification as the download.
- **Settings → Signing & Runtime:** an "iOS SDK" row shows the version and size, and offers Re-download and Delete.

## How it works
- **Index (per Xcode release):**
  - It is built once on a Mac with `scripts/spikes/xip_range_probe.py --full-scan`, promoted into `scripts/sdk-index/`.
  - It is published next to the sideload source at a pinned URL, and the app also bundles a copy.
  - Contents:
    - the .xip URL and total size, and the xar Content offset;
    - for each needed chunk, its offset, compressed and uncompressed size, and whether it's raw;
    - for each needed entry, its path, kind (file, dir or symlink), link target, its chunk and byte offset within the decompressed run, its size and its sha256.
  - It holds no Apple file content. It is signed by the same pipeline that publishes the source, or at least served over HTTPS and pinned by hash in the app.
- **Fetch:**
  - Downloads use URLSession Range requests, with at most 4 in flight. Adjacent needed chunks are merged into a single request.
- **Decode:**
  - Each pbzx chunk is an independent xz stream; raw chunks are copied as-is. The xz decoder is vendored liblzma (public domain).
  - Each decompressed run is parsed as odc cpio. Only the indexed entries are written, so memory stays bounded: one chunk, about 16 MB, at a time.
- **Transform:**
  - The arm64 `.tbd` target rewrite, a port of `add_arm64_to_tbd_targets`, is applied at extraction.
  - Each file's sha256 is verified against the index.
- **Layout and switch-over:**
  - The SDK is written to `Application Support/SDK/iphoneos-<sdkversion>/`, then swapped in atomically by renaming a staging dir.
  - BuildArgs and Runner read the SDK path from one SDK locator instead of from the bundle.
- **The IPA:** stops bundling `SDK/iphoneos`. The simulator slice stays dev-only.
- **Versioning:**
  - The toolchain is pinned to one SDK version (27.2). The app knows which index matches its toolchain.
  - When a future app update bumps the toolchain, the app asks the user to fetch the new SDK and deletes the old one afterwards.

## Out of scope
- Keeping more than one SDK version installed.
- The simulator SDK on device.
- Downloading in the background with a BGTask. Downloads run in the foreground only, though the screen can lock.

## Testing
- **EditRunKit unit tests** run against a synthetic .xip and index served by a local Range server:
  - chunk merge;
  - resume after interruption;
  - cpio extraction across chunk boundaries;
  - symlinks;
  - a checksum mismatch;
  - an expired session (403 or a redirect to login);
  - insufficient storage;
  - the atomic swap.
- **End-to-end on the Mac:** use the real Xcode_27.2.xip served locally. Extract, then compare the result to `work/dist/slice/iphoneos` byte for byte.
- **Device:** Evan's batch test covers sign-in, the real download, and the first build.

## Open questions
- Index hosting: the sideload R2 bucket now, or the public repo's GitHub Pages later. This is decided with the public-release hosting work.
