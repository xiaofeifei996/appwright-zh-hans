# Plan: agent providers (OpenAI, DeepSeek, OpenRouter, custom endpoint)

Spec: `docs/specs/2026-12-08-agent-providers.md`. If this plan and the spec disagree, the spec wins. Paths are relative to `host/EditRunKit/Sources/EditRunKit/Agent/` unless they start with `host/` or `scripts/`. Tests live under `host/EditRunKit/Tests/EditRunKitTests/Agent/`. Every step is TDD, so the named test fails before the code changes. Every step ends green on the targeted tests, plus a `swift build` of EditRunKit and a simulator build of the host app (on a simulator UDID) whenever host/ changed.

## Ground rules (every step)
- No live API calls. Tests use `FakeTransport` and `ScriptedBackend`. Model-list fixtures are hand-written JSON in the recorded shape, saved under `Tests/…/Agent/Fixtures/Providers/`.
- `AgentRunner` never branches on provider. It only reads capability values off the model: `contextWindow`, `prices`, `supportsImages`.
- Claude/Anthropic request bytes stay identical. Step 5 locks this with a characterization test before it touches anything. `AgentRunnerPrefixStabilityTests` and `AgentPrefixTests` must pass at every step.
- Worktree setup:
  - symlink `work/dist/*` and `vendor/LiveContainer/Dependencies/*`;
  - run `xcodegen` in `host/`, then `git checkout -- '**/Package.resolved'`;
  - build with `-destination 'id=<UDID>'`, never a generic destination.
- Run builds and the full suite under `heavy`, launched in the background. Run targeted `swift test --filter` directly.

## Step 1: Model identity value type and metadata table
- **Add** `Models/AgentModel.swift`:
  - `enum ModelProvider: String, Codable, CaseIterable { anthropic, openai, deepseek, openrouter, custom }`;
  - `struct ModelPrices { inputPerMTok, outputPerMTok, cacheReadPerMTok?, cacheWritePerMTok? }`;
  - `struct AgentModel: Hashable, Codable, Sendable { provider, id, displayName, contextWindow: Int, prices: ModelPrices?, supportsImages, isReasoning }`.
- **Add** `Models/ModelMetadataTable.swift`. It holds rows keyed by `(provider, idPrefix)`, matched by the longest prefix, and records the source URL and date per row in a comment.
  - Anthropic rows carry prices only (5.5 family: opus 4/20, sonnet 2/10, haiku 0.10/0.50). Cache-write and cache-read prices are derived from today's `Pricing` multipliers (1.25× and 0.05×).
  - OpenAI and DeepSeek rows carry prices, context window and image support.
  - `static func resolve(provider:id:listEntry:) -> AgentModel` merges in order: list values, then the table, then defaults (128k context, no images, no price).
- **Failing tests** in `ModelMetadataTableTests`:
  - longest-prefix match;
  - an unmatched ID gets 128k, no images and `prices == nil`;
  - list values override the table;
  - the Anthropic cache multipliers reproduce today's `Pricing` numbers.
- Fill the table from the official pricing pages; see *Docs to check*.

## Step 2: Model-list parsing per provider
- **Add** `Models/ModelListParser.swift` with one pure function per wire shape, returning `[ModelListEntry]` (`id`, `displayName?`, `contextWindow?`, `prices?`, `supportsImages?`, `isReasoning?`, `created?`).
  - **Anthropic:** reads `data[].id`, `display_name`, `max_input_tokens`, `capabilities` (image input, thinking/effort), `created_at`, and `has_more`/`last_id` for pagination.
  - **OpenAI/DeepSeek/custom:** reads `data[].id` only.
  - **OpenRouter:** reads `name`, `context_length`, `pricing.prompt`/`completion` (USD-per-token strings ×1e6, with `input_cache_read` when present), `architecture.input_modalities`, and `supported_parameters ∋ "reasoning"`.
  - **OpenAI non-chat filter:** a denylist of family substrings: `embedding`, `tts`, `whisper`, `transcribe`, `dall-e`, `gpt-image`, `moderation`, `realtime`, `audio`, `davinci`, `babbage`, `search`, `computer-use`.
- **Default model:** `ModelCatalog.defaultModel(in:lastUsed:)` returns the newest Sonnet-family model (by `created`, else list order); if the list hasn't loaded, the last-used ID.
- **Failing tests** in `ModelListParserTests`: one per provider fixture, the non-chat filter, string-price parsing (including malformed or `"-1"` prices, which become nil), Anthropic pagination, and default picking.

