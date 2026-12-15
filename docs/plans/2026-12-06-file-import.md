# Plan: import your own files (attachments, vision, add_to_app)

Spec: `docs/specs/2026-12-06-file-import.md`. If this plan and the spec disagree, the spec wins. Paths are relative to `host/EditRunKit/Sources/EditRunKit/` (`EK/`), its tests (`T/` = `host/EditRunKit/Tests/EditRunKitTests/`), or `host/`.
Unit command: `cd host/EditRunKit && swift test --filter <Suite>`. Full suite: `heavy swift test`, run in the background at the gate only.

## Decisions made while planning
- **Threads store references, never bytes.** There are two changes to `ContentBlock` (`EK/Agent/AgentMessage.swift:3-10`):
  - a new case `.attachment(AttachmentRef)`, where `AttachmentRef {name, kind: AssetKind, bytes: Int}` is Sendable and Equatable;
  - a fourth associated value on `.toolResult`, `attachment: AttachmentRef?`. Its default is nil, and the compiler finds every pattern match that needs updating.
- **No schema bump.** The codec writes `{"type":"attachment","name","kind","bytes"}`, plus an optional `"attachment"` key on `tool_result`.
  - New builds read every old thread.
  - Old builds throw `unknown block type` on a thread that has an attachment (`AgentThreadCodec.swift:184`). That is acceptable for a sideloaded app with no downgrade path; see risk 5.
- **Bytes are resolved in the runner, not in `ClaudeRequest`.** Each turn, `requestTurn` (`AgentRunner.swift:579`) builds the API copy in this order:
  1. `WebHistoryCompactor.compact`
  2. `AttachmentHistoryCompactor.compact`
  3. `AttachmentExpander.expand`
  
  The expander turns references into `.text` or `.opaque(JSONValue)` blocks; `.opaque` already passes through verbatim (`ClaudeRequest.swift:146`). Doing this in the runner means `ScriptedBackend.requests` shows the real image blocks, so tests and the e2e can assert on them. `self.messages` and the stored thread keep only references.
- **Encode once per request.** The expander memoizes the encoded JPEG by name, size and mtime for the life of the runner. Re-encoding every turn would cost CPU on each turn and could change the bytes, which would break the prompt cache.
- **Image fit.** Long edge ≤ 1568, `w*h` ≤ 1_150_000, never upscale, keep the aspect ratio, floor. The work goes through `CGImageSourceCreateThumbnailAtIndex` with `WithTransform` (applies EXIF orientation), `CreateThumbnailFromImageAlways`, and `MaxPixelSize` = the fitted long edge. Index 0 gives a GIF's first frame. The image is flattened onto white before JPEG (q 0.85), so transparent logos don't turn black. ImageIO is available in `swift test` on macOS (`Package.swift:5`: iOS 17 / macOS 14), so the real encoder lives in EK behind `ImageReencoding`.
- **Attachment names travel in the prompt text, not in extra blocks.** `AgentChatMessage.compose` gets an `attachments:` parameter and adds the line `Attached (in order): 1. IMG_0001.heic (image, 2.1 MB) …`. That keeps one block per attachment, as the spec says.
- **Block order in a user turn.**
  - Attachment blocks come first, then the composed text. The docs recommend images before text.
  - If the trailing user message already holds `tool_result`s, the new blocks go after them, because the API rejects text before tool results.
  - Add `AgentThread.appendingUserContent` beside `appendingUserText`.
- **Staging.** Each file is copied when it is picked, while security-scoped access is open, into `tmp/attachment-staging/<uuid>/`. That lets type, size and thumbnail checks run on the chip. On send, the files move into `<project>/Attachments/`. Removing a chip or dismissing the sheet deletes its staging folder. Dropping the security-scoped access right after the copy is safer than holding it until send.
- **Photos picker:** images only (`.images`). Video and audio come through Files.
- **The caption flag is set on the first send that has attachments**, so the caption is visible the whole time the first message is being composed. It sits behind an `AttachmentNoticeStoring` protocol with a `UserDefaults` conformance and is injected (the pattern from `EK/DeveloperToolsGate.swift`).
- **Send still needs text.** A message with attachments and no text is not sent.
- **Cap texts** follow the runner's pattern (`AgentRunner.swift:211-229`): `maxAttachmentViews = 10`, `maxAddToApp = 10`. Failed calls count, as they do for `lookUpDocs`.

