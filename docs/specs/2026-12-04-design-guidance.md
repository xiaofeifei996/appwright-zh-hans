# Design guidance for the agent: our guide and live Apple docs

Owner: Evan. Created 2026-12-04. Builds on the agent (Stage 4/5) and agent questions.

## Goal
Apps the agent builds look and feel like good native iOS apps. The agent gets two sources:
- a compact design guide we write, for taste, layout and patterns;
- a tool that looks up Apple's live documentation, the HIG and the SwiftUI API, for specifics.

## Decisions (Evan, 2026-12-04)
- **Both.** Our guide covers taste and layout; the docs tool is for checking a specific API or HIG page.

## Design
1. **Design guide** (bundled with the app, in our own words).
   - **Content:** about 10 short topics as Markdown, each at most about 800 tokens:
     - `overview`
     - `layout-spacing`
     - `typography`
     - `color-dark-mode`
     - `navigation`
     - `lists-forms`
     - `controls`
     - `sf-symbols`
     - `feedback-empty-states`
     - `accessibility`
     - `motion`
   - **What each topic has:** principles paraphrased from the HIG, the SwiftUI idioms that carry them out (for example, system fonts and Dynamic Type, semantic colours, `NavigationStack`, `List`/`Form` styles, `ContentUnavailableView`, `.sensoryFeedback`), and a short "avoid" list.
   - **Licensing:** no Apple text is copied.
   - **Authoring:** written with design judgement, then reviewed.
   - **Location:** `host/Resources/DesignGuide/*.md`, loaded through an injected provider so EditRunKit tests can use fixtures.
   - **Tool `design_guide(topic)`** returns the topic text. An unknown topic returns an error that lists the valid topics.
2. **Apple docs tool `apple_docs(path)`.**
   - **Input `path`:** a DocC path such as `documentation/swiftui/button` or `design/human-interface-guidelines/buttons`.
     - It is checked against `^(documentation|design)/[a-z0-9_.:()/-]{1,160}$` (method pages use `(`, `:` and `)`), with no `..`.
     - Only the host `developer.apple.com` is used.
   - **Fetch:** the host fetches `https://developer.apple.com/tutorials/data/<path>.json`. This is the DocC render JSON that the docs site itself loads; it was checked on 2026-12-04 and returns 200 JSON for both trees.
     - The client identifies itself generically, with no user data.
     - The timeout is 10 s.
   - **Conversion:** the JSON becomes compact text: title, abstract, declaration, platform availability, discussion paragraphs and lists, and the titles and paths of its topic sections and "see also" entries, so the agent can navigate further.
     - Images, video and other media (inline code listings are kept, capped at 20 lines) are dropped.
     - The result is capped at about 12 KB, with a truncation note.
   - **Cache:** converted results are cached on the device only, for 7 days, keyed by path. They are never bundled or committed.
   - **Errors:** offline, 404 or a bad path give an error result such as "Couldn't load <path> (404). Try a parent page such as documentation/swiftui."
   - **Caps:** at most 6 `apple_docs` calls per request; the 7th returns "decide from what you know". `design_guide` calls aren't capped beyond the normal turn cap.
3. **System prompt.** One short section:
   - Before writing the UI of a new app, read `overview` and the topics relevant to the app.
   - Use `apple_docs` when unsure about an API's shape or availability for the iOS SDK in use, not by habit.
   - Prefer system components and semantic styles over custom drawing.
   - The guide's topic list is included in the prompt, at about 1 line per topic.
4. **UI and records.**
   - Agent log rows: "Read design guide: Layout & spacing" and "Looked up Apple docs: SwiftUI › Button" (from the fetched title).
   - `agent.json` gains `designGuideReads` and `docsLookups` counts per request.

## Out of scope
- Docs search: the agent navigates by path and the topic links.
- Offline copies of Apple docs, and docs for frameworks beyond what the agent asks for.
- Visual design review of the agent's output, such as screenshot critique by the model.

## Verification
- **Unit tests (EditRunKit):**
  - the path validator: good paths, `..`, a foreign scheme, too long, uppercase;
  - the DocC-to-text converter on synthetic fixtures shaped like DocC (no copied Apple text), covering a symbol page, an article page, missing sections and the size cap;
  - the cache: a hit, expiry, and a corrupt entry;
  - error results for offline and 404;
  - `design_guide`: a known topic, and an unknown topic listing the valid ones;
  - the 7th docs call returns the cap error;
  - the prompt includes the topic list;
  - the tool specs pass the existing schema guard test.
- **Guide content:** a test checks that every listed topic file exists, is non-empty and is under the size budget. A fresh-context reviewer reads the guide for accuracy against the current HIG and for copied text.
- **Simulator:**
  - One real `apple_docs` fetch, keyless and with no Claude call, of `documentation/swiftui/button` and `design/human-interface-guidelines/buttons`. Output stays under the cap and has a title and abstract.
  - Scripted agent e2e: `design_guide` and `apple_docs` calls appear in the log and records.
- **Live (Haiku, within the $5 budget):** one smoke on "make me a habit tracker" to check that the agent reads the guide before its first write.
- **Optional design check, only with Evan's approval at the time (about $0.50 on Sonnet):** build 2 prompts with the guide and the docs tool off and on, and post screenshots side by side.
- **Device (Evan):** a new app via the agent; judge whether it looks more native than before.
- **Done:** a docs/history/RESULTS.md section covering guide reads and docs lookups per request on the smoke, the cost, and the device verdict.
