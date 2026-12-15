# Appwright privacy policy

Effective 10 December 2026.

Appwright is an iPhone app that builds SwiftUI apps on the device, with an optional AI agent. This page says what leaves your iPhone, where it goes and what stays.

## Summary

- No account, no analytics, no tracking, no advertising. Appwright contains no analytics or crash-reporting service, and it makes no requests to Blackpaw Studio servers.
- Your projects, chats and settings stay on your iPhone.
- Your API keys stay in the iPhone's Keychain and are sent only to the provider you chose.
- If you use the agent, your prompts and project code go to that provider.

## What stays on your iPhone

Projects, build output, agent chat history, the apps you build, and settings are stored in the app's own storage on the device. Projects and exports show up in the Files app because you can open them there. Nothing is synced to a Blackpaw Studio server, because there isn't one.

The signing certificate you import and its password are stored in the Keychain. They are used only to sign the apps you build.

## API keys

- Each key (Anthropic, OpenAI, DeepSeek, OpenRouter, your custom server, and the optional Brave Search key) is stored as its own Keychain item. It is readable only while the iPhone is unlocked and doesn't move to another device.
- A key is sent only to its own provider's host:
  - Anthropic: `api.anthropic.com`
  - OpenAI: `api.openai.com`
  - DeepSeek: `api.deepseek.com`
  - OpenRouter: `openrouter.ai`
  - Brave Search: `api.search.brave.com`
  - Custom server: the address you enter
- Requests that carry a key don't follow redirects, so a key can't be forwarded to another host, and they use a session that keeps no cookies, cache or saved credentials.
- Appwright never logs or displays a full key, and you can remove it in Settings at any time.

## The AI agent

The agent is off until you add a key. When you use it, Appwright sends the following to the provider you selected, so the model can do its work:

- your prompts and the chat so far;
- the contents of your project files and the compiler's output and build logs;
- screenshots, files and pictures you attach, and screenshots of your running app that the agent asks for;
- the text of web pages and documentation the agent reads for you.

The provider handles this under its own terms and privacy policy, which Appwright doesn't control. You pay the provider directly. If you pick a custom server, the data goes to that server, and plain `http` is allowed only for local-network addresses.

## Web access by the agent

- **Reading pages.** When the agent reads a web page, Appwright fetches it from your iPhone, anonymously (no cookies or credentials), and sends the extracted text to your model provider. The site sees a request from your IP address identifying itself as `Appwright/1 (+https://github.com/blackpaw-studio/appwright)`.
- **Apple documentation.** The agent can look up pages on `developer.apple.com`. These requests carry no key and no Apple ID, and identify themselves as `EditRun-Docs/1`.
- **Swift packages.** If you add a Swift package, Appwright downloads its release list and source archive from GitHub (`api.github.com`, `codeload.github.com`), without signing in. These downloads identify themselves as `Appwright/1 (+https://github.com/blackpaw-studio/appwright)`.
- **Brave Search (optional).** If you add your own Brave Search key, the agent's search queries are sent to Brave (`api.search.brave.com`) with that key, under Brave's terms. Without a key there is no web search. These requests use the system's default User-Agent (the app's name and build plus the iOS network stack's version, in the form `Appwright/<build> CFNetwork/<version> Darwin/<version>`).
- **Assets.** If you ask the agent to bundle a file from a URL, Appwright downloads it from that address, identifying itself as `Appwright/1 (+https://github.com/blackpaw-studio/appwright)`.

The apps you build can make their own network requests. That is up to the app and the permissions you allow it; the agent is told to ask you to approve each domain before it writes code that uses it.

## Getting the iOS SDK from Apple

On first run Appwright downloads parts of Apple's iOS SDK. This is the only time it asks for your Apple ID.

- You sign in on Apple's own page, in a web view with a temporary data store that is discarded afterwards. Appwright never sees your Apple ID or password.
- Appwright reads one cookie from that web view, Apple's download-session cookie. It is held in memory only, never written to disk, the Keychain or logs, and it is gone when the app quits.
- The cookie is sent only to `download.developer.apple.com`. Downloads follow redirects only to `apple.com`, and never forward the cookie to any other host.
- The list of files to fetch ships inside the app. Appwright doesn't download it from a server.

If you import the SDK from a Mac instead, nothing is downloaded.

## Permissions the apps you build can use

Apps you build run inside Appwright, so iOS shows its permission prompts, such as camera, microphone, photos, location, contacts, calendars and Bluetooth, under Appwright's name. Each prompt appears only when an app you built asks for it, and you decide. The list is in [docs/release/entitlements.md](docs/release/entitlements.md).

## Notifications and Live Activities

Appwright uses local notifications and a Live Activity to tell you about agent progress and build results. They are generated on the device. There are no push notifications and no push server.

## Installing and updating

You install Appwright through SideStore or AltStore Classic, which fetch `https://apps.blackpaw.studio/source.json` and the app file from that site. The site is a static web host and may keep standard server logs (IP address, time, requested file). Appwright itself doesn't contact it. SideStore, AltStore and Apple have their own privacy policies for the signing and install steps.

## Sharing

Features like Share All Runs, Share Source and Export IPA create a file and open the iOS share sheet. Nothing leaves your iPhone unless you choose a destination.

## Children

Appwright isn't directed at children, and it collects no personal information from anyone.

## Changes

If this policy changes, the new version will be published at https://apps.blackpaw.studio/privacy.html and in the repository, with a new effective date.

## Contact

Open an issue: <https://github.com/blackpaw-studio/appwright/issues>
