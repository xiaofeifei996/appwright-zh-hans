# Running cost total per chat

Status: approved by Evan 2026-12-09. Placement chosen: "A: header" (2026-12-09).

## Goal
Show what a chat has cost so far in the chat header subtitle. It updates live while the agent works. Example: "Opus 5.5 · 48k tokens · $0.42".

## What counts
The total is the sum of:
- every finished request's `costUSD`;
- every review's cost, including reviews that were later replaced by a new Review run;
- the running request's `knownCostUSD`, live, while a request or review is in progress.

A request, review or running request is **unknown** when its cost is nil, or when it has an unpriced turn. An unknown item adds nothing to the known sum, but it marks the total as partial.

Examples of unknown cost: a custom server with no prices, a missing usage chunk, or a served model that isn't in the price table.

## Display (pure function, unit tested)
| Known sum | Any unknown? | Subtitle cost part |
|---|---|---|
| no requests yet | no | omitted |
| 0 | yes | omitted (nothing known to show) |
| > 0 and < $0.01 | no | "<$0.01" |
| ≥ $0.01 | no | "$0.42" (always 2 decimals) |
| > 0 | yes | "≥ $0.42"; a partial sum under a cent shows "≥ $0.01" |

The model and token parts of the subtitle are unchanged.

## Accuracy fixes in scope
1. **Replaced reviews keep counting.** When a new review replaces an old one, add the old review's cost to a persisted per-request `replacedReviewCostUSD`. That field is optional and decodes as nil in old threads, so the schema version does not change. If the old review's cost was unknown, mark the request with `replacedReviewCostUnknown`.
2. **Relaunch-interrupted requests carry their known cost.** When the app relaunches mid-request, the interrupted summary uses the saved progress's `knownCostUSD` and `hasUnpricedTurn` where they exist, instead of `costUSD: nil`.

`AgentThread.totalCostUSD` is replaced by the new total type. Its two test assertions move to the new tests.

## Accessibility
- At accessibility text sizes the subtitle is hidden today. Show the cost in the accessibility-size principal item, wrapping instead of truncating.
- Add the cost to the header's VoiceOver label: "Cost so far: 42 cents", or "at least 42 cents" when partial.

## Out of scope
- Chat list rows and a cost breakdown screen (options B and C).
- Cost of failed attempts the API never returned usage for, such as a stream dropped mid-response.
- Anthropic 1-hour cache write pricing.

## Testing
- Unit tests in EditRunKit for the total type:
  - each row of the display table;
  - live progress added to the stored total;
  - a replaced review still counted;
  - unknown items marking the total partial;
  - an old thread JSON without the new fields decoding cleanly.
- Unit test for the interrupted-request summary carrying the known cost.
- Screenshots of the chat header in light, dark and AX5 for these cases: priced, partial, under a cent, and live while running.
