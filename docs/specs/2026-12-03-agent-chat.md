# Stage 5: agent chat on existing projects

Owner: Evan. Created 2026-12-03. Builds on Stage 4 (`docs/history/RESULTS.md`, docs/specs/2026-12-03-agent.md).

## Goal
Open any project, handmade or agent-made, and ask the agent for changes ("make the dice bigger",
"add a history screen"). The agent edits the files, builds (fixing compile errors up to 3 retries),
and hands off to LiveContainer. Ask again and it remembers the conversation.

## Decisions (Evan, 2026-12-03)
- **One ongoing chat per project**, persisted with the project. **New chat** clears it.
- **Snapshot before every agent request**, plus **Undo agent changes**.

## Design
1. **Thread store (EditRunKit).** Each project gets `agent/thread.json`, holding the provider-neutral
   `[AgentMessage]` exactly as sent. Opaque thinking blocks are kept unchanged. The thread also
   records its model and per-request summaries: prompt, outcome, cost, and files changed.
   - Writes are atomic and happen after each turn, so a crash keeps the thread up to the last
     completed turn.
   - The model is fixed per thread, because thinking blocks are tied to a model. Changing the model
     in Settings applies from the next New chat; the chat header shows the thread's model.
2. **Requests.** Each new request is appended as a user message. The runner is Stage 4's
   `AgentRunner` with the same tools, caps (counted per request: 40 turns, 4 failed builds) and
   handoff-on-success.
   - **Handmade edits.** If the user edited files since the agent's last request, the new user
     message is prefixed with "Files changed by the user since your last turn: A.swift, B.swift".
     The changed files are detected by comparing content hashes against the end-of-request
     snapshot.
   - **System prompt.** It gains one line: the project already exists, so read files before
     changing them.
3. **Snapshots and undo.**
   - **Snapshot.** Before each request, all `.swift` files and `fileOrder` are copied to
     `agent/snapshots/<n>/`.
   - **Undo.** "Undo agent changes" restores the latest snapshot and appends a note to the thread:
     "The user reverted your last changes; files are back to the previous state."
   - **Limits.** Undo can step back up to 5 snapshots, one at a time; older snapshots are pruned.
     After an undo, Build & Run works as usual.
4. **Context growth.**
   - The thread's input tokens are shown in the chat header.
   - Above 150K tokens (the API window is 1M), a banner suggests New chat.
   - There is no automatic compaction in v1.
5. **UI.**
   - **Agent sheet.** An **Agent** button (sparkles) in the project toolbar opens a sheet with
     medium and large detents. The sheet shows the chat history: user messages, a compact run log
     per request (the reused Stage 4 log rows, collapsed after completion), and the outcome per
     request. Below the history are an input field and Send.
   - **While a request runs.** The editor stays visible behind the sheet but is read-only, and Send
     becomes Cancel.
   - **New with Agent.** The Stage 4 flow now creates the project and opens it with this sheet,
     with the prompt as the first message. That makes it one code path.
   - **Menu.** A ⋯ menu in the sheet holds New chat (with confirmation) and Undo agent changes.
6. **Records.** Each request still writes `agent.json` to the runs folder, with a `threadRequest`
   index added, and "Share all runs" picks it up. The API key never appears in the thread,
   snapshots or records.

## Out of scope
- Compaction or summarisation of long threads.
- Multiple threads per project.
- Diffs or a per-hunk review UI (Undo is all or nothing).
- New backends.

## Verification
- **Unit tests (EditRunKit, fake backend):**
  - thread persistence round-trip, including opaque blocks
  - a follow-up request sends the full prior thread
  - handmade-edit detection and the prefix it adds
  - snapshot, then undo, restores files and `fileOrder`
  - the undo note is appended
  - pruning keeps the last 5 snapshots
  - the model is fixed per thread
  - the per-request caps
- **Simulator:** `-agent-chat-e2e` with the scripted backend. The steps are: create, request 1,
  succeed; request 2 edits a file and succeeds; undo; the files match the state after request 1.
  Separately, one live Haiku smoke run of a two-request chat, which checks that the second request
  reads the cached prefix. That stays within the $5 budget.
- **Device (Evan):** take one app through 3 follow-up requests, try Undo once, then send "Share all
  runs".
- **Done:** a docs/history/RESULTS.md "Stage 5" section covering follow-up success, cost per follow-up, the cache
  share, and the device verdict.
