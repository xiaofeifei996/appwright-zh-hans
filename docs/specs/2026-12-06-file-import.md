# Import your own files

Owner: Evan. Created 2026-12-06. Evan picked file import as the next feature. Two decisions so far:
- The agent sees images (option A).
- Chat attachments are references. The agent decides which ones the app needs and copies those in (option A).

## Goal
You can hand the agent your own files: photos, screenshots, logos, JSON, CSV or text. Two kinds of request should work:
- "make it look like this screenshot", where the screenshot is only a reference and stays out of the app;
- "build a viewer for this data", where the app ships with your file inside it.

## Today
- Project assets live in `<project>/Assets/`. `GuestBundleAssembler` copies them into the root of the `.app`, and the agent loads them with `Bundle.main`.
- Asset rules come from `AssetName` and `AssetLimits`:
  - names match `^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$`;
  - the extensions in `AssetKind` are allowed;
  - at most 10 MB per file and 50 MB per project.
- A change to assets only skips compiling.
- `read_file` reads text assets up to 64 KB.
- `ContentBlock` has no image case. The composer (`AgentChatSheet`) and the new-app prompt (`AgentPromptSheet`) take text only. The Assets sheet has no Add button.

## Design
1. **Attach in chat.** The chat composer and the new-app prompt get a paperclip button with a menu: **Photos** (`PhotosPicker`, which needs no permission) and **Files** (`fileImporter`).
   - Attached files show as removable chips with thumbnails above the text field. A message carries at most 4 files.
   - Allowed types are the `AssetKind` extensions. Any other type, or a file over 10 MB, is rejected on the chip with a one-line reason.
   - The first time you attach, a caption under the chips says "Attachments are sent to Anthropic with your request." A stored flag hides it after that.
2. **Attachment storage.**
   - On send, files are copied to `<project>/Attachments/` while the security-scoped access is still open.
   - `Attachments/` is never bundled into the app and never counted toward the project's asset quota. It has its own cap of 50 MB per project.
   - Names are sanitized to fit `AssetName`. For example, `IMG 0001.HEIC` becomes `IMG_0001.heic`. A name that collides gets `-2`, `-3` and so on.
   - Deleting the project deletes its attachments.
3. **What the agent receives.** The user turn holds the text plus one block per attachment.
   - **Images** (png, jpg, heic, webp, gif's first frame) are re-encoded as JPEG, scaled so the long edge is at most 1568 px and the image is at most 1.15 MP. They are sent as image content.
   - **Text files** (json, csv, txt, md) are sent as a text block holding the file name and up to 16 KB of content, with a note when the file was cut.
   - **Other kinds** (pdf, audio, video, font, model) are sent as a text line with the name, kind and size. The agent cannot see inside them.
   - Threads store attachments by reference (the file name), not as base64. Bytes are read and encoded when the request is sent. If the file is gone by then, a stub goes in its place.
4. **Tools.**
   - `view_attachment(name)` returns an image again, as an image `tool_result`, or text up to 64 KB. Image content in `tool_result` is a supported API shape.
   - `add_to_app(attachment, as?)` copies an attachment into `Assets/`. The copy goes through `ProjectAssetStore`, so the asset name and size rules apply. An optional `as` renames the file.
   - `list_files` gains an "Attachments:" section listing each file's size and kind.
   - The prompt explains when to use each. Attachments are references: copy one into the app only when the app needs that file at run time. If the user shows a design, match it.
5. **Older images leave the API history**, like the s19 page-text stubbing. When a new request starts, image blocks from earlier requests in the API copy become `[Image <name> attached earlier; call view_attachment to see it again.]`. The current request is left alone. The thread stored on the device keeps the references.
6. **Assets sheet Add button.** The Assets sheet gains an Add button with Photos and Files. Files go straight into `Assets/` under the same sanitizing and limits. The button is disabled while the agent runs, the same as the sheet's existing lock.
7. **Records and feed.**
   - agent.json gains `attachments: [{name, kind, bytes}]` and `addedToApp: [{attachment, asset}]`.
   - The request card shows attachment thumbnails.
   - The feed gets a log kind `addedToApp`. `view_attachment` shows as a quiet row.
8. **Limits per request:** `view_attachment` 10 calls, `add_to_app` 10 calls.

## Out of scope
- The agent seeing inside PDFs, audio or video.
- Camera capture.
- Pasting from the clipboard.
- Drag and drop.
- Folders.
- Editing attachments.
- Raising the 10 MB file cap.
- Importing in the guest app itself.

## Verification
- **Unit tests:**
  - name sanitizing and collisions;
  - type and size rejects;
  - image downscaling: the long edge stays at most 1568 px, the image at most 1.15 MP, and HEIC becomes JPEG;
  - text attachments are cut at 16 KB;
  - the thread codec round-trips attachment blocks;
  - old thread fixtures still decode;
  - the API serializer emits image blocks, and a stub for a missing file;
  - only earlier requests' images are stubbed;
  - `add_to_app` respects asset rules and quota;
  - `view_attachment` returns an image `tool_result`;
  - limits are enforced;
  - `Attachments/` never reaches the packaged bundle.
- **Simulator:**
  - `-ui-demo` scenes for the composer with chips, the first-time caption, and the Assets Add menu, in light, dark and AX5;
  - the scripted agent e2e attaches an image and a JSON file, the scripted agent calls `add_to_app` on the JSON, and the built app loads it while the image is absent from the bundle.
- **No live API calls** unless Evan approves one cheap smoke test.
- **Device (Evan):**
  - attach a screenshot of an app and ask for "an app that looks like this";
  - attach a CSV and ask for a viewer;
  - confirm the CSV ships in the app and the screenshot doesn't.

## Decisions after planning (Evan, 2026-12-06)
- The Assets sheet gets an **Attachments** section. It lists each attachment with a thumbnail, its size and its kind, and you can swipe to delete one. It is locked while the agent runs, like the rest of the sheet. A request card whose attachment was deleted shows the kind icon in place of the thumbnail, and the API copy gets the "no longer available" stub.
- Chats whose frozen tool list lacks `add_to_app` (chats started before s21) don't show the paperclip. They show "Start a new chat to attach files" instead.
