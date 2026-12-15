# Agent asks clarifying questions

Owner: Evan. Created 2026-12-04. Builds on Stage 5 agent chat (`docs/specs/2026-12-03-agent-chat.md`).

## Goal
The agent can pause a request to ask the user clarifying questions. For a new app idea it asks its few key
questions before writing code (a short brainstorm); on follow-ups it asks only when genuinely unclear.

## Decisions (Evan, 2026-12-04)
- **Any time it's unsure.** The model decides when to ask, via a tool, guided by the system prompt.
- **Short batch.** One ask carries 1–4 questions, answered together.

## Design
1. **Tool `ask_user`** (EditRunKit `AgentTools`). Input: `questions: [{id, question, options: [string] (0–5),
   allow_text: bool}]`, 1–4 items. It is validated like other tools; an invalid input becomes an `isError`
   tool result. The result is a JSON-ish text block listing each question with its answer: the chosen
   option, the free text, or `skipped: user said "you decide"`.
2. **Runner.** `runTools` intercepts `ask_user` before the executor: it sets `phase = .asking(batch)`,
   checkpoints the thread, and awaits an injected `AgentQuestionHandler`. While asking, the turn cap is
   not consumed by wall time; at most **3 ask rounds per request** (a 4th returns an error result saying
   "decide yourself"). `cancel()` while asking closes the tool_use with "Not run" as today.
3. **System prompt.** It gains one short section:
   - For a new app idea that leaves real choices open, call `ask_user` once with 2–4 high-value questions
     before writing files; offer concrete options.
   - Otherwise ask only when a request is genuinely ambiguous; never ask about things it can decide well.
   - Treat "you decide" as permission to choose a sensible default and mention the choice in the summary.
4. **Persistence and resume.** The pending ask lives in the thread as the trailing assistant `tool_use`
   (already checkpointed). On load, a thread ending in an unanswered `ask_user` shows its cards again.
   Answering appends the `tool_result` and continues the same request (same request index, same caps
   counters, persisted in the request summary). Any other trailing unanswered `tool_use` is closed as
   "Not run" on load so the thread stays valid.
5. **UI (agent sheet).**
   - The batch renders as cards in the chat: question, option chips, an optional text field, and a
     "You decide" chip. **Continue** is enabled once every card has an answer (or "You decide").
   - While asking, the bottom input bar is replaced by Continue + Cancel; the editor stays read-only;
     the idle-timer lock is released.
   - The log gains an "Asked N questions" row; the answered batch collapses into the request history
     showing question → answer.
   - New with Agent opens the sheet as today, so the brainstorm happens there.
6. **Records.** `agent.json` gains `questions: [{asked, answered}]` counts per request. Answers live in the
   thread only.

## Out of scope
- Questions outside the agent sheet (notifications, Leo-style push).
- Images or rich media in questions.
- Editing an answer after Continue (send a follow-up instead).

## Verification
- **Unit (EditRunKit, ScriptedBackend):**
  - an `ask_user` call suspends the runner, and the answer arrives as the matching `tool_result`
  - invalid inputs (0 or 5 questions, more than 5 options, empty question) become error results
  - "You decide" is encoded in the result
  - the 4th ask round in one request returns the decide-yourself error
  - cancel while asking leaves a valid thread
  - a thread reloaded with a trailing ask resumes, and answering continues the same request
  - other trailing unanswered tool_use blocks are closed on load
  - the old `AgentLogEntry` schema still decodes
- **Simulator:** extend `-agent-chat-e2e` with a scripted ask: create → ask (2 questions) → scripted
  answers → build succeeds; then kill/relaunch mid-ask and resume. Screenshots of the cards, light and
  dark. One live Haiku smoke on a vague prompt ("make me a habit tracker") to check that it asks before
  writing, within the $5 budget.
- **Device (Evan):** New with Agent with a vague idea; answer the questions (one "You decide"); a follow-up.
- **Done:** a docs/history/RESULTS.md section with ask rate on the smoke, the cost, and the device verdict.
