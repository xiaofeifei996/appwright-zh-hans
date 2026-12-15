# The agent renames the app when asked

Owner: Evan. Created 2026-12-07. Evan asked "can we make it so agents can rename the app?" and chose "only when I ask".

## Today
- The agent names an app once, through `set_app_icon(name:)`. `ProjectStore.applyAgentName` only applies the name while `nameIsAutomatic` is true. A manual rename sets that flag to false, so the agent can't change the name after a manual rename.
- A rename updates these live through `didChangeProjects()`:
  - the Apps tiles;
  - Spotlight and App Intents;
  - the next IPA export.

  The installed guest's `CFBundleDisplayName` changes only on its next build. The bundle ID never changes.

## Design
1. **Tool:** `rename_app(name)`.
   - The name is cleaned with `AgentAppName.clean`, with the same 14-character cap and the same rules as today.
   - It renames through the user path (`ProjectStore.rename`), so it works whatever `nameIsAutomatic` is, and it leaves the flag false afterwards.
   - It returns "Renamed to <name>." If the name is unchanged it says so. If the name is invalid or empty, it returns an error naming the rule.
2. **Prompt:** "Only call rename_app when the user explicitly asks to rename the app or gives it a new name. Never rename on your own initiative. The new name shows on the home-screen label after the next build." `set_app_icon`'s first-time naming is unchanged.
3. **Feed:** a log kind `renamedApp`. The feed row reads "Renamed to <name>". agent.json records it like other log kinds.
4. **Availability:** the tool follows the existing rules for tools in older chats. If tool sets are fixed per chat, it is available in new chats only, and the s19 behaviour is kept.

## Out of scope
- Renaming the bundle ID or the module name.
- Updating icons already added to the home screen.
- Renaming on the agent's own initiative.

## Verification
- **Unit tests:**
  - the tool renames a user-named project;
  - the tool renames an automatically named project and clears `nameIsAutomatic`;
  - an invalid or over-cap name is rejected with a message;
  - an unchanged name is reported as unchanged;
  - the prompt line is present;
  - the feed log kind round-trips through agent.json.
- **Simulator:** a scripted agent e2e step calls `rename_app` and checks project.json and the feed row. Also a `-ui-demo` feed row screenshot in light, dark and AX5.
- **Device (Evan):** rename an app yourself, then tell the agent "call it Tides". The tile changes, and after the agent's build the running app's label does too.