## Claude API shapes (checked against the platform.claude.com docs: vision; tool use → handle tool calls)
User turn, with blocks in this order: attachments, then text.
```json
{"role":"user","content":[
  {"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"<base64>"}},
  {"type":"text","text":"Attachment data.json (json, 2.1 KB):\n<content>\n[Cut: showing 16 KB of 40 KB]"},
  {"type":"text","text":"Attachment clip.mp4 (video, 4.2 MB). You can't see inside it; add_to_app can copy it into the app."},
  {"type":"text","text":"Attachment logo.png is no longer available."},
  {"type":"text","text":"<composed prompt incl. Attached (in order): …>"}]}
```
`view_attachment` result for an image. `content` may be a string or an array of `text`, `image`, `document` and `search_result` blocks. `tool_result` blocks must come first in their user message.
```json
{"type":"tool_result","tool_use_id":"toolu_…","content":[
  {"type":"text","text":"IMG_0001.heic (image, 1456×819, sent as JPEG)"},
  {"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"<base64>"}}]}
```
Limits from the docs:
- Accepted types are jpeg, png, gif and webp. HEIC is not accepted, so we always send JPEG.
- 8000 px maximum, 10 MB base64 per image on the first-party API.
- With more than 20 images in one request, a stricter per-image dimension limit applies. Images in `tool_result`s and earlier turns count toward it.
- Our worst case for one request is 4 attachments plus 10 views = 14 images, because earlier requests' images are stubbed. That stays under 20.

## Steps
Order and parallelism:
- Steps 0, 1, 3, 4 and 10 can run in parallel.
- Step 2 needs step 1.
- Step 5 needs steps 2–4.
- Step 6 needs step 4.
- Step 7 needs steps 2 and 4.
- Step 8 needs steps 0 and 5–7.
- Step 9 needs step 8.
- Step 11 needs steps 8 and 10.
- Step 12 needs step 11.

**0. Split `AgentRunner.swift` (1157 lines). Mechanical, no behavior change.**
- Move `AgentLogEntry`/`Kind` (:5-45), `Caps` (:66-93) and `Progress` (:96-163) into their own files.
- Move `runCalls` and the runner-handled tool handlers (:626-923) into `AgentRunner+Tools.swift`.
- Test: none new; the existing suites are the guard. Verify: `swift test --filter AgentRunner`.

**1. Names and model** (`EK/Attachments/AttachmentName.swift`, `AttachmentRef.swift`, `AttachmentLimits.swift`).
- `AttachmentName.sanitize(_ original: String, taken: Set<String>) -> Result<String, AttachmentReject>`:
  - Characters outside `[A-Za-z0-9_.-]` become `_`, and runs of them collapse.
  - The extension is lowercased.
  - A leading `.` or `-` becomes `_`. An empty stem becomes `file`.
  - The stem is truncated so the whole name fits in 64 characters, keeping the extension.
  - Collisions are checked case-insensitively and get `-2`, `-3`, … before the extension.
  - The result must pass `AssetName.isPlainName` and `AssetKind(fileName:)`.
- `AttachmentLimits`: `maxPerMessage = 4`, `fileBytes = AssetLimits.downloadBytes`, `projectBytes = 50 << 20`, `textBlockBytes = 16 << 10`.
- `AttachmentReject` cases, each with a one-line `reason`: `.unsupportedType(ext)`, `.tooLarge(bytes)`, `.contentMismatch(expected)`, `.unreadable`.
- Failing test first: `T/Attachments/AttachmentNameTests`:
  - `IMG 0001.HEIC`→`IMG_0001.heic`;
  - `.hidden.png`, `ü✓.json`, a 200-character name, `a.PNG` vs `a.png` → `a-2.png`;
  - `x.exe`→unsupportedType.

