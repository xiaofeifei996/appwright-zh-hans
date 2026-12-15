# Web reading and search for the agent

Owner: Evan. Created 2026-12-05. Evan asked for "our own web fetch" with "some creative way to reduce token use", and chose Brave Search with his own key.

## Goal
The agent can search the web and read pages while it builds an app, without big pages driving up token cost.

## Today
- The agent can read Apple's docs (`apple_docs`) and download asset files (`download_asset`). It cannot read an arbitrary page or search.
- `AppleDocsLookup` already provides a guarded fetcher, a 12 KB output cap and a 7-day file cache. `download_asset` uses `AssetURLGuard`, which allows public https only, blocks private ranges, checks redirects and checks the peer address.

## Design
1. **`read_page(url, query?, section?, links?)`** runs on the device.
   - **Fetch:** reuse the `AssetURLGuard` policy, so only public https, at most 3 redirects with every hop checked, and the post-connect peer check.
     - Limits: 2 MB raw, a 15 s timeout, and a private ephemeral session (no cookies or cache).
     - Accepted types: text/html, text/plain, text/markdown and application/json. Anything else gets an error that names the type.
   - **Extract:**
     - Parse with SwiftSoup (MIT).
     - Run a Readability port to keep the main content. Check the port's license first; if it is unusable, write a small density-based extractor that drops script, style, nav, header, footer, aside, form and hidden elements.
     - Convert to compact Markdown: headings, paragraphs, lists, code blocks and tables. Images become alt text or are dropped. Links become `[text][n]`, with no URLs inline. Collapse repeated blank lines and boilerplate.
   - **Return the smallest useful slice:**
     - **No arguments:** the title, the final URL, a numbered outline of the headings (with each section's size), and the first chunk of about 2k tokens (8 KB). If more remains, add a note: "N more sections; pass section to read one."
     - **`section: n`:** return that section only, capped at one chunk, with a note if it was cut.
     - **`query`:** split the page into chunks of about 300 words, rank them with BM25 against the query, and return the best ones in page order, up to one chunk in total.
     - **`links: true`:** return the numbered link table (text and URL), at most 60 links.
   - **Cache:** one file per final URL in Caches, with a 24 h TTL. The cache holds the extracted Markdown, so sections and queries re-read the cache and don't fetch again.
   - **JS-only pages:** if the extracted text is shorter than 200 characters, return "This page needs JavaScript to show its content" rather than empty text. A headless WKWebView fallback is out of scope.
2. **`web_search(query)`** uses the Brave Search API.
   - It exists only when a key is set. Without a key, the tool and its prompt lines are left out.
   - The request carries the key in the subscription-token header. Ask for 5 results; check the exact endpoint, header and parameters against Brave's API docs.
   - Results become a list of title, URL and snippet. HTML is stripped from snippets, each is capped at 200 characters, and nothing else is kept.
   - **Errors become text for the agent:** no key, an invalid key (401), over quota (429), or offline.
3. **Key setup:** each user enters their own Brave key in the app. No key is bundled, shipped or shared. Settings → Agent gains a "Brave Search key" secure field, stored in the Keychain and never logged or put in run records.
   - The field links to Brave's API dashboard.
   - A Clear option removes the key.
4. **Limits per request:** `read_page` 10 calls, and cache hits count. `web_search` 5 calls. Both follow the pattern of the existing caps in `AgentRunner`.
5. **Older page text leaves the history.**
   - When a new user request starts, earlier requests' `read_page` and `web_search` tool_results in the thread sent to the API are replaced with one-line stubs, such as `[Read <title> (<url>) earlier; call read_page again if needed.]`.
   - Results within the current request are left alone, so the prompt-cache prefix stays stable mid-request.
   - The thread stored on the device keeps the full text, so the chat UI and records are unchanged.
6. **Prompt:** describe both tools.
   - Search only when the answer isn't something you already know well. Use `apple_docs` for Apple APIs.
   - Read a page's outline first, then fetch only the sections you need, or pass `query`.
   - Mention the sources you used in your summary.
7. **Live feed:** add new log kinds `readPage` (the title, the domain, and which slice was read: outline, section n or query) and `searchedWeb` (the query and the result count).
   - Show them in the rich feed like `lookedUpDocs`.
   - agent.json gains `webReads: [{url, slice, bytes}]` and `webSearches: [{query, results}]`.
8. **Not the guest app's network.** These tools are the agent's own reads. They do not use or change the guest app's approved domains (network-access spec).

## Out of scope
- JS rendering through WKWebView.
- PDFs.
- Summarizing with Foundation Models (its 4K context is too small).
- Claude's server-side web_search or web_fetch.
- Other search providers.
- Citations UI.

## Verification
- **Unit tests** (with a fixture HTML corpus, all offline):
  - extraction drops nav, footer and script;
  - Markdown shape and link numbering;
  - outline and section slicing;
  - BM25 picks the relevant chunk;
  - chunk caps;
  - cache hit and expiry;
  - guard rejections (http, private IP, a bad redirect);
  - non-text types rejected;
  - the JS-only notice;
  - Brave response parsing and each error case, against a mocked HTTP boundary;
  - no key means no tool;
  - history stubbing touches only earlier requests;
  - limits enforced.
  - Add a token-savings check over the fixture corpus: the default `read_page` output is at most 25% of the raw HTML byte count for article-style fixtures.
- **Simulator:** `-ui-demo` scenes for the Settings key field and the feed rows. The scripted agent e2e reads a local fixture page through an injected fetcher.
- **Device (Evan):** add a key, ask for an app that needs a fact from the web (for example "a tide chart app using NOAA's API"), and check that the feed shows the search and the reads, and that token use stays modest.
