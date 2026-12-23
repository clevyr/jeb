# Connectors chunk 0: owner spike checklist

Superseded (owner ruling 2026-11-30): Slack is observed; this native spike will not run.

Status: superseded. It will not run. Nothing here ships.

Date: 2026-11-25

This is the checklist for chunk 0 in `docs/design/connectors.md` section 5. It checks assumptions A1 to A15 (section 4.0), measures the Keychain prompt behaviour (open question 3), and measures WebSocket reconnects. Chunk 5 (the Slack connector) waits on the result. Chunks 1 to 4 do not.

Each step ends with a **Record** line. Fill it in here, then write the short decision record at the end.

## Ground rules for the spike

- Use a throwaway Slack workspace and a scratch macOS user account. Do not use a real workspace or your everyday login Keychain.
- Never paste a token into this file, a terminal command line, a shell history, a log or a chat. Where a step asks what a token looks like, record only its prefix (`xoxb-`, `xapp-`).
- Spike code is throwaway and stays out of the repo. Foundation and Security.framework only, matching the design's rules.
- Record the date you read each doc page. Slack's docs change.

## Step 1. Throwaway workspace and app

1. Create a new free Slack workspace used only for this spike.
2. Create a Slack app from a manifest at api.slack.com/apps, "Create New App", "From an app manifest". Use the scopes in design section 4.3 for chunk 5 only: bot scopes `app_mentions:read`, `users.profile:read`; bot events `app_mention`, `tokens_revoked`, `app_uninstalled`; Socket Mode on. This is the channels-only manifest. For A2 and A6, which need DMs, switch to the DMs manifest (adds `im:history` and `message.im`) and reinstall. Do not add `chat:write` yet (step 2, A7 needs it added later).
3. Install the app to the workspace.
4. Create an app-level token with the scope Slack asks for (step 2, A1).

**Record:**
- Manifest that worked, with any fields Slack renamed or rejected (paste the final manifest, no tokens): 
- Did installing need admin approval in a free workspace? 
- Token prefixes received (bot, app-level): 

## Step 2. Confirm assumptions A1 to A15

For each one: read the page, try it in the throwaway workspace where a step says so, and record the outcome. Mark each **confirmed**, **wrong** (with what is true) or **unclear**.

| # | Assumption | Read | Try | Record |
|---|---|---|---|---|
| A1 | The app-level token needs `connections:write` for `apps.connections.open` | docs.slack.dev/reference/methods/apps.connections.open | Call it with the app-level token in the `Authorization` header; then with a token lacking the scope | Scope name; error string without it: |
| A2 | Envelope ack time limit, and what happens to an unacked or missed envelope (retry window) | docs.slack.dev/apis/events-api/using-socket-mode, docs.slack.dev/apis/events-api | Receive a DM event and do not ack it; count redeliveries and their spacing. Disconnect for 2 min, send DMs, reconnect: are they delivered? | Ack limit (s); retries (count, spacing); events while disconnected (delivered or lost): |
| A3 | App manifest fields `settings.socket_mode_enabled`, `oauth_config.scopes.bot`, `settings.event_subscriptions.bot_events` | docs.slack.dev/app-manifests | Step 1 already used them | Field names as accepted: |
| A4 | Error strings `invalid_auth`, `token_revoked`, `account_inactive` | "Errors" sections of docs.slack.dev/reference/methods/auth.test and .../users.profile.get | Call `auth.test` with a garbage token, then with a revoked one (after A5) | Exact error strings seen, per case: |
| A5 | `auth.revoke` works with a bot token | docs.slack.dev/reference/methods/auth.revoke | Revoke the bot token, then call `auth.test` with it. Does a `tokens_revoked` event arrive on the socket? | Revoke response; following `auth.test` error; event seen (yes/no, which): |
| A6 | `message.im` also delivers the bot's own messages, marked with `bot_id` or a subtype | docs.slack.dev/reference/events/message (subtypes) | Not testable without `chat:write`; repeat after A7 adds it, by posting one message as the bot to the owner DM | Field(s) that mark the bot's own message: |
| A7 | Adding a scope later (`chat:write`) requires reinstalling the app | docs.slack.dev/authentication/installing-with-oauth | Add `chat:write` to the manifest; note whether the bot token changes and whether the old one still works | Reinstall needed (yes/no); bot token changed (yes/no); old token still valid: |
| A8 | Calendar integrations set a calendar emoji for "In a meeting" | Help pages for the Google Calendar and Outlook Calendar apps for Slack | If available, connect one to the throwaway workspace and sit in a test meeting; read `status_emoji` with `users.profile.get` | Emoji code per integration; `status_expiration` set (yes/no): |
| A9 | `apps.connections.open` rate tier | Its reference page | None | Tier: |
| A10 | Workspace admins may have to approve a custom app | Slack help center, "Manage app approval" | Step 1 answered it for a free workspace | Which plans and settings require approval; what the user sees while pending: |
| A11 | Web API responses carry the granted scopes in `X-OAuth-Scopes` | docs.slack.dev/reference/methods/auth.test | Call `auth.test` with the bot token; note the header names (not values beyond scope names) | Header present (yes/no); scopes listed match the manifest: |
| A12 | `users.profile.get` with `user=<other member>` returns `pronouns` and `title` with only `users.profile:read` | docs.slack.dev/reference/methods/users.profile.get | Add a second test member with pronouns and a title set; read their profile | Fields present (pronouns, title); any extra scope needed: |
| A13 | A member's timezone needs `users.info` (`users:read`) | docs.slack.dev/reference/methods/users.info | Check whether any `users.profile.get` field gives the timezone | Timezone reachable without `users:read` (yes/no, which field): |
| A14 | The avatar's main colour is available without decoding an image | `users.profile.get` and `users.info` output | Look for a colour field in both responses | Colour field (name, or none): |
| A15 | Pairing works by mentioning the bot with a code, with no DM scopes | docs.slack.dev/reference/events/app_mention | With the channels-only manifest, mention @Jeb with a 6-digit code in a channel it is in; confirm the event arrives with the text | Event arrived (yes/no); text included the code: |

