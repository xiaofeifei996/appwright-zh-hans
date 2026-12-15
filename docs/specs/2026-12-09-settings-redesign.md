# Settings redesign: Settings-app hub

Status: approved by Evan 2026-12-09. Direction chosen: "A: Settings-app hub" (2026-12-09).

## Goal
Replace the long single-page Settings form with a short root screen styled like the iOS Settings app. Every detail sits one push away, every provider uses the same key screen, and the wording is plainer. Each screen must pass HIG review in light, dark and AX5.

## Non-goals
- No new capabilities: no new providers, no more than one custom server, no new settings.
- No change to how keys are stored (one Keychain item per provider), to model-list fetching, or to how a request uses a key.
- The internals of the model picker stay as they are. It is still shared with the new-chat sheet and the eval.

## Root screen
The root is a sheet titled "Settings" with the existing close button. It has these sections, top to bottom:

1. **(no header) Model.** One row, "Model", whose value is the model new chats use (e.g. "Opus 5.5"). It pushes the existing `ModelPickerView`. Footer, one line: "New chats start with this model."
2. **Providers.** Rows in this order: Anthropic, OpenAI, DeepSeek, OpenRouter, then the custom server.
   - The custom server row shows the server's saved name, or "Add Custom Server" when none is configured.
   - Each row pushes its key screen. The custom server row pushes the custom server form.
   - Footer, one line: "Keys stay in this device's Keychain and go only to their provider."
3. **Tools.** One row, "Web Search", pushing the shared key screen configured for Brave.
4. **This iPhone.** One row, "Signing & Runtime", pushing the Signing & Runtime screen.
5. **About.** Rows: Version (keeps the 7-tap Developer unlock), Acknowledgements, and Developer. The Developer row appears only when developer tools are visible under the same rules as today, and it pushes the Developer screen.

Each row has an icon tile in the Settings-app style: a white SF Symbol on a coloured rounded square, sized with Dynamic Type. Providers use generic symbols with a distinct colour each, never brand logos. A row's value is a short status.

## Row status (shared logic, unit tested)
A pure function maps each provider's state to a status of the form (text, tone):

| State | Text | Tone |
|---|---|---|
| No key | "Add Key" | secondary |
| Key saved, never checked | "Not Checked" | secondary |
| Key checked and valid, with a model list | "N models" | secondary |
| Key checked and valid, no model list | "Ready" | secondary |
| Key rejected | "Key Rejected" | red, with an x icon |
| Model list fetch failed, list cached | "N models, offline" | secondary |
| Custom server with invalid settings | "Needs Attention" | orange |

- **Web Search** shows "On" when a Brave key is saved, otherwise "Add Key".
- **Signing & Runtime** shows "Ready" when a certificate has been imported and the runtime is installed. Otherwise it shows "Needs Setup" in orange.

These replace the status strings the views build today. The wording of the existing states must map one-to-one onto this table, and no state may be lost.

## Shared key screen
A single `KeyScreen` view backs Anthropic, OpenAI, DeepSeek, OpenRouter and Brave. The provider supplies the title, the key placeholder, the "Get a key" link, and whether it supports a check. Brave does not support one. The screen has these sections:

1. **Key.**
   - When a key is saved, the first row shows it masked as "••••" plus its last 4 characters, with the status from the table above.
   - A secure field follows: "Paste a new key" when a key is saved, otherwise "Paste your key".
   - The **Save** button is enabled only when the field is non-empty.
   - **Check Key** appears only when the provider supports a check and a key is saved. Its result appears inline as the status of the masked-key row, and the row never moves.
   - **Remove Key** is destructive, always last in this same section, and asks for confirmation before removing.
2. **Get a key.** A link row.
3. **Footer.** One sentence naming the host the key is sent to.

The verbs are Save, Check Key and Remove Key on every provider, and the confirmation dialog uses "Remove Key" too. "Test", "Delete" and "Clear" are not used anywhere.

## Custom server form
- **Server section:** Name, Format (OpenAI or Claude, as a menu picker), Server address (was "Base URL"), and API key (optional).
- **Model section:**
  - When a model list has been loaded, a picker of the loaded models.
  - Otherwise, a text field.
  - A "Load Models" button.
- **Advanced section:** Context window, input price, output price and "Accepts images". Its footer says these are optional and only affect cost tracking and image attachments.
- Remove Server is destructive and confirmed, at the end of the form.
- The toolbar has Save, which is enabled only when the form is valid. Leaving with unsaved changes asks "Discard changes?" before going back.
- Field errors appear under their field, as today.

## Signing & Runtime screen
- **Signing section:** Team ID as `LabeledContent`, then "Import from SideStore", or "Import Again" once a certificate is imported. Below that, the import result message. The footer is the current certificate explanation shortened to two sentences.
- **Runtime section:** "App runtime: Installed / Missing", with the current missing-runtime guidance as the footer when it applies.

## Developer screen
- It has the current rows, each a push except Lab, which stays a full-screen cover.
- **Build Status** becomes a push instead of a sheet.
- **Share All Runs** shows a share icon and no chevron.
- **"Hide Developer Tools"** becomes a plain button at the bottom that pops back to the root and hides the Developer row. It replaces the toggle.

## Dynamic Type and accessibility
- At accessibility sizes, every `LabeledContent` row stacks its value under its label. Nothing truncates mid-word or clips.
- Icon tiles scale with text.
- Every status that uses colour also has an icon or explicit text.
- The Version row keeps its VoiceOver announcement on unlock.

## Screenshot scenes
- Replace the scroll-position demo scenes (`scrollsToBottom`, `scrollsToWebSearch`, `Task.sleep` scrolling) with route-based scenes that push directly to a screen.
- Required scenes, each in light, dark and AX5:
  - root, empty and filled
  - Anthropic key: saved and valid
  - DeepSeek key: rejected
  - Brave key
  - custom server: empty, filled, and with errors
  - Signing & Runtime: imported and not imported
  - Developer
  - model picker
- Existing e2e scripts are updated to the new scenes and must still pass.

## Testing
- **Unit tests in EditRunKit:**
  - the status table, one test per row;
  - the key screen's enabled and visible rules (Save enabled, Check visible, Remove visible);
  - the custom form's dirty and valid state for Save and the discard prompt.
- **Visual check:** the screenshot sweep above, reviewed against the HIG before it reaches Evan.

## Acceptance
- The root fits on one iPhone screen at the default text size, with developer tools hidden.
- All five key UIs are one view.
- No user-visible capability is lost. Every row and action that exists today is still reachable.
- The full suite and the e2e scripts pass.
