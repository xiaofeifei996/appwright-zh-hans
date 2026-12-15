# Plan: design guidance (`design_guide` + `apple_docs`)

Spec (source of truth): `docs/specs/2026-12-04-design-guidance.md`. Conventions: `docs/plans/2026-12-04-agent-questions.md`.
Paths: `ERK = host/EditRunKit/Sources/EditRunKit/Agent`, tests in `host/EditRunKit/Tests/EditRunKitTests/Agent` (`T/`).

## What this plan assumes from crash monitoring (lands first; Chunk E1/E2)
- `AgentTools.Definition` parameters gain `type` (string/integer) and `required`. Both new tools take one required string, so they fit either shape. If E1 hasn't merged, they still fit the current all-string table.
- `ToolCall` gains `.run(seconds:)`, `Caps` gains `maxRuns`, and `Progress` gains `runs`/`lastRun`/`runningSeconds` (read with `decodeIfPresent`). New fields here follow the same pattern.
- The exhaustive switches (`ProjectToolExecutor.run`, `AgentRunner.target(of:)`) gain one more case each. Rebase conflicts should be mechanical.

## Findings that shape the design
1. **The DocC shape** (button.json 58 KB, HIG buttons.json 70 KB):
   - Top-level keys: `metadata{title, role, roleHeading, modules[], platforms[{name,introducedAt,deprecated?,beta?}]}`, `abstract[inline]`, `hierarchy.paths`, `primaryContentSections[kind: declarations|mentions|content]`, `topicSections[{title, identifiers}]`, `seeAlsoSections`, and `references{id: {type: topic|image|video|link, title, url}}`.
   - Inline node types: `text`, `codeVoice`, `emphasis`, `strong`, `reference` (resolved through `references`), `image`.
   - Block node types: `heading`, `paragraph`, `unorderedList`/`orderedList`, `codeListing`, `aside`, `table` (`rows`), `image`, `video`.
   - HIG pages have no platforms and no topics. Their navigation comes from `reference` nodes inside the content.
2. **Topic links use `(`, `:` and `)`.** This is the pattern problem above; see open question 1.
3. **The guide's topic list is fixed by the spec.** So the slugs, titles and one-line prompt hints live in a constant in EditRunKit (`DesignGuideCatalog`). The system prompt stays a static string, which keeps it cacheable, and the provider supplies only the topic text.
4. **These tools don't touch the project.** The runner handles them through an injected `AgentReference` dependency, like `askUser`. When it is nil (`EvalRunner`, older paths), the result is the error "Design guidance isn't available here."

## Chunk A: pure pieces (EditRunKit, no runner changes)
**A1. `ERK/Docs/DocsPath.swift`**
- `DocsPath.validate(_:) -> Result<String, ToolInputError>`:
  - trims whitespace and one leading `/`;
  - applies the pattern constant;
  - rejects `..`, `//` and a trailing `/`;
  - accepts a `.json` suffix and drops it;
  - builds `url(for:)` from `https://developer.apple.com/tutorials/data/` + path + `.json`, and nothing else.
- Failing tests (`DocsPathTests`): good paths in both trees, `..`, a foreign scheme (`https://evil/...`), 121 characters, uppercase, leading `/` (accepted), and a URL host that is always `developer.apple.com`.

**A2. `ERK/Docs/DocCRenderConverter.swift`**
- `convert(_ data: Data, path:) throws -> DocsPage {title, label, text}`.
  - `label` is "SwiftUI › Button", built from `metadata.modules[0].name`, or "HIG" for `design/`.
- Text order:
  1. `# title` (plus `roleHeading`)
  2. `path:`
  3. abstract
  4. `Declaration:` (the declaration tokens joined)
  5. `Availability: iOS 13.0+, …`, marking deprecated and beta
  6. the content sections: headings → `##`, lists → `- `, asides → `Note: …`, table rows → `a | b`, `codeListing` → fenced code capped at 20 lines
  7. `## Topics` / `## See also`, as `- Title — path`, at most 40 links, paths taken from the reference `url` without its leading `/`
- Inline nodes: `codeVoice` → backticks; emphasis and strong → plain text; a `reference` → its title.
- Dropped: images, video, and unknown node types (whose children are still walked).
- Cap: 12,288 UTF-8 bytes. The header and link block are measured first, and the discussion is cut first, at a line boundary, ending with `[Truncated: page is longer. Follow a link above or below for detail.]`.
- Failing tests (`DocCRenderConverterTests`) use **synthetic** fixtures in `T/Fixtures/DocC/`, invented text only:
  - `symbol.json`: a declaration, platforms with one deprecated, topics, see-also, and an image that must not appear;
  - `article.json`: HIG-style with an aside, a table and inline references;
  - `minimal.json`: title only, so missing sections are skipped without any empty headers;
  - a generated oversized page: the result is ≤ 12 KB, keeps the links and carries the note;
  - non-JSON input or a missing `metadata.title` throws.