Also re-read the **[verified]** facts in section 4.0 and note anything that changed since 2026-11-25.

**Record:**
- Changes to section 4.0's verified facts: 

## Step 3. Keychain prompt after an app update (open question 3)

Goal: does a Keychain item written by one build of a binary prompt "allow access" when a later build reads it? Design section 3.7 expects yes for ad-hoc signing, because the item's ACL is bound to the cdhash.

Write a tiny throwaway Swift tool that writes one generic-password item (`SecItemAdd`, service `com.jeb.connector.spike`, account `bot`, a dummy value, never a real token) and reads it back (`SecItemCopyMatching`). Run each case in the scratch macOS user.

| Case | Steps | Record |
|---|---|---|
| 3a. Ad-hoc, same build | Build, `codesign -s -`, write, read | Prompt on read (yes/no): |
| 3b. Ad-hoc, new build | Change one string, rebuild, `codesign -s -` (the cdhash changes), read the item from 3a | Prompt (yes/no); after "Always Allow", does a third build prompt again? |
| 3c. Ad-hoc, same path vs new path | Repeat 3b with the binary at a new path, as `~/.jeb/versions/<tag>/` would be | Prompt (yes/no): |
| 3d. Self-signed identity | Create a self-signed code-signing certificate in Keychain Access. Sign build 1, write; sign build 2 with the same identity, read | Prompt (yes/no): |
| 3e. Hardened runtime | Repeat 3b and 3d signed with `--options runtime`, as the release does if it does | Any difference: |
| 3f. Locked or headless | Read from a process launched by a LaunchAgent (not a terminal), with the screen locked | Behaviour (prompt shown later, error code, hang): |

Record the macOS version used.

**Record:**
- macOS version: 
- Recommendation for Q3 (accept a prompt per update, or a stable self-signed identity): 

## Step 4. WebSocket reconnects

Goal: how `URLSessionWebSocketTask` behaves for a Socket Mode connection, to size the reconnect logic in design sections 4.7 and 4.8.

Write a throwaway Swift tool that calls `apps.connections.open`, connects, acks every envelope, and logs only timestamps and envelope `type` values, never payload contents.

| Case | Steps | Record |
|---|---|---|
| 4a. Idle | Leave connected 6 hours or more | Time of each `disconnect` envelope and its `reason` (`warning`, `refresh_requested`, other): |
| 4b. Refresh overlap | On `warning`, open a second connection before closing the first | Duplicate deliveries during the overlap (yes/no); any gap: |
| 4c. Network drop | Turn Wi-Fi off for 30 s, then 5 min | Time until the task reports a failure (receive error, ping failure); events sent meanwhile delivered after reconnect (yes/no): |
| 4d. Sleep and wake | Close the lid 10 min | What the task reports on wake; time to detect: |
| 4e. Silent half-open | Block slack.com with a firewall rule without dropping the link | Does `sendPing` detect it, and how fast: |
| 4f. Reconnect rate | Reconnect 5 times in one minute | Any 429 or rate error from `apps.connections.open`: |

**Record:**
- Recommended ping interval and failure timeout: 
- Recommended backoff (design proposes 1 s up to 5 min with jitter): 

## Step 5. Is status alone worth the setup? (open question 2)

Use the throwaway app for a few days with your own status. Count how often the emoji is one the allowlist in design section 4.5 can map (meeting, lunch, focus, away, vacation, sick, commuting) versus `other` or none.

**Record:**
- Days run; status changes seen; share mapped vs `other`: 
- Setup time from zero to a connected app (minutes): 
- Verdict: build chunk 5 (yes/no), and is status the core feature: 

## Step 6. Clean up

1. `auth.revoke` the remaining tokens.
2. Delete the Slack app and the throwaway workspace.
3. Delete the `com.jeb.connector.spike` Keychain items and the scratch macOS user.
4. Delete the throwaway spike code.

**Record:**
- Cleanup done (date): 

## Decision record

Fill in when steps 1 to 6 are done. Keep it short.

- **Date:**
- **Assumptions:** A1 to A15, each confirmed, wrong or unclear, with the design edits needed.
- **Keychain (Q3):** the decision, and whether release signing changes.
- **Reconnect:** ping interval, timeout, backoff, overlap on refresh.
- **Go or no-go for chunk 5**, and whether status is the core feature (Q2).
- **Design doc changes** to make in `docs/design/connectors.md`.
