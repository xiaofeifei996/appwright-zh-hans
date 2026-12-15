# Choose the model for a new chat

Status: approved by Evan 2026-12-09, keeping the new-app sheet as is. Decision: a pick applies to that chat only (2026-12-09).

## Goal
A new chat on an existing app can use a different model from the Settings default. The choice is available until the first message is sent.

## Behavior
- **Empty chat:** while the active chat has no requests, its empty state shows a model button (`AgentModelBadge` with a chevron, as in the new-app sheet). The header subtitle's model name is also tappable.
  - Either control pushes `ModelPickerView(mode: .chat)`.
  - The list shows only usable providers: those with a key or a configured custom server, as Settings does. Unusable rows are disabled with their existing reason.
- **What a pick changes:** it sets the empty thread's `model` and `provider`, and persists them. It never calls `settings.select`, so the Settings default is unchanged.
- **Locking:** once the chat has its first request, the button disappears and the header model is no longer tappable. A chat's model is fixed from the first request onward. Relax the comment at `AgentThread.swift:128-131` to say so.
- **No thread yet:** on a project that has never had a thread, the first chat is created on send. Hold the pick in session state and pass it to `.new(model:provider:)` on that first send.
- **Defaults:** a new chat (New Chat, long-chat banner, "Can't Continue" screen, screenshot auto-new-chat) still starts on the Settings default. Discarding an empty chat discards its pick.
- **New-app sheet unchanged:** "New with Agent" (`AgentPromptSheet`) keeps today's behavior: its pick sets the Settings default (Evan, 2026-12-09).
- **Missing keys:** the existing missing-key flow is unchanged. If a picked model's key is removed before sending, `send` shows the existing "Add API Key" path.

## Testing
- **Unit tests in EditRunKit:**
  - picking on an empty thread changes the thread's model and provider and persists them;
  - picking is refused once a request exists;
  - a pick leaves `settings.model` unchanged;
  - with no thread, the first send uses the held pick;
  - `newChat()` still uses the Settings default;
- **Screenshots** in light, dark and AX5:
  - an empty chat with the model button;
  - the picker pushed from it;
  - the header after a pick;
- **Regression:** `sim-agent-chat-e2e.sh` and `sim-home-e2e.sh` pass.

## Out of scope
- Switching the model mid-chat.
- Per-app default models.