## Step 3: Model-list fetch and disk cache
- **Add** `Models/ModelListClient.swift`. It builds `GET` requests from a `ProviderEndpoint` (base URL, auth style, list path).
  - The key goes only to `endpoint.host`. The header is `x-api-key` plus `anthropic-version` for Anthropic, and `Authorization: Bearer` for the others; no header when the key is empty.
  - Status 200 → `.list`, 401/403 → `.invalid`, anything else → `.error` with the key scrubbed.
  - This replaces `ClaudeBackend.checkKey`/`KeyChecking`: the key check is the list fetch.
- **Add** `Models/ModelListStore.swift`.
  - It stores `{fetchedAt, entries}` per provider. `FileTTLCache` drops expired entries, so the store is either a stale-aware read added to `FileTTLCache` (`readAllowingStale -> (Value, age)?`) or a small new store with the same clock injection.
  - `refreshIfStale(now:)` refetches only when the cache is more than a day old. On a fetch failure it serves the cache. `forceRefresh()` backs the Check button.
- **Failing tests:**
  - a fresh cache does not fetch;
  - a stale cache fetches and replaces;
  - when stale and offline, it returns the cached copy with its age;
  - a 401 keeps the cache and reports invalid;
  - the request host equals the provider host, with no key leaking to another host;
  - an empty key sends no auth header.

## Step 4: Replace `ClaudeModel` with `AgentModel`
Commit this in two steps.
- **4a, EditRunKit core:**
  - **Pricing:** `Pricing.cost(_:prices:)` takes `ModelPrices?`. The served-model lookup moves to a `PriceBook` resolved through `ModelMetadataTable`, falling back to the chat model's prices, so server-side fallback still prices the model that served the turn.
  - **Context guard:** `AgentRunner+ContextGuard.swift:18,39` reads `model.contextWindow`, which is never nil.
  - **Runner:** `AgentRunner` takes `AgentModel` in place of `model: String` (`AgentRunner.swift:177`). The `knownCost` rule at `:756` is unchanged.
  - **Thread codec:** `AgentThreadCodec` writes `"provider"` after `"model"`, and keeps the schema at 1 because the key is additive. A missing provider decodes as anthropic.
  - **Eval record:** `EvalRecord` gains an optional `provider` (nil means anthropic), and its schema stays 2.
  - **Failing tests:**
    - `AgentThreadCodecTests` decodes an old thread (bare `claude-…`) as anthropic, round-trips a new thread with a provider, and decodes an unknown model to a table/default model, never a throw;
    - `PricingTests` covers prices nil → nil, and served-model fallback;
    - `AgentRunnerContextTests` checks that an unknown model gets the 128k guard;
    - an old `EvalRecord` fixture still loads.
- **4b, host:**
  - **Settings model:** `AgentSettingsModel` stores `agentModelProvider` beside `agentModelID`. A missing provider means anthropic, and the default comes from `ModelCatalog.defaultModel`.
  - **Backend factory:** `AgentKit.makeBackend` becomes `(AgentModel) throws -> any AgentBackend`. For now it is Claude-only; the factory arrives in Step 10.
  - **Call sites:** update `AgentChatSession.swift:212`, the UI `displayName` call sites, `AgentE2E.swift:830/889-931`, and the demos.
  - Delete `ClaudeModel.swift`. Update the 5 test files that use it (`ClaudeRequestTests:22-33` now asserts the IDs come through unchanged).
  - **Failing tests:** `AgentSettingsModelTests` covers the legacy defaults with no provider key, and the Sonnet default.

## Step 5: Parameterise the Claude backend by endpoint
- **First, the characterization test.** Add `ClaudeRequestGoldenTests` before any refactor. It fixes system, messages (with thinking, attachment and tool-result images), tools (more than 20 to exercise strict selection) and `dropMismatchedThinking` both ways, then asserts the exact URL, headers and body bytes. Commit it green on the current code.
- **Add** `ClaudeEndpoint { baseURL, auth: .xAPIKey | .bearer, isAnthropic: Bool }` with `.anthropic`, `.deepseek` (`https://api.deepseek.com/anthropic`) and `.custom(url)`.
  - Thread it through `ClaudeRequest.make` (`:5` base URL, `:42-43` beta headers, `:32` `fallbacks`, `:30/:50-58` thinking and effort, `:34/:99/:150-165` `cache_control`, `:106-121` strict tools) and through `ClaudeBackend`.
  - When `!isAnthropic` it sends none of these: beta headers, `fallbacks`, strict, `cache_control`, `drop_block`. It also skips the signature retry at `ClaudeBackend.swift:42`.
  - Thinking on DeepSeek follows its documented behavior (see Docs).