**2. Attachment store** (`EK/Attachments/ProjectAttachmentStore.swift`).
- `init(directory:fileManager:)`, where the directory is `<project>/Attachments/`.
- `stage(from url: URL, originalName: String, into dir: URL) -> Result<StagedAttachment, AttachmentReject>`:
  - copies the file;
  - checks size and kind;
  - runs `MagicBytes.matches` on the first 16 bytes.
- `commit(_ staged: [StagedAttachment]) throws -> [AttachmentRef]`:
  - sanitizes against `list()`;
  - throws `.projectFull` past 50 MB and moves nothing in that case;
  - moves the files atomically.
- `list() -> [AttachmentRef]`, `read(name:limit:) throws -> Data`, `url(for:) -> URL?` (plain names only, otherwise nil), `totalBytes()`.
- Also extract the UTF-8-safe cut and its `[Truncated …]` note from `ProjectToolExecutor.readAsset` (:199-211) into `EK/Support/TextSlice.swift`. The 64 KB and 16 KB paths share it.
- Failing test first: `T/Attachments/ProjectAttachmentStoreTests`, in a temp dir:
  - an 11 MB file is rejected;
  - a `.png` holding JPEG bytes gets contentMismatch;
  - 50 MB + 1 throws projectFull and leaves nothing behind;
  - collisions across two commits;
  - `../x` → nil;
  - assets-quota isolation: `ProjectAssetStore.totalBytes()` is unchanged after commit.
- `TextSliceTests`: a cut inside a multibyte character, and the note text.

**3. Image re-encoding** (`EK/Attachments/ImageFit.swift`, `ImageReencoding.swift`, `ImageIOReencoder.swift`).
- `ImageFit.size(width:height:) -> (Int, Int)` is pure.
- `protocol ImageReencoding: Sendable { func jpeg(_ data: Data) throws -> EncodedImage }`, where `EncodedImage {data, width, height}`.
- Failing test first:
  - `T/Attachments/ImageFitTests`:
    - 4032×3024 → long ≤1568 and ≤1.15 MP;
    - 1000×1000 unchanged;
    - 8000×100 is limited by the long edge;
    - 1300×1300 is limited by pixel count;
    - property check over a grid of sizes.
  - `ImageIOReencoderTests`: inputs are generated in the test with CGContext (small sizes; 3000×2000 only for the fit case).
    - PNG with alpha → JPEG magic bytes, with a white corner pixel;
    - a 2-frame GIF → first-frame color;
    - an EXIF-rotated JPEG → dimensions swapped;
    - the committed fixture `T/Fixtures/Images/sample.heic` (made once with `sips -s format heic`, a few KB, 2000×1500) → JPEG within the limits;
    - garbage bytes → throws.

**4. Content model and codec** (`AgentMessage.swift`, `AgentThreadCodec.swift` :74-91 and :170-187, `validateStructure` unchanged).
- Failing test first: `AgentThreadCodecTests`:
  - round trip of a thread with `.attachment` blocks and an image `tool_result`;
  - a new fixture, `T/Fixtures/thread-with-attachments.json`, decodes;
  - the existing `interrupted-first-request-thread.json` and `thread-before-live-progress.json` still decode.
- `AgentThreadTests`: `appendingUserContent` puts new blocks after a trailing message's `tool_result`s.

**5. Expander and serializer** (`EK/Attachments/AttachmentExpander.swift`, `EK/Agent/Claude/ClaudeRequest.swift`).
- `AttachmentExpander(store:, reencoder:)`, a final class with a memo dictionary. `expand(_ messages: [AgentMessage]) -> [AgentMessage]`:
  - an image ref → an opaque image block;
  - a text ref → a 16 KB text block;
  - other kinds → the one-line text;
  - a missing file → `Attachment <name> is no longer available.`;
  - a decode failure → `Attachment <name> couldn't be read as an image.`;
  - a `.toolResult` with an image ref → an opaque `tool_result` whose content is the array shown above.
