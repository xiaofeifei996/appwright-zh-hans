# Retry a failed agent request

Approved by Evan 2026-12-07 (Leo Chat).

## Problem
When an agent request fails (API error after RetryingBackend's automatic 429/529/network retries are used up, timeout, other HTTP error), the chat shows an "API Error" card and the only way forward is to retype the message as a new request.

## Behavior
- A failed request's card shows a **Retry** button, on every failure kind (no guessing which are transient).
- Retry **resumes the same request from where it stopped**: the conversation sent to the API is the same one the failed call sent (user message, plus any turns, tool calls and tool results already completed). Nothing is retyped; completed turns, builds and file edits are kept, not redone.
- It is the same request, not a new one: same "Request n" header, its turn/build/time/cost counters continue accumulating, no new user bubble.
- While retrying, the card returns to its running state; the error is replaced by the outcome. A retry that fails again shows the new error and the button again.
- Only the latest request in a chat can be retried, and only while no other request is running. Retry is disabled while the agent lock is held by something else (same rule as sending).
- Retry survives leaving and reopening the chat (and an app relaunch) as long as the failed request is still the latest one.
- Sending a new message instead of retrying abandons the failed request as today.

## Out of scope
- Automatic retry changes (RetryingBackend stays as is).
- Editing the message before retrying.

## Testing
- Unit (EditRunKit / agent session, with a stubbed backend): failure → retry sends the identical message list; failure after a completed tool turn → retry does not re-run that tool; counters accumulate; retry after reload from persisted state; retry refused when not latest / while running.
- Simulator: extend the agent chat e2e with a scripted backend failure, tap Retry, request completes. Screenshot of the error card with Retry (light, dark, AX5).