**A3. `ERK/Docs/DocsCache.swift`**
- `protocol DocsCaching { get(path) -> DocsPage?; put(path, page) }`.
- `FileDocsCache(directory:, clock:, ttl: 7 days)` stores one JSON file per path at `SHA256(path).hex + ".json"` (CryptoKit), as `{path, fetchedAt, page}`.
- Expiry and corrupt files count as misses, and the file is deleted. Writes are atomic. Only successful conversions are cached.
- Failing tests (`DocsCacheTests`, temp directory, fake clock): a hit; a miss at 7 days + 1 s; a corrupt file is a miss and is removed; a stored path that doesn't match the requested one is a miss.

**A4. `ERK/Docs/AppleDocsLookup.swift`**
- Fetcher: `protocol DocsFetching: Sendable { func fetch(_ url: URL) async throws -> (status: Int, data: Data) }`.
- `AppleDocsLookup(fetcher:, cache:)`, method `lookup(path) async -> DocsResult`, where `DocsResult` is `.page(DocsPage)` or `.error(String)`:
  - checks the cache first;
  - a non-200 status gives "Couldn't load <path> (404). Try a parent page such as documentation/swiftui." (the parent is the path with its last component removed);
  - a thrown `URLError`/offline gives "(offline)";
  - a converter failure gives "(unreadable page)";
  - a cancellation is rethrown.
- `URLSessionDocsFetcher` (EditRunKit, next to `URLSessionTransport`):
  - an ephemeral configuration, `urlCache = nil`, no cookies (the URLCache lesson);
  - a 10 s timeout;
  - `User-Agent: EditRun-Docs/1`, with no user data;
  - redirects are allowed only to `developer.apple.com`.
- Failing tests (`AppleDocsLookupTests`, fake fetcher): 404 text names the parent, offline, a cache hit skips the fetcher, and a success is cached.

**A5. `ERK/DesignGuide.swift`**
- `DesignGuideCatalog.topics: [(slug, title, hint)]` holds the 11 slugs from the spec, in the spec's order.
- `protocol DesignGuideProviding: Sendable { func text(for slug: String) -> String? }`.
- `AgentReference { guide: DesignGuideProviding; docs: AppleDocsLookup }`.
- Unknown topic message: "Unknown topic "x". Topics: overview, layout-spacing, …".
- Tests: a known topic returns the provider's text, and an unknown topic lists all 11.

**Verify:** `cd host/EditRunKit && swift test --filter 'DocsPath|DocCRender|DocsCache|AppleDocsLookup|DesignGuide'`

## Chunk B: tools, runner, prompt, records (EditRunKit; review with `review.concurrency`)
**B1. Tools.**
- `ToolCall` gains `.designGuide(topic:)` and `.appleDocs(path:)`.
- Two new `Definition`s: `design_guide(topic)`, whose description lists the slugs, and `apple_docs(path)`.
- The validator runs `DocsPath.validate` for `apple_docs`. Topic validity is checked in the runner, because that message belongs to the provider.
- `ProjectToolExecutor.run` returns "handled by the runner" for both new cases.
- Tests (`ToolValidatorTests`): both specs are present; the existing count-keyword guard passes; a bad path is a validation error; the existing specs are byte-identical.

**B2. Runner.**
- `AgentRunner.init(reference: AgentReference? = nil)`, and `AgentChat.init`/`makeRunner` pass it through.
- In `runTools`:
  - `.designGuide` → the text, or the unknown-topic error. Appends the log entry `.readDesignGuide(topic:)`; `designGuideReads += 1` on success.
  - `.appleDocs` checks `docsLookups >= caps.maxDocsLookups (6)` first and, if so, returns the error "You've looked up Apple docs 6 times in this request. Decide from what you know."
  - Otherwise `phase = .tool`, await the lookup, `docsLookups += 1` (both errors and hits count), and append `.lookedUpDocs(path:, label:)` or `.toolError`.
  - A cancellation during the fetch returns `.cancelled`.
- `Progress` gains `designGuideReads` and `docsLookups` (`decodeIfPresent`).
- Failing tests (`AgentRunnerReferenceTests`, ScriptedBackend plus a fake fetcher):
  - the guide text reaches the `tool_result`;
  - the 7th docs call gets the cap error and the fetcher is called 6 times;
  - a nil reference gives the error;
  - cancelling during a slow fetch gives `.cancelled` and a valid thread;
  - the counters survive a resume through `Progress`.

**B3. Prompt.**
- `AgentPrompt.system` gains a `Design:` section, following the spec's three rules, plus one line per catalog topic (`- slug: hint`). Under "Tools:" it gains a line for each new tool.
- Tests (`AgentPromptTests`): every slug appears, and both tool names appear.

**B4. Log and records.**
- `AgentLogPresentation` rows:
  - "Read design guide: Layout & spacing" (catalog title), symbol `book`;
  - "Looked up Apple docs: SwiftUI › Button", symbol `doc.text.magnifyingglass`.
  - Neither appears in the digest.