- Make sure `cache_control` is merged into an opaque last block (`ClaudeRequest.swift:129-134`).
- Failing test first: `T/Attachments/AttachmentExpanderTests`, with a fake `ImageReencoding` that counts calls:
  - each kind's shape matches the JSON above;
  - truncation note;
  - stub for a missing file;
  - two `expand` calls → one encode;
  - a test for the opaque `tool_result` with `is_error: false`.
- `ClaudeBackendTests`: the request JSON contains `"type":"image"` with `media_type` `image/jpeg`, and `cache_control` lands on an opaque last block.

**6. Image history stubbing** (`EK/Attachments/AttachmentHistoryCompactor.swift`).
- `compact(_:before requestStart:)` is pure.
- Before `requestStart`:
  - image `.attachment` blocks become `[Image <name> attached earlier; call view_attachment to see it again.]`;
  - an image `tool_result` loses its `attachment` and gets the same stub appended to its text.
- Text and other kinds are left alone (the spec says images only).
- Failing test first:
  - a two-request thread: only request 1 is stubbed;
  - running it twice gives the same output;
  - the current request is untouched.
- `AgentRunnerAttachmentTests` (step 8) asserts that the request has the stub while `runner.messages` keeps the reference.

**7. Tools, executor, prompt** (`AgentTools.swift`, `ToolValidator`, `ProjectToolExecutor.swift`, `AgentPrompt.swift`).
- Add `ToolCall.viewAttachment(name:)` and `.addToApp(attachment:, as:)`.
- Add definitions and validator cases. Names must be plain; `as` is optional.
- `ToolOutcome` gains `attachment: AttachmentRef?`.
- The executor gets `attachments: ProjectAttachmentStore` injected.
- `view_attachment`:
  - an image gives the text line plus the ref;
  - text up to 64 KB goes through `TextSlice`;
  - other kinds get an error that says to use `add_to_app`.
- `add_to_app`:
  - validates with `AssetName.validate(_:existingAssets:swiftFiles:)`;
  - enforces 10 MB per file and `AssetLimits.projectBytes` for the project total;
  - copies via `ProjectAssetStore.makeTempFile`/`commit`;
  - has the same assets-changed `Effect` as `write_asset`, so compiling is skipped.
- `list_files` gains an `Attachments:` section (`name — 2.1 MB, image`) or `(none)`.
- Prompt lines per spec §4:
  - attachments are references;
  - copy one with `add_to_app` only when the app needs it at run time;
  - load it with `Bundle.main`;
  - match a shown design;
  - `view_attachment` re-shows an image.
- Failing test first:
  - `ToolValidatorTests`: bad name, `../x`;
  - `ProjectToolExecutorAttachmentTests` (new file; the asset test file is 156 lines):
    - add_to_app over quota;
    - name clash with a Swift file;
    - `as` rename;
    - missing attachment;
    - image view returns the ref;
    - the listing section.
  - `AgentPromptTests`.
  - Regenerate `T/Fixtures/tool-specs-golden.txt`.

**8. Runner and chat** (`AgentRunner+Tools.swift`, `Caps`, `Progress`, `AgentChat.swift`, `AgentChatMessage.swift`, `AgentThread.swift`).
- Caps and progress:
  - `Caps.maxAttachmentViews = 10`, `maxAddToApp = 10`.
  - `Progress.attachmentViews` and `addedToApp` use `decodeIfPresent ?? 0`.
  - Count them in `runCalls` before calling `perform`.
  - Map `ToolOutcome.attachment` into `.toolResult(..., attachment:)` (:690).
