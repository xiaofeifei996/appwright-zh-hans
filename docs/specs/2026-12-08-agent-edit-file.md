# Agent edit_file tool and richer build errors

## Goal
Make each fix cheaper and safer: change only the lines that need changing, and show the agent the failing code with each build error.

## Today
- `write_file` always replaces a whole file (`AgentTools.swift:108`). A one-line fix on a 300-line view re-sends ~4k output tokens and can drop unrelated code.
- `BuildFeedback.format` prints `file:line:col: severity: message` only. It drops the parsed `notes` and shows no source, so the agent usually has to `read_file` first.
- On `stop_reason == max_tokens`, every tool call in that turn runs, including one whose input was cut off.

## Changes
1. **`edit_file` tool.** Input: `name`, `edits: [{old_text, new_text, replace_all}]`.
   - The edits are applied in order to the file's current contents, all or nothing: if any edit fails, the file is unchanged and the result names the failing edit.
   - `old_text` must be non-empty and must match exactly. `replace_all` is required (strict schemas budget optional parameters); with `false` it must match exactly once.
   - Errors: "not found" (tell the agent to `read_file` first) and "matches N times" (add surrounding lines or set replace_all). An edit that changes nothing is an error too.
   - The file must already exist. New files still use `write_file`.
   - Success returns the same `.wroteFile` result as write_file, with the line diff. edit_file counts as project-changing (`projectChangingToolNames` and the live `changesProject` effect).
   - It is a strict tool. The strict count goes from 11 to 12, under the cap of 20.
   - The live UI shows "Editing <file>" while the call streams (`PartialToolInputScanner`).
2. **Prompt.** Use edit_file to change existing files and write_file for new files or near-total rewrites. Also remove "You have a limited number of builds, so check your code carefully".
3. **Build errors with source.** For each error and warning shown (cap unchanged), BuildFeedback adds:
   - the failing line with one line above and one below, numbered as in the file;
   - a caret under the column;
   - its notes, indented.
   - The whole feedback stays under a byte cap (8 KB). Past the cap, the remaining diagnostics fall back to one line each.
4. **Cut-off tool calls.** When a turn ends with `max_tokens`, the complete tool calls run as now. The last call, whose input may be cut off, does not run. It gets an error result: "Your output was cut off before this call finished. Make smaller edits (edit_file) and try again."

## Non-goals
- No multi-file edit tool, and no regex edits.
- No structured fix-its: the frontend isn't run with serialized diagnostics.

## Testing
- edit_file unit tests: single edit, ordered multiple edits, all-or-nothing on failure, not found, ambiguous, replace_all, no-op, missing file.
- BuildFeedback: context lines at file start and end, caret column, notes, byte cap fallback.
- Runner: a max_tokens turn with two calls runs the first and rejects the last.
- Strict-tool count test stays ≤ 20.
- Sim agent e2e with the stub model uses edit_file once.