- **Failing tests:**
  - `ClaudeBackendHostTests`: a DeepSeek or custom host sends none of the extras, gets no retry on a signature-shaped 400, and sends the key only to that host;
  - the golden test is still byte-identical for Anthropic.

## Step 6: Image capability plumbing
- `AttachmentExpander` and `ScreenshotExpander` take `supportsImages`. When it is false, they emit a text note in place of the image ("[image not attached: this model can't view images]"), and the screenshot tool result says no image was attached.
- The system-prompt builder appends the "can't see screenshots or attachments" line only when `!supportsImages`, so every Anthropic prompt is unchanged.
- **Failing tests:** expander output with images off; the system prompt with the flag on and off; prefix-stability tests unchanged.

## Step 7: OpenAI request encoder
- **Add** `OpenAI/OpenAIChatRequest.swift`, a pure `make(endpoint:model:system:messages:tools:) -> URLRequest`.
  - **Messages:** `system` first. User text. An assistant message becomes `content` plus `tool_calls[{id,type:"function",function:{name,arguments}}]`. Each result becomes `role:"tool", tool_call_id, content` (text only, with `is_error` as an `"Error: "` prefix). Tool-result images, and Anthropic-shaped `.opaque` image/tool_result blocks from the expanders, move into one user message right after the tool messages, as `image_url` data URIs. Thinking `.opaque` blocks are dropped.
  - **Body:** `stream:true` and `stream_options:{include_usage:true}`. Tools are `type:"function"`, with no `strict`. A reasoning model gets `reasoning_effort:"high"` on OpenAI or `reasoning:{effort:"high"}` on OpenRouter.
- **Failing tests** in `OpenAIChatRequestTests`:
  - parallel tool calls round-trip;
  - the screenshot moves into the following user message;
  - images off gives the text note;
  - `is_error` gets its prefix;
  - thinking is dropped;
  - a reasoning model gets the effort parameter;
  - the auth header is Bearer, and absent when the key is empty.

## Step 8: OpenAI stream decoder
- **Add** `OpenAI/OpenAIStreamAccumulator.swift`, which reuses `SSEParser`.
  - Text deltas emit `.text`. Tool-call deltas are keyed by `index` (falling back to `id`, then position); `id` and `name` come from the first fragment, `arguments` are concatenated, and the first fragment emits `.toolStart` and `.toolInput`. A missing `id` gets a synthesized stable ID. Reasoning deltas (`reasoning_content`/`reasoning`) emit `.thinking` but are not stored. `[DONE]` ends the stream.
  - **Stop reasons:** `stop`→`.endTurn`, `tool_calls`→`.toolUse`, `length`→`.maxTokens` (unparsed args leave `input` nil, as today), `content_filter`→`.refusal("content_filter")`, anything else → `.other`.
  - **Usage:** `cached = prompt_tokens_details.cached_tokens`; `input = prompt_tokens − cached`; `cacheRead = cached`; `output = completion_tokens`. `servedModel` is the chunk's `model`.
- **Failing tests:**
  - a tool call split across 5 chunks;
  - two interleaved parallel calls;
  - usage with cached tokens;
  - each stop reason;
  - a cut-off call under `length`;
  - a missing usage chunk.

## Step 9: OpenAI backend
- **Add** `OpenAI/OpenAIChatBackend.swift: AgentBackend`. It mirrors `ClaudeBackend`'s error mapping (401, 429 with `retry-after`, 5xx/503, then `.http`), key scrubbing, redacted descriptions, and cancellation.
- Extend the neutral `AgentError.isPromptTooLong` to also match `context_length_exceeded` / "maximum context length", which keeps the runner provider-blind.
- **Failing tests** with `FakeTransport`: a full turn, each error status, the key scrubbed from the error body, `RetryingBackend` retrying a 429, and a prompt-too-long body tripping the existing guard path.

