# Steer the agent mid-run

## Goal
Let the user correct or add to a request while the agent is working, as in Claude Code, instead of waiting for it to finish or cancelling.

## Today
- While a request runs, `send` is refused and the composer is locked (`AgentChatSession.swift:64, :268`).
- The only controls are Cancel and answering `ask_user`.

## Behavior
1. **The composer stays usable while the agent runs** (not while a review runs). The placeholder becomes "Add to this request". Attachments are off while running (v1 is text only).
2. **Sending while running queues the message.** It shows under the live request as a pending bubble ("Sends at the next step"), with an × to take it back until it is delivered.
   - Several queued messages are joined in send order.
3. **Delivery** happens at the next tool-result boundary (`AgentRunner+Tools.swift:83`). The queued text is appended as a text block after the tool results, in the same user message, framed as: "The user added this while you were working: …".
   - The bubble then becomes a normal "You" entry in the request's step log, at the point it was delivered.
4. **If the agent finishes before a boundary** (a final turn with no tool calls), the queued message is not lost. It is sent automatically as the next request in the chat.
5. **While `ask_user` is waiting,** the composer keeps its current role (answering is separate), and nothing queues.
6. **Cancel** discards undelivered messages and puts their text back in the composer.
7. **Persistence.** A delivered message is saved in `thread.messages` (as text, like the nudge) and as a new step-log entry kind.
   - The codec change uses optional fields so older chats still load.
   - Undelivered messages are not persisted: if the app is killed, the text goes back to the composer draft on restore when practical, otherwise it is dropped.
8. **Live Activity:** no change.

## Non-goals
- No interrupting a turn already streaming. Delivery waits for the boundary.
- No editing a message after it is delivered.

## Testing
- Runner unit tests: a queued message is delivered after tool results in the same user message; multiple messages are joined in order; a message queued during the final turn becomes the next request; cancel returns the text.
- Codec round trip for the new log entry, plus loading an old chat.
- Sim scenario with the stub model: send mid-run, see the pending bubble, see delivery in the log. Screenshots in light, dark and AX5.
