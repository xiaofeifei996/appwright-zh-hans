# First-run onboarding

Status: approved by Evan, 2026-12-10

## Problem

A new user meets two unconnected prompts:
- the "Get the iOS SDK" sheet at launch;
- later, a Settings sheet that opens with no explanation the first time they tap anything agent-related (`ProjectListView.swift:298`, `AgentChatSheet.swift:97`).

Nothing explains that the agent needs the user's own API key. The copy for a missing key is the same as for a rejected one ("The provider didn't accept the saved key").

## Behaviour

### Welcome flow, shown once

The flow replaces today's launch-time SDK sheet. It's one sheet with three steps, a Back button, and Skip on steps 2–3.

1. **Welcome.** App icon, "Build iPhone apps on your iPhone", and three short lines:
   - write SwiftUI apps and run them right here;
   - optionally, an AI agent edits and fixes them for you;
   - everything stays on this iPhone.

   Button: "Continue".
2. **iOS SDK.** The existing `IOSSDKView` content, unchanged. The download keeps running in the background if the user moves on. Skip reads "Later".
3. **AI agent (optional).**
   - Copy: "The agent uses your own API key from an AI provider. You pay the provider directly; Appwright never sees your key."
   - A provider list in the same order as Settings: Anthropic, OpenAI, DeepSeek, OpenRouter, Custom server. Each has a one-line description and opens the existing key screen, with its "Get a key" link, pushed inside the sheet.
   - Skip reads "Not now". Footer: "You can still create, edit and run apps without the agent. Add a key any time in Settings."
   - Finishing a key, or tapping Skip, ends the flow with "Done".

Rules:
- A persisted `hasCompletedWelcome` flag means the flow runs once.
- Existing users (any project exists, or a key is already saved) never see it.
- After the flow, the current behaviour stands: the SDK sheet is still offered at launch when the SDK is missing or outdated and the user didn't pick "Later" this session.

### Missing-key handling elsewhere

- **Agent actions with no key:** "New with Agent" and sending a chat message without a key no longer jump straight to Settings. They present the step 3 view on its own as a sheet, titled "Add an API key", with the same copy and provider list.
- **Separate copy for a missing key and a rejected key:**
  - missing: "Add an API key to use the agent.";
  - rejected: the existing "The provider didn't accept the saved key…" stays.

## Out of scope

Sample projects, recommending a particular provider, account systems, analytics.

## Testing

- Unit tests:
  - the flag logic: a fresh install shows the flow; an existing project or saved key suppresses it;
  - "Later" and "Not now" never re-show the flow;
  - missing vs rejected key maps to the right copy.
- Sim screenshots of each step and the "Add an API key" sheet, in light, dark and AX5, inspected against the HIG.
- Device check: fresh install → flow → skip both steps → create a project and run it → tap "New with Agent" → the "Add an API key" sheet appears.