## Step 10: Keys, custom endpoint, backend factory
- **Keychain:** add `KeychainKeyStore.openAI/.deepSeek/.openRouter/.custom`, with services `studio.blackpaw.appwright.<p>` and account `api-key`.
- **Custom endpoint:** add `CustomEndpointConfig` (name, base URL, format, model ID, context window 128k, prices?, `supportsImages` false), persisted in UserDefaults, with the key kept in the Keychain.
- **`EndpointURLValidator`** (see Open questions for `.local` names) accepts:
  - `https`;
  - `http` only for `localhost`, `127/8`, `::1`, `10/8`, `172.16/12`, `192.168/16`, `169.254/16`, `fc00::/7`, `fe80::/10`, and `*.local`;
  - nothing else: no userinfo, query or fragment, and no non-http(s) scheme.
- **`AgentBackendFactory.make(model:keys:custom:transport:)`** maps provider to wire format and endpoint, wrapped in `RetryingBackend`. It throws `missingKey` when the provider needs a key and has none. It replaces `AgentKit.live` at `:104-106` and `makeEvalBackend`.
- **Info.plist** via `host/project.yml` `info.properties`: `NSAppTransportSecurity.NSAllowsLocalNetworking = true`, plus `NSLocalNetworkUsageDescription` (iOS prompts for it on LAN access; not in the spec, see Open questions).
- **Failing tests:**
  - a validator table, about 25 accept/reject cases including `http://8.8.8.8` and `http://evil.com`;
  - the factory picks the right backend and host for each provider;
  - the custom key is sent only to the custom host;
  - config persistence round-trips.

## Step 11: Providers settings and grouped pickers
- **`ProvidersSettingsModel`** (testable) holds per provider: key field, Check (`forceRefresh`), and status (unchecked, valid with count and fetch age, invalid, error, offline-cached). The custom endpoint has its own form, with inline URL validation and a model picker that falls back to a typed ID when `/models` fails.
- **`ModelPickerModel`** (testable):
  - groups models from providers that have a key, plus a configured custom endpoint;
  - provider order: Anthropic, OpenAI, DeepSeek, OpenRouter, Custom;
  - searches when a group has more than 12 models (case-insensitive across ID and display name);
  - refreshes stale lists when it opens.
- **Views:** `AgentSettingsView` gets a Providers section. `AgentPromptSheet` (new chat) and the settings model row use the grouped picker. Existing chats show their stored provider and model read-only.
- **Failing tests:**
  - grouping and order;
  - a provider without a key is hidden;
  - the search filter;
  - a stale list triggers a refresh;
  - the settings model status transitions.
- UI styling is a TDD exception; it is verified by screenshots in Step 13.

## Step 12: Eval
- `AgentEvalView` uses `ModelPickerModel` in eval mode: an unpriced model is disabled with the reason "No prices, so the budget cap can't be enforced". `EvalCostEstimate` (`EvalRecord.swift:44-67`) takes `ModelPrices`.
- **Failing tests:** `EvalRunnerTests` runs on a priced OpenAI model; an unpriced model can't start an eval; the estimate uses the model's prices.

## Step 13: E2E and screenshots
- **E2E transport:** `FakeTransport` is test-only, so add a `#if DEBUG` `ScriptedTransport` in Sources (or move `FakeTransport` there).
- **E2E scenario:** add an `AgentChatE2E` variant behind `-agent-chat-e2e -provider openai`. It drives the real `OpenAIChatBackend` over scripted SSE chunks recorded in the shape of the Step 8 fixtures, and covers a tool call, a screenshot moved into a user message, and the final answer. `scripts/sim-agent-chat-e2e.sh` gets a `--provider openai` pass.
- **Screenshots:** add `scripts/sim-agent-providers-screens.sh` and debug scenes: Providers settings (empty, keyed and valid, invalid, custom form with a URL error), the grouped new-chat picker, and picker search. Shoot each in light, dark and AX5 into `work/dist/screens/`. Inspect every frame against the HIG before posting (memory: inspect-screenshots-before-posting).
- **Cleanup:** shut down and delete created simulators; remove custom DerivedData.

## Step 14: Integration gate
- Run the full EditRunKit suite (about 2,800 tests), the host build, every `sim-agent-*e2e.sh`, and the prefix-stability and golden tests, all under `heavy` in the background, after a load-average check.
- Then the orchestrator's fresh-context review: `review`, plus `review.security` for the key-to-host routing and the validator. Memory says `review.security` stalls on big diffs, so scope it to Steps 3 and 10 and cap its timeout.