- Wire both compactors and the expander into `requestTurn`. `AgentChat.makeRunner` injects the expander.
- Log kinds: `.viewedAttachment(name:)` and `.addedToApp(attachment:, asset:, bytes:)`.
- `AgentChat.send(_ prompt:, attachments: [AttachmentRef] = [], model:)` uses `compose(..., attachments:)` and `appendingUserContent`.
- `AgentRequestSummary.attachments` decodes as optional.
- If the one-shot `start(prompt:)` path is still reachable from the new-app flow, give it the same parameter. Confirm which path the flow uses.
- Failing test first: `T/Agent/AgentRunnerAttachmentTests`, modelled on `AgentRunnerWebTests` with `ScriptedBackend`:
  - the 11th view and the 11th add get the cap message;
  - progress survives resume;
  - the request has an image block; the second request has the stub;
  - log entries are emitted.
- `AgentChatAttachmentTests`: the user message has the attachment blocks first and the names line.

**9. Records and feed** (`AgentRunRecord.swift`, `AgentLogPresentation.swift` :163-251, `AgentRunFiles.swift:55`).
- Record fields, both optional with no schema bump: `attachments: [{name, kind, bytes}]?` (from the request's user message) and `addedToApp: [{attachment, asset}]?` (from log entries).
- Rows:
  - "Added data.json to the app" (with effect);
  - `view_attachment` gives a `.muted` row "Looked at IMG_0001.heic".
- The transcript prints `[attachment name (kind, size)]`.
- Failing test first: `AgentRunRecordTests`, `AgentLogPresentationTests`.

**10. Asset import for the Add button** (`EK/Assets/AssetImporter.swift`).
- `importAsset(staged:, originalName:, into: ProjectAssetStore, swiftFiles:) -> Result<String, AttachmentReject | ProjectAssetError>`:
  - sanitizes against the existing assets;
  - never overwrites (uses the `-2` suffix);
  - checks 10 MB, MagicBytes and the 50 MB asset quota.
- Failing test first: `T/Assets/AssetImporterTests`.

**11. Host UI** (styling only, so no TDD; noted). The logic lives in `EK/Attachments/AttachmentDraft.swift` and is tested first:
- `AttachmentDraft`:
  - add/remove;
  - 4 maximum (the 5th is rejected with "4 files per message");
  - per-chip `state: .ready | .rejected(reason)`;
  - `canSend` ignores rejected chips;
  - `showsNotice`.
- New `Sources/UI/AttachmentPicker.swift`:
  - paperclip `Menu` with Photos (`PhotosPicker`, `.images`, Data → staging with a name from the UTType, e.g. `Photo-1.heic`) and Files (`fileImporter`, the `AssetKind` UTTypes, `allowsMultipleSelection`; start the security-scoped access, copy, stop);
  - `AttachmentChips` row with a thumbnail (reuse the `AssetThumbnails` approach, `AssetsSheet.swift:129-156`), × button, and reject reason;
  - the caption.
- Changes to existing views and sessions:
  - `AgentChatSheet.promptBar` (:194-220) adds the picker and chips. Disabled while running.
  - `AgentPromptSheet` changes to `onStart(String, [StagedAttachment])`.
  - `AgentChatSession.send(_:attachments:)` (:246, :398-402) commits the staged files, then calls `chat.send`. A `projectFull` error shows as a one-line error and the text stays in the composer.
  - `AssetsSheet` toolbar gets an Add menu, disabled when `isLocked`, using `AssetImporter`.
  - The request card shows thumbnails from `AgentRequestSummary.attachments`, with a kind icon when the file is missing.
- Keep `AgentChatSession` (657 lines) from growing: put attachment logic in `Sources/Agent/AgentChatSession+Attachments.swift`.

**12. Demo scenes, e2e, screenshots.**
- `Sources/UI/UIDemo.swift` scenes:
  - `agent-chat-attachments` (2 ready chips plus 1 rejected, with the caption);
  - `agent-chat-attachments-seen` (no caption);
  - `assets-add-menu`.
- New `scripts/sim-attachment-screens.sh` (pattern: `sim-assets-screens.sh`) captures each scene in light, dark and AX5 (`simctl ui <udid> appearance` and `content_size accessibility-extra-extra-extra-large`).
- E2E: extend `host/Sources/AgentE2E.swift` (it already reads `packagedAssets()`, :264):
  1. Generate `shot.png` (CoreGraphics) and `data.json`, and stage and commit both.
  2. Send through `chat.send(_:attachments:)`.
  3. Script `view_attachment shot.png`, then `add_to_app data.json`, then write a guest that reads `Bundle.main.url(forResource:"data", withExtension:"json")` and prints its count, then build and run.
  4. `AgentE2EVerdict` asserts: the first request has 1 image block; `packagedAssets` contains `data.json` and not `shot.png`; the guest printed the count; `addedToApp == 1`.
  5. `scripts/sim-agent-e2e.sh` prints `attachments=` and `addedToApp=`.
- Verify:
  - `scripts/sim-agent-e2e.sh` passes;
  - screenshots are posted for review;
  - shut down and delete every simulator UDID booted for this step.

**13. Integration gate.** Check the load average first, then run in the background:
- `heavy swift test`
- `heavy scripts/build-device-ipa.sh`
- the e2e and screenshots

Then a fresh-context `review.security`: the change covers user files on disk, path names, and user content sent to the model. Add these bundle invariant tests:
- In the build caller that collects assets for `GuestBundleAssembler.assemble` (`BuildService` likely; confirm), a project with `Attachments/a.png` and `Assets/b.json` packages only `b.json`.
- `ProjectStore.snapshotSources` and any duplicate or export path never treat `Attachments/` as sources.
- `ProjectStore.delete` removes `Attachments/`. Add one assertion to the existing delete test.

## Device verification (Evan, batched at the end)
1. Attach a screenshot of an app and ask for "an app that looks like this".
2. Attach a CSV and ask for a viewer.
3. Confirm the CSV ships in the app and the screenshot doesn't.

There are no live API calls unless Evan approves one cheap Haiku smoke test.

## Risks and open questions
1. **Open: freeing attachment space.** The spec gives no way to delete attachments other than deleting the project, so the 50 MB cap eventually blocks attaching. Recommendation: for v1, the error says "Attachment storage is full (50 MB)". A follow-up either deletes a chat's attachments with the chat or adds a list to the Assets sheet. Needs Evan's call.
2. **Open: existing chats.** The tool list is frozen per thread (`AgentPrefix`), so old chats never get `view_attachment` or `add_to_app`. Recommendation: hide the paperclip in chats whose prefix lacks `add_to_app`, with the hint "Start a new chat to attach files". Vision alone would work there, but the agent couldn't put files into the app.
3. **Resolution tier.** The docs give Claude 4.7+ a 2576 px high-resolution tier. The spec's 1568 px / 1.15 MP limit costs less but makes small text in screenshots harder to read. We follow the spec, and Evan's screenshot test on device will show whether that's good enough.
4. **Text attachments stay in history.** Only images are stubbed, so up to 4 × 16 KB of text is re-sent on every later request in the chat. This matches the spec. Stubbing text too would be a small follow-up if cost shows up.
5. **Downgrade.** An older build can't open a thread that contains attachments. That's acceptable for sideloading. Note it in the release notes.
6. **The first stubbed request misses the prompt cache once.** This is the same trade-off s19 accepted.
7. **Unconfirmed paths.** The implementer confirms these: the production caller of `GuestBundleAssembler`, whether the new-app flow uses `start(prompt:)` or `AgentChat.send`, and the request card view file.

## Resolved (orchestrator, after Evan's answer)
- Risk 1: **Attachments section in the Assets sheet** with swipe to delete. Add `ProjectAttachmentStore.delete(name:)` (step 2, with a test), and add the section to `AssetsSheet` (step 11) with the same `isLocked` gating. Add an `assets-attachments` demo scene (step 12).
- Risk 2: **hide the paperclip** in chats whose `AgentPrefix` tool list lacks `add_to_app`, and show the hint "Start a new chat to attach files". Put that check in `AttachmentDraft` or a small pure helper, with a test.
- Risks 3–7 are accepted as written.
