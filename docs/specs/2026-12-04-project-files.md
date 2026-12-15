# Project files: assets the agent can write or download

Owner: Evan. Created 2026-12-04. Built in parallel with `docs/specs/2026-12-04-more-frameworks.md`.

## Goal
A project can hold non-Swift files (images, JSON, CSV, audio, video, fonts and Core ML models). They are copied into the guest app so its code can load them with `Bundle.main`. The agent can write these files or download them.

## Decisions (Evan, 2026-12-04)
- **Downloads from any https URL**, capped at 10 MB per file and 50 MB per project. Each download is shown in the chat log.
- **No image generation.** The agent writes text and data files itself, and draws graphics in SwiftUI code.
- **No shell tool.**

## Design
1. **Project model.** `Project` gains `assets`, stored in `<project>/Assets/`. Old projects decode with no assets.
   - **Name rule:** a flat name with no folders: `^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$`.
   - **Allowed extensions:** png, jpg, jpeg, gif, heic, webp, json, txt, csv, md, mp3, m4a, wav, caf, mp4, mov, ttf, otf, pdf, mlmodel.
   - Names are case-insensitively unique and can't clash with Swift file names.
2. **Agent tools.**
   - **`write_asset(name, contents, encoding)`**, where `encoding` is `text` or `base64`. Each call is capped at 1 MB after decoding. It overwrites an asset of the same name.
   - **`download_asset(url, name)`:**
     - **Allowed URLs:** https only. These hosts are rejected: localhost, `.local`, IP literals in private, loopback or link-local ranges, and hostnames that resolve to those ranges (DNS is checked before connecting). Redirects are followed at most 3 times, each re-checked the same way.
     - **Size limits:** the transfer is streamed and aborted past 10 MB, or past the project's 50 MB total. A failed or aborted download leaves no file.
     - **Timeout:** 60 s.
     - **Content check:** a light check that the file's magic bytes match the extension for images, audio, video and PDFs. A mismatch is an error result.
     - **Request privacy:** no cookies, credentials or user data are sent, and the User-Agent is generic.
   - **Existing tools:**
     - `list_files` shows assets with their sizes.
     - `read_file` reads text assets (txt, json, csv, md), capped at 64 KB.
     - `delete_file` removes assets.
   - **Caps:** at most 10 downloads per request. Downloads count as tool calls.
3. **Build.**
   - `GuestPackager` copies `Assets/*` into the root of the guest `.app`, so `Bundle.main.url(forResource:withExtension:)` works.
   - Changing only assets repackages and re-signs without recompiling.
   - Fonts need registering at run time; the guide tells the agent to use `CTFontManagerRegisterFontsForURL`.
   - Core ML: an `.mlmodel` is compiled at run time in the guest with `MLModel.compileModel(at:)`, again by prompt guidance. This depends on the frameworks spec.
4. **Agent prompt.** One short section covering:
   - what assets are and how to load them (`Bundle.main`, `UIImage(named:)`, `Image(uiImage:)`, `JSONDecoder`, `AVPlayer`);
   - prefer drawing simple graphics in SwiftUI over downloading;
   - only download from sources the user named, or from well-known public-domain or permissively licensed sources;
   - mention each download in the summary.
5. **UI.**
   - The project's file list gains an **Assets** section with name, size and a thumbnail for images. Deleting by swipe has a confirmation.
   - The agent log shows rows like "Downloaded photo.jpg (1.2 MB) from upload.wikimedia.org" and "Wrote data.json (4 KB)".
6. **Records.**
   - `agent.json` gains per-request `downloads: [{host, bytes, name}]` and `assetsWritten`.
   - The run record lists the assets packaged and their total bytes.

## Out of scope
- Importing files from the Files app or Photos by the user (a follow-up).
- Asset catalogs, app icons from images, image generation, folders in Assets, and compiling `.mlmodelc` at build time.

## Verification
- **Unit tests (EditRunKit):**
  - name and extension validation, including the rejected cases;
  - the project decodes with and without assets;
  - `write_asset` with text and base64, the 1 MB cap and bad base64;
  - `download_asset` with a fake fetcher, covering:
    - URL rejection (http, localhost, private IP literals, `.local`, a hostname resolving to a private IP);
    - a redirect to a rejected host;
    - aborting past 10 MB and past the 50 MB project cap, leaving no partial file;
    - a magic-byte mismatch;
    - the 11th download giving the cap error;
  - `list_files`, `read_file` and `delete_file` on assets;
  - the packager copies assets, and an asset-only change skips compiling;
  - old `agent.json` and thread files decode.
- **Simulator:**
  - The scripted agent e2e writes `data.json`, downloads a tiny image from a local test fixture served through the fake fetcher, and the guest code loads both from `Bundle.main`. The verdict checks the packaged `.app` contents.
  - One real download smoke of a small public-domain image over https, with no Claude call.
- **Live (Haiku, within budget):** "make a flashcard app with a JSON deck". The agent writes the JSON as an asset and loads it.
- **Device (Evan):** ask for an app that uses a downloaded image or sound. Check it works and the Assets section shows it.
- **Done:** a docs/history/RESULTS.md section covering the smoke, the cost and the device verdict.
