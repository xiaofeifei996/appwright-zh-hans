# Network access for agent-built apps, approved per domain

Owner: Evan. Created 2026-12-05. Evan: "allow it, just have the agent ask for approval for each domain."

## Goal
Apps the agent builds can talk to servers, such as a Komga comic server or a weather API. The agent asks the user to approve each domain before writing code that uses it, and each project remembers the domains it has approved.

## Today
The agent prompt says "Don't use the network" (`AgentPrompt.swift:13`). So the agent refuses or hedges on anything that needs a server.

## Design
1. **The agent requests access with a new tool.** `request_network_access(domain, reason)`:
   - `domain` is a host, with an optional port, such as `komga.local:25600`, `api.open-meteo.com` or `192.168.1.20`. No scheme, no path, no wildcards. It is validated and normalized: lowercased and trimmed.
   - `reason` is one short sentence the user sees.
   - Approval is already granted when the domain is in the project's approved list. Otherwise the agent waits on an approval card, using the same parking and resume machinery as `ask_user` (the questions flow, background notification, sheet expand).
   - The tool result is `approved` or `denied`. A denial tells the agent to build without that domain, or to ask the user what they want instead.
2. **Approval card.** It shows the globe symbol, the domain in monospace, the reason, and two buttons: **Allow** and **Don't Allow**. If the domain is a local network or private address, the card adds the line "On your local network".
3. **Per-project list.** `Project.allowedDomains: [String]` is optional, so old projects decode with an empty list.
   - The project screen's ⋯ menu gains **Network Access**, which lists the approved domains. Swipe to remove one.
   - The agent sees the list in its project context ("Approved domains: …"), so it doesn't ask again.
4. **Prompt change.** Replace "Don't use the network" with:
   - Apps may use the network with URLSession (and WebSocket), but only for domains the user has approved via `request_network_access`.
   - Request each domain before writing code that calls it.
   - Prefer HTTPS.
   - Handle offline and errors gracefully.
   - Never hard-code secrets; ask the user to type credentials into the app at run time. The app can store them in its own Keychain or UserDefaults.
   "No third-party libraries" stays.
5. **Plumbing for local servers.** Komga is often plain HTTP on the LAN.
   - The guest Info.plist (GuestPackager) gets `NSAppTransportSecurity`: `NSAllowsLocalNetworking = true`. Plain HTTP to public hosts stays blocked; the agent is told to use HTTPS for those.
   - The host and LiveProcess Info.plists get `NSLocalNetworkUsageDescription` ("Apps you build in Appwright can connect to devices on your local network when you allow it."), so iOS can show its local-network prompt.
   - Device check: whether the guest's local-network traffic is attributed to Appwright and prompts correctly.
6. **Records.** agent.json per request gains `networkRequests: [{domain, approved}]`.

## Not enforced (stated plainly)
Approval is consent and transparency, not a sandbox. The app's code is only meant to call approved domains, and nothing blocks a request at run time. Run-time enforcement, through a URLProtocol or proxy in the guest process, is a possible follow-up.

## Out of scope
- Enforcement.
- Per-request approval.
- Background networking in guest apps.
- Credentials storage in Appwright itself.

## Verification
- **Unit tests:**
  - domain validation and normalization: ports, IPs, rejects for a scheme, path or wildcard;
  - an already-approved domain skips the card;
  - approve and deny tool results;
  - park and resume of a pending approval across relaunch;
  - old projects decode;
  - the prompt contains the new rule and not the old one.
- **Simulator:**
  - `-ui-demo` scenes for the approval card (light, dark, AX5) and the Network Access list;
  - the scripted agent e2e requests a domain, the scripted user approves, and the agent's code uses it;
  - a guest build's Info.plist contains `NSAllowsLocalNetworking`.
- **Device (Evan):** ask for the Komga reader with his server address. Approve the domain, then check that the app connects (including iOS's local-network prompt).
