# Agent context trimming

## Goal
Keep long chats and multi-file apps working and cheaper: stop re-sending old file bodies, and never fail by running past the model's context window.

## Today
- `apiMessages()` stubs only web results, attachments and old screenshots from earlier requests (`AgentRunner.swift:484`).
- Every `write_file` body, `read_file` result and build output stays in full, and is re-sent on every turn of every later request.
- No context-window check exists.
- `AgentThread.contextTokens` is shown in the header but appears never to be set.

## Changes
1. **Measure.** Set `contextTokens` from each turn's usage (input + cacheRead + cacheWrite). The header already shows it.
2. **Trim earlier requests.** These requests are before `requestStart`, so the cached prefix is stable within the current request, the same rule the existing compactors follow.
   - `read_file` results become a one-line stub: "[read <file>, N lines — call read_file for the current contents]".
   - Build results become their first line (succeeded / failed with N errors).
   - `write_file` and `edit_file` inputs become a stub ("[wrote <file>, N lines]"), **only if** the planner confirms against the Claude API docs that editing tool_use input in earlier assistant turns is safe alongside signed thinking blocks on our models.
     - If it is not safe, these inputs stay as they are and only tool results are trimmed.
   - Thinking blocks are never edited.
3. **Prefer the API's own context management if it fits.** The planner checks the current Claude API docs for context editing or compaction (e.g. clearing old tool uses, server-side compaction) supported on our models.
   - If one covers items 2 and 4 with less code and keeps thinking valid, use it instead of client-side trimming.
   - The plan records the decision.
4. **Guard the limit.**
   - When a turn's context passes 80% of the model's context window (looked up from the model docs, stored per model in `ClaudeModel`), the next turn trims the current request once, as one batch: file bodies superseded by a later write to the same file, and `read_file` results older than the latest write to that file. That costs one cache rewrite.
   - If context is still above 95%, the request ends with a clear outcome: "This chat is too long to continue. Start a new chat to keep working on this project." New Chat is offered on the card.
5. **The persisted `thread.messages` stay complete.** Trimming applies only to the copy sent to the API, as today.

## Non-goals
- No model-written summaries of old requests in v1.

## Testing
- Pure-function tests for each trimmer: earlier-request stubs, the current request untouched, thinking blocks untouched, supersede rules.
- The 80% / 95% thresholds with injected usage.
- The `contextTokens` update.
- A request-encoding test that the cached prefix stays byte-identical across turns within a request.