## Docs to check at implementation (cite URL and date in code comments)
- **OpenAI Chat Completions streaming:** `delta.tool_calls[].index/id/function.{name,arguments}` fragment rules; `stream_options.include_usage` and the final empty-`choices` usage chunk; `prompt_tokens_details.cached_tokens`; `finish_reason` values; `max_completion_tokens` vs `max_tokens`; `reasoning_effort` values; image `image_url` data URIs inside `role:user` (and confirm they're rejected in `role:tool`).
- **OpenRouter:** the `/api/v1/models` fields (`pricing.*` strings, `input_cache_read`, `architecture.input_modalities`, `supported_parameters`); the `reasoning` parameter shape; usage field names in the stream.
- **DeepSeek Anthropic endpoint:** which fields it ignores or rejects (`thinking`, `output_config.effort`, `cache_control`, `tool_choice`); whether thinking blocks come back signed and must be replayed; the auth header (`x-api-key` vs Bearer); `GET https://api.deepseek.com/models` shape and auth; DeepSeek pricing and context per model.
- **Anthropic `/v1/models`:** the `capabilities` object shape (image input, thinking/effort keys); `max_input_tokens`; pagination (`limit`, `after_id`, `has_more`); ordering by `created_at`.
- **Pricing pages** for the metadata table (Anthropic, OpenAI, DeepSeek), with the date recorded.
- **Apple:** whether `NSAllowsLocalNetworking` covers raw private IPs and `.local`; when `NSLocalNetworkUsageDescription` is required.

## Risks
- **Byte-identity.** Steps 4 and 5 touch the hot request path. The golden test from Step 5 lands first; if it needs updating at any point, stop and escalate.
- **Image re-shaping.** The expanders emit Anthropic-shaped `.opaque` JSON, so the OpenAI encoder parses that shape. This is less churn than a neutral image case, but it couples the encoder to the expanders. A test fixture shared with the expanders guards it.
- **Max output tokens.** Claude sends 64,000. Many OpenAI-format models reject that much (400). The plan omits the max on OpenAI-format requests and lets the provider apply its own model maximum. Confirm this against the docs.
- **Missing usage.** Local servers may not send usage. The turn then reports zero usage; that's harmless on unpriced models but undercounts on priced ones. Recommendation: mark the turn unpriced when no usage chunk arrives.
- **List size.** OpenRouter's tools-capable list is large (hundreds), and search has to stay responsive at AX5.

## Open questions (the spec doesn't settle these; recommendations given)
1. **Thread schema:** add the `provider` key without bumping schema 1. A downgraded build would run a non-Claude model ID against Anthropic. Recommendation: accept that; there is no downgrade path.
2. **Custom Claude-format auth:** `x-api-key`, or Bearer? Recommendation: `x-api-key` plus `anthropic-version`, matching LiteLLM and most proxies, with no per-endpoint toggle.
3. **`.local` hostnames:** do they count as "private LAN" for http? Recommendation: yes. Ollama on a Mac is usually reached as `name.local`.
4. **`NSLocalNetworkUsageDescription`:** this permission prompt isn't in the spec but is needed for LAN servers. Recommendation: add it, with copy like "Connect to model servers on your network."
5. **Served-model pricing on fallback, non-Anthropic hosts:** price by the requested model. Only Anthropic does server-side fallback.
6. **Removed keys:** when a chat's provider key is removed, the chat shows the existing missing-key error with a Settings link. It does not silently switch providers.
7. **New-chat default:** the spec says Sonnet, while today's default is Opus (`ClaudeModel.swift:8`). Per the spec, fresh installs get Sonnet. Existing users keep their stored `agentModelID`.

## Resolved (orchestrator, 2026-12-08)
1. Thread schema: add `provider` without a bump. Accepted, since there is no downgrade path.
2. Custom Claude-format auth: `x-api-key` plus `anthropic-version`, no toggle.
3. `.local` hostnames count as private LAN for http.
4. Add `NSLocalNetworkUsageDescription`: "Connect to model servers on your network."
5. Non-Anthropic hosts: price by the requested model.
6. Removed key: show the existing missing-key error with a Settings link. Never switch providers silently.
7. New-chat default: keep today's behavior, which is the newest **Opus**-family model in the fetched list. The spec's "Sonnet" line was an orchestrator slip and has been corrected in the spec. Existing users keep their stored ID.
- Risk, max output tokens: omit the max on OpenAI-format requests unless the docs require it.
- Risk, missing usage: when no usage chunk arrives, mark the turn unpriced (knownCost = false), never zero cost.
