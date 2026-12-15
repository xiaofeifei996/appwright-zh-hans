# Agent replies and text-only answers

Approved by Evan 2026-12-07 (Leo Chat).

## Problem
- The agent's assistant text is never persisted in the request log or shown on a finished request card; only outcome + stats appear. (`AgentLogEntry.Kind` has no text case; `AgentChatHistory` shows outcome rows only.)
- The prompt (`AgentPrompt.swift` ~48-50) is build-centric and `finishOrNudge` (`AgentRunner+Tools.swift` ~236) nudges a build on every `end_turn` without a clean successful build. A question like "What features is the app missing?" ends up building and shows "App Built" with no answer.

## Behavior
1. **Reply on every request card.** Each request shows the agent's reply: the text of the request's final assistant message (text blocks only, joined), rendered as Markdown, between the user message and the stats disclosure. Applies to every outcome that has final text (App Built summaries included). Long replies are shown in full (no truncation); text is selectable.
2. **Older chats too.** Requests saved before this change show their reply, derived from `thread.messages` (no migration needed; new requests may also store it on the summary).
3. **Text-only answers.** If a request wrote no files (no write_file/asset/icon/package/add_to_app/rename or other project mutation this request) and the agent ends its turn with text, the request ends with a new outcome **Answer** — no build nudge, no build. Card: title "Answer", neutral tone (e.g. `text.bubble`), reply shown as in 1.
4. **Builds unchanged.** A request that changed project files and ends without a successful build is still nudged exactly as today, and `.endedWithoutBuild` keeps its meaning.
5. **Prompt.** Add guidance: questions, explanations, opinions and planning get a text answer without writing files or building; only build when asked for a change. Build summaries stay short and end the turn as a final text block.
6. Background notifications and chat titles keep using the same final text.

## Out of scope
- Streaming changes (the live log already streams text).
- Multi-paragraph chat bubbles for intermediate turns; only the final message is shown.

## Testing
- Unit (scripted backend): text-only end_turn with no writes → `.answered`, zero builds, no nudge; write without build → still nudged; reply extraction for a request in the middle of a multi-request thread; old persisted thread → replies derived per request.
- Prompt: test asserts the new guidance is present (existing prompt tests pattern).
- Simulator: agent chat e2e scripted "question" request → "Answer" card with reply; screenshots light/dark/AX5 of a card with a Markdown reply, and of an App Built card with its summary.
