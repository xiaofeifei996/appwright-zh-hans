# Agent providers: OpenAI, DeepSeek, OpenRouter, custom endpoint

Status: approved by Evan 2026-12-08. Decisions from Evan, 2026-12-08: both wire formats (option A); model lists fetched from every provider, not hardcoded (supersedes "built-in lists").

## Goal

Let the coding agent run on models from other providers, not only Claude. A chat stays on the provider and model it started with.

## Providers and wire formats

| Provider | Wire format | Base URL | Model list source |
|---|---|---|---|
| Anthropic | Claude Messages (unchanged) | api.anthropic.com | `GET /v1/models` |
| OpenAI | OpenAI Chat Completions | api.openai.com/v1 | `GET /v1/models` |
| DeepSeek | Claude Messages | api.deepseek.com/anthropic | `GET /models` on its OpenAI-format base |
| OpenRouter | OpenAI Chat Completions | openrouter.ai/api/v1 | `GET /api/v1/models?supported_parameters=tools` |
| Custom | user picks either format | user-entered | `GET …/models`, else a typed ID |

- No model IDs are hardcoded. Each provider's list is fetched with the user's key and cached on disk. It refreshes when a picker opens if the copy is more than a day old, works offline from the cache, and the Check button refetches it.
- Model metadata comes from the list response where the provider sends it:
  - Anthropic: `display_name`, `max_input_tokens`, and `capabilities` (image input, thinking or effort support).
  - OpenRouter: name, `context_length`, `pricing.prompt` and `pricing.completion` (USD per token, as strings), and `architecture.input_modalities`.
  - OpenAI, DeepSeek and custom: IDs only.
- What the lists don't carry comes from one small metadata table keyed by model-ID prefix: per-MTok prices for Anthropic, OpenAI and DeepSeek, plus context window and image support for OpenAI and DeepSeek. Only OpenRouter publishes prices through its API. Fill the table from official pricing pages at implementation time, and record the source URL and date. A model that matches no row gets context 128k, no images and no price ("—").
- OpenAI's list includes non-chat models (embeddings, audio, image, moderation). Hide the known non-chat families.
- Anthropic and new-chat defaults: when no model was picked before, pick the newest Opus-family model in the fetched list (today's default family); if the list hasn't loaded, use the last-used model ID.
- OpenAI uses Chat Completions, not Responses. That one format also covers OpenRouter and the local servers (Ollama, LM Studio, vLLM, LiteLLM).

## Model identity

- Replace the closed `ClaudeModel` enum with a value type: provider, model ID, display name, context window, prices (optional), supportsImages, and a reasoning flag. It is built from the fetched list plus the metadata table.
- Threads store provider plus model ID. Threads saved before this change (a bare `claude-…` ID) load as Anthropic. Old eval records keep loading.
- The new-chat, settings and eval pickers list models from every provider that has a key, or the custom endpoint once it is configured. They are grouped by provider, with search when a group is long.

## Backends

- **Claude Messages backend:** today's `ClaudeBackend`, parameterised by base URL and auth header. On non-Anthropic hosts (DeepSeek, Claude-format custom endpoints) it sends no Anthropic-only extras:
  - no `anthropic-beta` headers;
  - no server-side fallback;
  - no strict tools;
  - no `cache_control`;
  - no thinking-signature retry.
  It follows that host's documented thinking behavior.
- **New OpenAI Chat Completions backend**, behind the existing `AgentBackend` seam:
  - **Messages:** encodes system, user, assistant `tool_calls` and `role: tool` results. Tool results are text only. A tool-result image (screenshot) moves into a user message right after the tool messages; when the model can't take images, it becomes a text note.
  - **Streaming:** decodes the SSE stream into `AgentTurn`, keeping provider tool-call IDs.
  - **Stop reasons:** `stop` → end turn, `tool_calls` → tool use, `length` → max tokens, `content_filter` → refusal. A cut-off tool call follows today's max_tokens handling.
  - **Usage:** cached prompt tokens are subtracted from input and counted as cache reads.
  - **Errors:** `is_error` is carried as a text prefix.
  - **Reasoning:** reasoning models get high effort in the provider's parameter. Reasoning text is not replayed.
  - **Tools:** no strict mode.
- Thinking-drop and signature handling stays inside the Claude backend. `AgentRunner` must not branch on provider.
- Models without image input get a system-prompt line saying they can't see screenshots or attachments. The screenshot tool still runs, and its result says no image was attached.

## Keys, endpoints and settings

- One Keychain item per provider, plus the custom endpoint's key (optional, since local servers often need none). Settings has a Providers section: each provider's key field, Check, and status.
- The key check is the model-list fetch itself.
- **Custom endpoint** (one only): name, base URL, format, key, model (picked from its `/models` list, or typed when the server has none), context window (default 128k), optional input and output prices, and supportsImages (default off).
- **URL validation:** https is required, except plain http to localhost or a private LAN address, so local servers work. That needs ATS local networking in Info.plist. Malformed URLs are rejected inline.
- A key is only ever sent to its own provider's host.

## Cost, context and eval

- Cost uses the model's prices. A model with no prices shows "—" and adds nothing to totals; the existing knownCost rules apply.
- The context guard uses the model's context window. It is never disabled for lack of a window: the custom default or the catalog value applies.
- The eval can run on any model that has prices. Unpriced models are disabled in the eval picker with a reason, because the budget cap can't be enforced without prices.

## Out of scope

- Switching provider mid-chat.
- More than one custom endpoint.
- OpenAI Responses API.
- Strict tools outside Claude.
- Live API calls during development: tests use the faked `HTTPTransport` and `ScriptedBackend`.

## Testing

- Unit tests:
  - OpenAI encoder and decoder against recorded-shape fixtures: tool calls split across stream chunks, parallel tool calls, a tool-result image moved into a user message, usage with cached tokens, each stop reason.
  - Claude backend on a non-Anthropic host sends none of the Anthropic-only extras.
  - Thread decoding: old and new formats.
  - Model-list parsing for each provider, metadata merge (list plus table plus defaults), non-chat filtering, cache age and offline fallback.
  - Custom URL validation.
  - Price and context lookup.
- E2E: one existing chat scenario rerun through the OpenAI backend with a scripted transport.
- Screenshots of the Providers settings, the grouped picker and picker search (light, dark, AX5).
