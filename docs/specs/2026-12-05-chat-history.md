# Chat history per project, with on-device titles

Owner: Evan. Created 2026-12-05.

## Goal
Each project keeps its past agent chats. You can browse them by title, reopen one and keep going, or delete it. Titles come from Apple's on-device Foundation Models, with a plain fallback when that isn't available.

## Today
- A project has one chat, `<project>/agent/thread.json`, plus undo snapshots in `agent/snapshots/`.
- "New Chat" deletes both (`AgentChat.newChat`).
- The session registry, background agent, Live Activity, notifications, deep links and BG task IDs are all keyed by project, never by thread.

## Design
1. **Storage.** `thread.json` stays the one active chat, unchanged, with no schema bump.
   - **New Chat:** archives the active chat instead of deleting it. `thread.json` and `snapshots/` move to `agent/history/<uuid>/`, which also gets a sidecar `meta.json`: `{title?, titleSource: model|prompt, createdAt, updatedAt, requestCount}`. Old projects simply have no history.
   - **Empty chats:** a chat with no requests is not archived.
2. **Reopen.** The active chat (if it has requests) is archived, then the chosen one is moved back to `thread.json` and its snapshots back into place.
   - Its frozen prompt prefix, thinking settings and undo history come back with it.
   - Reopen is blocked while a request is running, the same rule New Chat follows.
   - Nothing keyed by project changes: background agent, Live Activity, notifications, deep links, accessory and runs export. There is still exactly one active chat per project.
3. **Titles.** A title is generated once, after a chat's first request finishes, from its first prompt plus the agent's final summary.
   - **Model:** `SystemLanguageModel.default` with a short instruction: 2–5 words, title case, no punctuation. The output is capped at 40 characters.
   - **Linking:** FoundationModels is weak-linked and gated by `#available(iOS 26)` and the model's `availability`. A timeout or error falls back.
   - **Fallback:** the first line of the first prompt, cut to 40 characters at a word boundary.
   - **Storage:** the title goes in `meta.json` for archived chats. The active chat keeps its title in the same sidecar shape at `agent/meta.json`, which moves with the thread.
   - **Rename:** you can rename a chat yourself, which overrides the generated title.
   - **No Claude API calls** are made for titles.
4. **UI.**
   - The chat sheet's ⋯ menu gains **Chats**, a list of this project's chats, newest first. The current chat is pinned at the top and marked. Each row shows the title, relative date and request count.
   - **In the list:** tap to reopen. Swipe to delete, with a confirmation. Long-press to rename.
   - **New Chat:** the copy changes from "Start a New Chat?" to say the current chat is kept in Chats.
   - **Large-chat banner:** unchanged; it just no longer deletes the chat.
5. **Records.** The runs export adds `chatTitle` to each request's agent.json.

## Out of scope
- Several chats running at once in one project.
- Searching chat contents.
- Syncing chats.
- Titles for chats archived before this ships (they have no history to title).

## Verification
- **Unit tests (EditRunKit):**
  - New Chat archives the active chat, and an empty chat isn't archived.
  - Reopen swaps the active and archived chats with their snapshots, and is blocked while busy.
  - Delete removes a chat.
  - `meta.json` round-trips, and a missing meta is handled.
  - The fallback title is cut at a word boundary.
  - The titler is behind a protocol, with a fake in tests. Model failure falls back.
  - An existing single `thread.json` still loads unchanged.
- **Simulator:** a scripted agent e2e makes two requests in chat A, starts New Chat, makes a request in B, reopens A and continues. Undo still works in A, and the list shows both chats with titles. Foundation Models may not be available in the simulator. If it isn't, this exercises the fallback, and the titler protocol is tested separately.
- **Device (Evan):** titles come from the on-device model. Reopen an old chat after a relaunch and continue it.
