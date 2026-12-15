# Fresh-context code review

Requested by Evan 2026-12-07; trigger chosen: a Review button on each request that changed files.

## Behavior
- **Button.** Every finished request whose `changedProject` is true shows a **Review** button on its card (beside/under the outcome). Not shown on Answer, on requests that changed nothing, or while any request is running/locked.
- **What the reviewer sees.** A separate API conversation with no chat history and no agent reasoning:
  - a reviewer system prompt (find real bugs a user would hit: crashes, wrong behavior, broken layout, accessibility, data loss; ignore style; at most ~8 findings; say "No problems found" when clean),
  - the user's request text for that request (the intent),
  - a unified diff of project files between the request's start and end (from its agent snapshot), plus the full current text of changed Swift files (size-capped; omitted files noted),
  - read-only tools: `list_files`, `read_file`, `grep` (same executors, read-only), max 6 turns.
- **Result.** Structured findings (severity high/medium/low, file, line, one-sentence problem, one-sentence fix), shown in a Review section on the card, persisted with the request so it survives reopen/relaunch. A clean review shows "No problems found".
- **Fix these.** If findings exist, a **Fix these** button sends a new request to the agent containing the findings (user can deselect individual ones first). It is an ordinary request (new "Request n").
- **Re-review.** After a review exists the button reads **Review again**; a new review replaces the old one.
- **Cost.** Uses the chat's model and the user's key; tokens/cost shown on the Review section and counted in the chat total. Cancel button while running. Errors show inline with Retry.
- **Older requests.** Reviewing an older request uses that request's own start/end snapshots; if the snapshot is gone, the button is hidden.

## Out of scope
- Automatic reviews; agent-offered reviews; a different reviewer model picker.

## Testing
- Unit (scripted backend): reviewer request contains no chat history and contains the diff + intent; tools are read-only (write tools absent/rejected); findings parse and persist; Fix these builds the right request; button visibility rules.
- Simulator: chat e2e scripted review → findings → Fix these → new request; screenshots light/dark/AX5 of a card with findings and with "No problems found".