- `AgentRequestSummary` and `AgentRunRecord` gain `designGuideReads: Int?` and `docsLookups: Int?`. `makeRecord` fills them, and `agent.json` gets them.
- Tests: the row text; an old `agent.json` or thread decodes with nil; a golden old-`Kind` fixture still decodes.

**Verify:** `swift test --filter 'ToolValidator|AgentRunner|AgentPrompt|AgentLogPresentation|AgentRunRecord|AgentThreadCodec'`

## Chunk C: host wiring
**C1.**
- `host/Sources/Agent/BundleDesignGuideProvider.swift` reads `Bundle.main` `DesignGuide/<slug>.md`.
- `project.yml` adds `Resources/DesignGuide` as a `type: folder, buildPhase: resources` entry. Then run `cd host && xcodegen generate`.
- `AgentKit` builds an `AgentReference` with a `FileDocsCache` in `Caches/AppleDocs` and a `URLSessionDocsFetcher`, and injects it into `AgentChatSession` and the one-shot path.

**C2. Guide content test (`DesignGuideContentTests`).**
- It reads `host/Resources/DesignGuide` through a `#filePath`-relative path.
- It checks that each of the 11 slugs exists, is non-empty and is ≤ 3,600 bytes (a named constant: about 800 tokens at roughly 4.5 bytes/token), and that no extra `.md` files are present.
- **It lands after the content branch** (`leo/design-guide-content-1311`) merges.

**C3. `-docs-probe` launch mode (host) + `scripts/sim-docs-probe.sh`.**
- It uses the real fetcher, no Claude call and no key.
- It fetches `documentation/swiftui/button` and `design/human-interface-guidelines/buttons`, then fetches button again.
- It writes `Documents/docs-probe.json` with `{path, bytes, title, hasAbstract, cacheHit}`.
- It prints `DOCS PROBE PASS` when both are ≤ 12 KB with a title and an abstract, and the second button fetch is a cache hit.

**C4. Scripted e2e.**
- The `-agent-e2e` ScriptedBackend script gains `design_guide(overview)` and `apple_docs(documentation/swiftui/list)` before its first write, served by a stub fetcher that returns a synthetic fixture.
- `AgentE2EVerdict` adds two checks: the log rows are present, and `agent.json` has `designGuideReads: 1, docsLookups: 1`. Write these test-first in `AgentE2EVerdictTests`.

**Verify (UI/wiring is a TDD exception except C2 and C4's verdict):** `heavy scripts/sim-docs-probe.sh` and `heavy scripts/sim-agent-e2e.sh`, both in the background.

## Chunk D: live smoke (Haiku, one run; ask Evan before a re-run)
- Command:
  `AGENT_API_KEY="$ANTHROPIC_API_KEY" scripts/sim-agent-live.sh "make me a habit tracker" claude-haiku-5-5 -agent-answers you-decide`
- `agent-live-verdict.py` prints `guide_reads`, `docs_lookups`, `guide_before_first_write=yes/no` and the cost. These are reported, not gated.
- The optional on/off Sonnet comparison runs only with Evan's approval at that time.
- Done: a `docs/history/RESULTS.md` section with the reads and lookups per request, the cost, and the device verdict (filled in later).

## Review gates (bar: fix P0/P1 and anything a real user can hit; record the rest as accepted risks)
- **Reviews:** A → `review.security` (path validation, host pinning, cache file names, untrusted JSON); B → `review.concurrency`; C+D → `review`.
- **Re-review:** only when a round finds a P0/P1, and only on the fix delta.
- **Merge gate:** full `swift test` plus both sim scripts under `heavy`.

## Dispatch sizing
- A: `implement`, medium.
- B: `implement`, high (it depends on A and on crash monitoring having merged).
- C, D: `implement`, medium, after B and the content merge.

## Risks
- **Prompt injection through docs text.** The fetched text is untrusted. The result is plain tool text, and the tools available to the agent are project-local. Accepted risk, but add a test for one thing: the converter emits no `references` URLs outside `developer.apple.com` paths (`link`-type references are shown by title only).
- **DocC schema drift.** The converter tolerates unknown nodes. The probe script is the canary.
- **Unbounded cache growth.** Expired entries are deleted only when read again. Accepted (small, and stored in the Caches directory, which the OS can purge).

## Open questions (real decisions)
1. **Path pattern.** Widen it to `^(documentation|design)/[a-z0-9_.:()/-]{1,160}$`, still rejecting `..` and `//`? Without that, the agent can't open any initializer or method page that a topic list points it to. Recommend yes. It's a spec amendment, so Evan approves it.
2. **Code listings.** The spec drops "code-listing assets". I read that as media only, so the plan keeps inline `codeListing` text capped at 20 lines, because it is the most useful API detail. Confirm, or drop it entirely.

## Orchestrator resolutions (2026-12-04)
1. Path pattern: widen it to `^(documentation|design)/[a-z0-9_.:()/-]{1,160}$`, still rejecting `..` and `//`. Initializer and method pages need it. The spec has been amended. This is a technical detail inside the approved scope, and Evan has been told.
2. Code listings: keep inline `codeListing` text, capped at 20 lines. Only media is dropped.
