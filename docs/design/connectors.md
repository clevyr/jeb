# Connectors: design proposal (Slack first)

Status: in progress. Chunks 1 and 2 (wire, Sanitize, simulator, host, wiring) are built. Everything else is a proposal.

Date: 2026-11-25. Revised 2026-11-30: the world store and background jobs (sections 3.13 and 3.14), quiet mode, and the single release (section 5).

This document proposes how Jeb could talk to outside services, starting with Slack. External facts are marked **[verified]** when they come from the live documentation read on 2026-11-25, and **[assumption]** when they still need checking. Assumptions A1 to A15 in section 4.0 are checked in chunk 0 of the plan.

## 1. Where Jeb is today

Jeb already sees when Claude Code uses an MCP server or a claude.ai connector. The hooks read the server name from `mcp__<server>__<tool>` and map it through a fixed table in `mod/hooks/mcp.ts`. Only a glyph and a fixed line come out. An unknown server is never named. This needs no token, so "Claude used Slack" is already visible.

Jeb's other outside contacts are GitHub update checks and Haiku calls through Claude Code. The docs promise that no work names, paths or text leave a session, and that hooks only observe: no network, no processes, no file writes.

Constraints that shape the design:

- The plugin store belongs to the mod. The mod is the only writer. The desktop only reads it.
- Live records are strict `v:1`. Anything else is dropped, so they cannot be extended.
- Hooks may not do network, process or file-write work, and a quiet tick makes no `$` calls. The mod may only read a small file at decision points.
- No new LaunchAgent. Anything long-lived must be a child of `com.jeb.desktop`.
- The app is ad-hoc signed and not sandboxed. It can spawn processes, but plugins run with the user's full rights, and the Keychain behaves differently for ad-hoc code (section 3.7).
- Plugins ship prebuilt inside the signed release. Install compiles nothing.
- With no connectors enabled, `jebctl doctor` output must be byte-identical to today.
- No Python, and no third-party Swift packages. Foundation and system frameworks only.
- Nothing edits `~/.claude/settings.json`.

## 2. Options and recommendation

### 2.1 Three options

**A. Observe, do not connect.** Keep reading Claude Code's own MCP and connector traffic. It costs nothing and holds no secrets. It is blind when Claude Code is not running, and it cannot be told that someone pinged you.

**B. Native connectors for everything.** The desktop app hosts out-of-process plugins, each with its own credentials. This gives always-on awareness and the ability to act. It needs a plugin host, a protocol, a Sanitize layer, secret handling, `jebctl` commands and doctor lines, repeated per service.

**C. Hybrid.** A stays the default for every service. B is built once, as a small generic host, and used only where A cannot help: inbound awareness while Claude Code is closed, and acting for the user.

### 2.2 Recommendation

**Option C.** Observe by default. Build a native connector only for Slack, for the three things A cannot do: status, letters to @Jeb, and later approved posts.

- Jira and Atlassian stay on A. Ticket cows already work and need no token.
- Calendar stays on A. Slack status usually reflects meetings anyway.
- A user who adds no connector sees no change: no file, agent or prompt is created until `jebctl connector add`.
- Message bodies reach only the Slack plugin process, and are discarded there.

### 2.3 Should a Jeb plugin be an MCP server?

No. Borrow MCP's framing, do not be MCP.

MCP facts **[verified]**: JSON-RPC 2.0, newline-delimited, over stdio. The lifecycle is `initialize`, then `notifications/initialized`. Shutdown is close stdin, then SIGTERM, then SIGKILL. Claude Code hands secrets to MCP servers by putting them in the child's environment.

Why not:

1. MCP is built around the client calling the server. Jeb's rule is the reverse: the plugin pushes events, and Jeb never asks.
2. Sampling, elicitation, roots, tools and prompts would all need negotiating down to nothing. Each is a way for a plugin to ask Jeb for something.
3. The MCP path puts tokens in environment variables, which is the trap this design avoids.
4. Claude Code would start its own copy per session, so two Slack connections would share one token.
5. An MCP server exists to hand content to the model. A Jeb connector exists to keep content out of Jeb.

What Jeb borrows: NDJSON JSON-RPC 2.0 on stdio, logs on stderr, the initialize handshake shape, the shutdown ladder and per-request timeouts. The protocol identifier is not an MCP date version, so an MCP server pointed at Jeb fails cleanly at `initialize`. An author may ship one binary that speaks both, but Jeb never relies on it.

## 3. Architecture

### 3.0 Plugin layout

Connectors are one kind of Jeb plugin. A plugin is a separate program with its own folder, build and tests. The main app never contains connector logic: it contains only the host (`ConnectorHost.swift`), the wire codec (`ConnectorWire.swift`) and the Sanitize layer (`Sanitize.swift`), and it uses plugins through the wire.

```
plugins/
  slack/        the Slack connector (chunk 5): plugin.json, slack-app-manifest.json, src/, build.sh, tests/
  sim/          the connector simulator (chunk 2): plugin.json, src/, scenarios/, tests/  (never bundled)
```

- The manifest is `plugins/<name>/plugin.json` and carries `"kind": "connector"`. v1 knows only that kind. A later kind gets its own value and its own host rules, so a plugin can never be loaded as the wrong kind.
- The release bundles `plugins/<name>/` for shipped plugins only, at `~/.jeb/current/plugins/<name>/`. `plugins/sim` is a development and test tool and is never bundled.
- Per-plugin state lives under `JEB_HOME/plugins/<id>/`. The band file `JEB_HOME/connectors.json` keeps its name, because it carries connector state only.
- Adding a plugin never needs a change to the app beyond a new event type in the catalogue (section 3.5) and Sanitize's schema for it.

### 3.1 Process picture

```
Slack (TLS) <-> jeb-slack (child process; reads its own Keychain items)
                   | stdin/stdout: NDJSON JSON-RPC, events only
                   v
JebDesktop  [ConnectorHost on a private serial queue] -> Sanitize -> ConnectorSnapshot (enums and counts)
                   |                                                    |-> world.db (raw tier, section 3.13)
                   |                                                    |-> desktop scene and menu (main thread, at most 1 Hz)
                   |                                                    \-> JEB_HOME/connectors.json (0600, at most 1 KiB)
                   v                                                              |
JEB_HOME/plugins/<id>/status.json  <- jebctl doctor                            v
                                                    mod reads at decision points only -> band lines and visits
```

The store is untouched. The app is the only process that writes `world.db` (section 3.13). Claude Code's settings are untouched. No new LaunchAgent is added.

### 3.2 Plugin host

**Owner.** The desktop app, in a new `desktop/src/ConnectorHost.swift`. It is the only long-lived process, kept alive by `com.jeb.desktop` and healed by the watchdog. The mod cannot host, and `jebctl` is short-lived.

**Start.** The host does not start when `JEB_BENCH` is set, or while a hand-over child is still waiting (it starts after `takeOver`), or when no `JEB_HOME/plugins/*/enabled` marker exists. With no markers the host does nothing: no directory, no file, no thread.

**Discovery.** Manifests are read only from `~/.jeb/current/plugins/*/plugin.json`, inside the signed release. The executable must resolve under its own manifest directory. No sideloading in v1.

**Enable state.** Marker files, as with `updates-paused` and `quit`:

- `JEB_HOME/plugins/<id>/enabled` (empty).
- `JEB_HOME/plugins/<id>/grants.json`, written by `jebctl` when the user approves.
- `JEB_HOME/plugins/<id>/parked` (0600), written by the host when a secret-shaped line parks the plugin. It holds the plugin's version and nothing else.

Data directories are keyed by plugin id, never by path. `jebctl` posts the Darwin notification `com.jeb.desktop.connectors-changed` after a change, as it does for `update-finished`. The app's existing 60 s timer rescans markers as a fallback.

**Spawn.** Foundation `Process`, with argv from the manifest (never secrets), three pipes, and a minimal environment: `PATH=/usr/bin:/bin`, `HOME`, `LANG`, `JEB_CONNECTOR_ID`, and `JEB_CONNECTOR_DATA=<JEB_HOME>/plugins/<id>/data` (mode 0700).

**I/O.**

- All reads and writes run on a private serial queue, never on main.
- stdout is split on `\n` with a 16 KiB cap per line. Longer lines are discarded and counted. Three oversize lines restart the plugin.
- The token-shape screen (section 3.8, check 0) also runs in the splitter, across chunk boundaries with a 4-byte carry, so a token inside a discarded oversize line still parks the plugin. `Sanitize.accept` never sees more than the cap plus one byte.
- Replies to the plugin (`rejected`, `-32601`) draw on a second token bucket. Past it the host stops replying and only counts. 100 refused lines within 60 s restart the plugin.
- 20 `seq_regressed` drops in a row park the plugin, so one event at seq 4294967295 cannot jam the stream. Each spawn starts with a fresh `SeqState`.
- The host checks the negotiated protocol against the manifest's `min..max` and its own supported set. `Sanitize` checks only the shape and range of the reply.
- stdin is non-blocking. Persistent `EAGAIN` for 5 s means the plugin is not reading, and it is restarted.
- stderr goes to `JEB_HOME/plugins/<id>/plugin.log` (0600, 256 KiB, one rotation), with `xox[a-z]-...` and `xapp-...` replaced by `[token]`. It is never forwarded to `run.log`.

**Main thread.** The host publishes an immutable `ConnectorSnapshot` to main at most once per second. The scene and menu read it. The menu is rebuilt on open, as today.

**Limits.**

| Item | Limit |
|---|---|
| `initialize` | 5 s |
| `ping` | every 60 s, 5 s timeout |
| Inbound events | token bucket, 30 per minute, burst 10; excess dropped and counted |
| `shutdown` | 2 s, then close stdin and wait 2 s, then SIGTERM and wait 2 s, then SIGKILL |

**Restart.** Backoff of 2, 4, 8 s and so on up to 900 s. Five abnormal exits within 15 minutes park the plugin until a menu "Retry", `jebctl connector restart <id>`, or the next app start. An exit after `revoked` never restarts.

**Status file.** `JEB_HOME/plugins/<id>/status.json`, written on change. It holds `v`, `state`, `restarts`, `parkedAt`, `dropped`, `lastError`, `protocol` and `version`. Doctor reads it.

**Stop.** On quit, on SIGTERM or SIGINT, on the old instance receiving SIGUSR1 during hand-over, and on disable, the shutdown ladder runs for every child. Plugins must also exit on stdin EOF. Launchd tearing down the process group is a backstop **[assumption: `man launchd.plist`, `AbandonProcessGroup`]**.

**Rollback.** A release older than the host ignores the markers. Tokens stay in the Keychain. Rolling forward resumes.

### 3.3 Manifest

The file is `plugins/slack/plugin.json` in the repo and the bundle.

```json
{
  "manifestVersion": 1,
  "kind": "connector",
  "id": "com.jeb.slack",
  "publisher": "jeb",
  "name": "Slack",
  "version": "1.0.0",
  "engines": { "jeb": ">=1.10.0" },
  "protocol": { "min": 1, "max": 1 },
  "exec": {
    "path": "./jeb-slack",
    "serve": ["serve"],
    "setup": ["setup"],
    "forget": ["forget"]
  },
  "emits": ["connector.status@1", "slack.presence@1", "slack.inbox@1", "slack.post.result@1"],
  "accepts": ["jeb.ack@1", "jeb.post@1"],
  "reaches": ["desktop", "band", "menu"],
  "secrets": { "keychainService": "com.jeb.connector.slack", "accounts": ["bot", "app"] },
  "network": { "hosts": ["slack.com", "*.slack.com"] },
  "limits": { "eventsPerMinute": 30, "maxLineBytes": 16384 },
  "integrity": null
}
```

Rules:

- `manifestVersion` must be 1 for the manifest to load.
- `kind` must be `connector` in v1. Any other value is not loaded.
- `id` is reverse-DNS, ASCII `[a-z0-9.-]`, at most 64 characters. It names data directories, the Keychain service, markers and status. It is never a path.
- `name` is ASCII, at most 32 characters, shown only in the menu and doctor.
- `exec.path` must stay inside the manifest's directory.
- `network` and `secrets` are declarations. In v1 `jebctl` shows them to the user, and the OS does not enforce them.
- `integrity` is reserved for a future publisher signature. It is `null` for first-party plugins, which the signed release already covers.

### 3.4 Wire protocol

Newline-delimited JSON-RPC 2.0 over stdio: printable ASCII only (plus tab and a trailing CR), no backslash escapes, one object per line, stdout for protocol only. Requests are for lifecycle only (`initialize`, `ping`, `shutdown`). All domain traffic is the `event` notification, in both directions. A plugin may not send requests, and any it sends get `-32601`.

Handshake, host to plugin:

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":1,"host":{"name":"jeb-desktop","version":"1.10.0"},"connector":{"id":"com.jeb.slack"},"grants":{"emits":["connector.status@1","slack.presence@1","slack.inbox@1"],"accepts":["jeb.ack@1"]},"limits":{"maxLineBytes":16384,"eventsPerMinute":30,"pingEveryS":60}}}
```

Plugin reply, then the notification that completes it:

```json
{"jsonrpc":"2.0","id":1,"result":{"protocol":1,"connector":{"id":"com.jeb.slack","version":"1.0.0"},"capabilities":{"emits":["connector.status@1","slack.presence@1","slack.inbox@1","slack.post.result@1"],"accepts":["jeb.ack@1","jeb.post@1"]}}}
{"jsonrpc":"2.0","method":"initialized","params":{}}
```

The effective set is the declared capabilities, intersected with the manifest, intersected with the user's grants. Here `jeb.post` is declared but not granted, so it is never sent.

Inbound events, plugin to host:

```json
{"jsonrpc":"2.0","method":"event","params":{"type":"slack.inbox","v":1,"seq":42,"data":{"letters":2,"mentions":1}}}
{"jsonrpc":"2.0","method":"event","params":{"type":"slack.presence","v":1,"seq":43,"data":{"kind":"meeting","untilMin":45}}}
{"jsonrpc":"2.0","method":"event","params":{"type":"connector.status","v":1,"seq":44,"data":{"state":"connected","retryAfterS":0}}}
```

Outbound events, host to plugin:

```json
{"jsonrpc":"2.0","method":"event","params":{"type":"jeb.ack","v":1,"seq":7,"data":{"what":"inbox"}}}
{"jsonrpc":"2.0","method":"event","params":{"type":"jeb.post","v":1,"seq":8,"data":{"ref":"a1b2c3d4","template":"farm_report","text":"Jeb's farm today: 3 cows home, 2 harvests in."}}}
```

Errors:

```json
{"jsonrpc":"2.0","id":1,"error":{"code":-32010,"message":"unsupported protocol","data":{"supported":[1],"requested":2}}}
{"jsonrpc":"2.0","method":"rejected","params":{"seq":45,"reason":"field_not_allowed"}}
```

The first is a plugin refusing an unsupported version. The host marks it `incompatible`, parks it, and doctor shows a FIX. The second tells a plugin that event 45 was dropped. When the dropped line has no usable seq, `seq` is `null`. `reason` is one of `oversize`, `bad_json`, `unknown_type`, `not_granted`, `field_not_allowed`, `out_of_range`, `seq_regressed`, `rate_limited`, `token_shape`.

Ping and shutdown:

```json
{"jsonrpc":"2.0","id":9,"method":"ping"}
{"jsonrpc":"2.0","id":9,"result":{}}
{"jsonrpc":"2.0","id":12,"method":"shutdown","params":{"reason":"app_quit"}}
{"jsonrpc":"2.0","id":12,"result":{}}
```

Shutdown `reason` is one of `app_quit`, `disabled`, `handover`, `update`, `parked`. The host then closes stdin and the 2 s, SIGTERM, 2 s, SIGKILL ladder follows.

### 3.5 Event catalogue (v1)

Every field is an enum, a bool or a bounded integer. The inbound catalogue has no free-text field.

| Event | Direction | Fields | Can it carry a name, channel, body or token? |
|---|---|---|---|
| `connector.status@1` | in | `state` in {starting, connected, offline, rate_limited, needs_auth, revoked, error}; `retryAfterS` 0..3600 | No |
| `slack.presence@1` | in | `kind` in {none, meeting, lunch, focus, away, vacation, sick, commuting, other}; `untilMin` 0..1440 in 15-minute steps, 0 for no expiry | No. Status text is never read. The emoji is mapped in the plugin from a fixed allowlist, and anything else becomes `other`. |
| `slack.inbox@1` | in | `letters` 0..99 (DMs to @Jeb since the last ack); `mentions` 0..99 | No. Sender, channel, ts and text are never sent. |
| `slack.post.result@1` | in | `ref` (8 lowercase hex, must echo a ref the host issued); `outcome` in {posted, rate_limited, not_in_channel, revoked, failed} | No |
| `jeb.ack@1` | out | `what` in {inbox} | No |
| `jeb.post@1` | out (chunk 6) | `ref`; `template` in {farm_report, harvest_done, back_from_break}; `text` up to 280 characters | The text is host-generated from a fixed template plus integers. It contains no plugin input. The destination channel lives only in the plugin's data directory. |

`seq` is a monotonic `uint32` per direction. The host stamps arrival time and never trusts plugin clocks.

Integer fields above their maximum are clamped, up to 4294967295. Larger values, negatives and fractions are rejected. `untilMin` off a 15-minute step is rounded up to the next step.

**Proposed for chunk 5 (townsfolk, section 4.10).** Not part of chunk 1's Sanitize. Each needs its schema added to Sanitize, with golden rows, before the plugin may emit it.

| Event | Direction | Fields | Can it carry a name, channel, body or token? |
|---|---|---|---|
| `slack.folk@1` | in | `folk` (16 lowercase hex, an opaque per-workspace ID, section 4.10); `pronouns` in {she, he, they, unset}; `palette` 0..7; `hours` in {early, day, late, unknown}; `craft` in {build, design, sell, support, lead, ops, people, data, other}; `chatter` in {quiet, some, lots} | No. The plugin reads the profile, maps it to these enums and drops the profile. |
| `slack.call@1` | in | `folk`; `via` in {mention, dm} | No. Only that a known townsfolk called, never what about or where. |

### 3.6 Permissions

1. **Install-time grant.** `jebctl connector add <id>` prints the manifest's `emits`, `accepts`, `reaches`, `network` and `secrets` in plain English. On a yes it writes `grants.json` (0600) with the accepted subset. `jeb.post` is a separate grant, off by default.
2. **Runtime.** Events outside the effective set are rejected. `reaches` decides whether a value may reach the desktop scene, the band file or the menu.
3. **Acting.** Every outbound `jeb.post` needs a user click on a dialog showing the exact text. There is no standing approval. The band, the mod and Claude Code have no path to request a post.
4. **OS level.** Not enforced in v1. Trust comes from the plugin shipping in the signed release. A later sandbox could enforce the same `network` and `secrets` fields.

### 3.7 Secret storage

- Tokens live only in the login Keychain, as generic-password items with service `com.jeb.connector.<id-suffix>` and the accounts the manifest declares (`bot`, `app`).
- Only the plugin process reads them, through Security.framework `SecItemCopyMatching`. The host never reads, holds or forwards a token. `jebctl` never sees one. The `/usr/bin/security` CLI is not used, because `add-generic-password -w <secret>` would put the secret in argv.
- `jebctl connector add slack` runs `jeb-slack setup` attached to the terminal. The plugin reads each token from `/dev/tty` with echo off, validates it against Slack (`auth.test` **[assumption: docs.slack.dev/reference/methods/auth.test]**), then writes the item itself, so the item's ACL trusts the plugin binary.
- A token never travels in argv, the environment, the store, `connectors.json`, `status.json`, `grants.json`, JSON-RPC or `run.log`. In `plugin.log` the host redacts it as defence in depth.
- On the wire to Slack, the token goes only in the `Authorization` header, never in a URL **[verified]**.
- The app has no keychain-access-groups entitlement, so only the legacy file-based keychain is available **[assumption: Apple TN3137]**. Its ACL is bound to the designated requirement, which for ad-hoc code is the cdhash. That changes every release, so expect an "allow access" prompt after each update **[assumption: Apple TN3127]**. See the open question on this.
- `forget` deletes the items. `jebctl uninstall` runs `forget` for every enabled connector before purging `JEB_HOME`, so no Keychain items are left behind.

### 3.8 Sanitize layer

One pure function in `desktop/src/Sanitize.swift`, modelled on the strict parse in `desktop/src/Live.swift`:

```
Sanitize.accept(line: Data, grants: Grants, last: SeqState) -> Result<Accepted, Reject>
```

`Accepted` holds the typed event and the `SeqState` for the next line, computed from the same refill and grants the rate check used, so the check and the commit can never disagree. On a reject the host keeps `last`.

Checks, in order (as built in chunk 1):

0. Token-shape screen on the raw bytes. If the line contains `xox[a-z]-` or `xapp-`, it is rejected and the plugin is parked, and doctor shows a FIX. A secret-shaped line from serve or from any job parks the whole plugin, serve and every job. The park survives an app restart through `JEB_HOME/plugins/<id>/parked` (0600), which holds only the plugin's version string. It clears when the plugin's version changes (the marker is removed and the plugin starts) or on Retry, which removes the marker and unparks the jobs. This was check 12 in the first draft; at the end it could never fire, because a line carrying a token already fails an earlier check.
1. The line is at most 16 KiB and printable ASCII (tab and a trailing CR allowed). Any backslash is `bad_json`, so nothing is ever decoded and every check sees the same bytes.
2. It is a JSON object with `jsonrpc == "2.0"`. Duplicate keys are rejected.
3. A request from the plugin is refused with -32601. A response must carry an `id` the host issued.
4. `method == "event"`.
5. `type@v` is in the effective emits.
6. `data` has exactly the schema's keys. Extra or missing keys are rejected.
7. Integers are clamped to range (section 3.5). Negatives are `out_of_range`; a fraction is `field_not_allowed`.
8. Enums match exactly. An unknown value is rejected.
9. A string anywhere other than an enum slot is rejected.
10. `seq` is greater than the last value.
11. The rate bucket has room, at the granted rate.

The output is a typed `ConnectorEvent`, folded into a `ConnectorSnapshot`. A `revoked` or `needs_auth` status zeroes the counts and resets presence, and inbox and presence events fold into nothing until a later status clears it. Every presence event restamps its time, because `untilMin` counts from the report. Only the snapshot feeds the desktop, the menu and `connectors.json`. In-app sources, such as Apple Health later, would build the same typed events and use the same entry.

**`connectors.json`.** The app writes `JEB_HOME/connectors.json` with a private-file write, at most 1 KiB:

```json
{"v":1,"at":1795000000,"ttl":600,"slack":{"state":"connected","presence":"meeting","untilMin":45,"letters":2,"mentions":1}}
```

It is a sibling of `flags.json` and not part of it. Flags are durable user preferences with a 4 KiB cap, read fail-open. Connector state changes every few minutes and goes away when the host stops. If they shared a file, a connector could push it over the cap and the user's "drops off" choice would be ignored.

The reader code is the same, though: the flags path function becomes a general app-file path function. The mod parses the file strictly in a new `mod/hooks/outside.ts`: `v == 1`, enums and ranges as above, ignored when `now - at > ttl`, and anything else means "no connectors". The mod reads it only at decision points (`session.start` and the visit draw), at most once per 60 s, never on a quiet tick.

### 3.9 Versioning

- The manifest has `manifestVersion`. The host loads only versions it knows.
- The protocol is an integer, negotiated within the manifest's `min..max` and the host's supported set. A mismatch gives the -32010 error and the plugin is parked as `incompatible`.
- Events are versioned by `type@v`. A new field means a new `v`. The host may accept several versions and map them to one typed event.
- `connectors.json` is `v:1` and strict, like live records. A future mod that sees an unknown `v` ignores the file.
- For a later connector marketplace, the id is reverse-DNS, `publisher` and `integrity` are reserved, and nothing is keyed by path. A registry could supply manifests and signatures without a format change.

### 3.10 `jebctl` commands

New file `desktop/cli/Connectors.swift`, dispatched from `desktop/cli/main.swift`.

| Command | What it does |
|---|---|
| `jebctl connector list` | Lists connectors in this install and their state, read from `status.json`. With none it prints "No connectors are on." |
| `jebctl connector add <name>` | Finds the manifest in `~/.jeb/current/plugins/<name>/`, shows the grants and asks y/n (refuses without a TTY), runs `<exe> setup` attached to the TTY, writes `grants.json` and `enabled`, then posts `connectors-changed`. Running it again repairs the sign-in. |
| `jebctl connector remove <name>` | Removes the marker, posts the notification, waits up to 10 s for the host to stop the plugin, runs `<exe> forget`, then deletes `JEB_HOME/plugins/<id>/`. |
| `jebctl connector restart <name>` | Clears the parked state and posts the notification. |
| Update | Nothing new. Connectors ride the release: `follow` swaps `current`, the app reloads, and the host restarts plugins from the new `current`. |
| Rollback | Below the host's version, connectors are simply off. |
| `jebctl uninstall` | Runs `forget` for each enabled connector first. |

### 3.11 `jebctl doctor`

A new "Connectors" section is printed only when at least one `enabled` marker exists, so the no-connector output stays identical.

| Condition | Line | Step |
|---|---|---|
| Running and connected | `ok    Slack connector is on (connected)` | None |
| `offline` | `note  Slack connector is offline (no network); Jeb works without it` | None |
| `needs_auth` or `revoked` | `FIX   Slack connector needs signing in again` | New `FixID.connectorSignIn`, a sentence: "Run jebctl connector add slack" |
| Parked (crash loop or token shape) | `FIX   Slack connector was stopped after repeated failures` | New `FixID.connectorRestart`, runnable: `jebctl connector restart slack` |
| Marker present, manifest or binary missing | `FIX   Slack connector is on but this Jeb version doesn't include it` | Existing `.update` |
| `incompatible` | `FIX   Slack connector doesn't match this Jeb version` | `.update` |

Doctor never touches the Keychain, so it never causes a prompt. It trusts the state in `status.json`.

### 3.12 Plugin settings panel (shared UI)

A status menu item, "Connectors...", opens one panel. A list down the left shows each enabled plugin with its state from `status.json`. The right side shows the selected plugin's settings page. The app draws each page from a `settings` block in the plugin's manifest, so the panel holds no plugin-specific code and any later plugin gets a page by declaring one. Sign-in is not part of the panel: tokens stay with `jebctl connector add` and the plugin's own `setup` (question 9).

**Folder.** The UI is its own domain folder, `desktop/src/PluginUI/`, holding only generic code:

- `SettingsSchema.swift` parses and validates the manifest's `settings` block.
- `SettingsPanel.swift` is the `NSPanel` with the plugin list and page area.
- `PickList.swift` is a searchable multi-select: a search field, a results list and the chosen items shown as chips.
- `JebTheme.swift` holds the panel's look: the farm palette, a wood frame, a parchment list, and a pixel-art header drawn with the existing `PixelArt`.

`PluginUI` never imports host internals. It talks to the host through one small protocol, `PluginSettingsSource`, with `current(plugin, field)`, `search(plugin, field, query)` and `save(plugin, field, ids)`. `ConnectorHost` implements it. Tests implement it with a fake. Nothing in `PluginUI` names Slack.

**Manifest.** An optional `settings` block:

```json
"settings": {
  "fields": [
    { "key": "channels", "kind": "pick", "item": "channel", "label": "Channels Jeb listens in", "max": 50, "emptyMeans": "all" },
    { "key": "people", "kind": "pick", "item": "person", "label": "People who can DM Jeb", "max": 50, "emptyMeans": "all" }
  ]
}
```

In v1, `kind` is `pick` or `toggle`, and `item` is `channel`, `person` or `other`, which only picks the icon. `key` is `[a-z0-9_]`, at most 32 characters. `label` is ASCII, at most 48 characters. `max` is 1..200. A manifest with an invalid `settings` block loads without a page, and doctor notes it.

**Wire.** A UI class of messages, separate from events, requiring a `settings` block and the `ui` grant shown at `jebctl connector add`:

| Message | Direction | Fields |
|---|---|---|
| `ui.get@1` | out | `ref` (8 lowercase hex); `field` (a declared key) |
| `ui.search@1` | out | `ref`; `field`; `query`: printable ASCII, at most 64 characters, typed by the user |
| `ui.results@1` | in | `ref`, echoing an open `ui.get` or `ui.search`; `items`: at most 50 of {`id` `[A-Za-z0-9]`, at most 32 characters; `label` at most 80 characters; `hint` at most 40 characters} |
| `ui.save@1` | out | `ref`; `field`; `ids`: at most the field's `max` |
| `ui.saved@1` | in | `ref`; `outcome` in {saved, failed} |

The plugin stores the selection in its own data directory and applies it itself. The app stores no IDs and no labels.

**Names in the app.** This is the first time names cross the wire, and it changes the rule in section 4.5. Labels are accepted only:

- while the panel is open,
- in reply to a `ref` the host issued in the last 10 s, with at most one search in flight per field.

Labels are held in memory by `PluginUI` and dropped when the panel closes. They are never logged or written to `status.json`, `connectors.json` or `plugin.log`. They are never published, sent to the mod or band, or used by townsfolk or story lines. A `ui.results` with no open ref is `not_granted` and counts toward the refusal guard. The token screen still applies to every label. While the Broadcast Window or a camera feed is live, the panel shows "Hidden while broadcasting" instead of results.

**Feel.** Typing searches after a 250 ms pause. The arrow keys move through results, Return adds, Delete removes the last chip, and Escape clears the search. An empty selection shows what it means ("Listening in every channel Jeb is invited to"). Save is explicit. A failed save keeps the edit and shows the error in the page.

### 3.13 World store (`world.db`)

**What it is.** One SQLite database, `JEB_HOME/world.db` (0600), holding what Jeb remembers about its world: connector facts, townsfolk, places and the chronicle. It uses the system `libsqlite3` (`import SQLite3`), not a bundled copy, and is written to the SQLite 3.37 feature set: STRICT tables, RETURNING, UPSERT, WAL, partial indexes and window functions. No JSON functions and no FTS5, because no free text is stored. At open the app checks `sqlite3_libversion_number() >= 3037000` and, below that, runs without the world store and says so in doctor. macOS 15, the minimum, ships a newer SQLite.

**Owner.** The desktop app only, through one connection on World's own serial queue (`jeb.world.api`), not the connector host's. Nothing else opens it for writing. `jebctl doctor` never opens it: it reads `world-status.json`, which the app rewrites with the store's state (state, schema, last check, recovery, last backup, import result and skipped sources). The mod cannot read SQLite (open question 23).

**World API.** All reads and writes go through one small Swift interface in `desktop/src/World/`. No SQL appears outside it. The connector host writes through it now. The random decision-maker, which comes after the connectors, will read through the same interface.

**Three tiers.**

| Tier | Holds | Lifetime |
|---|---|---|
| Raw facts | Accepted connector events after Sanitize: kind, enums, counts, time | Thinned. Older rows are folded into per-day rows and then dropped. Windows are open question 25. |
| World things | Townsfolk, places, recurring callers: the things the story refers to | Never deleted. Unused things go dormant and can come back when they are seen again, with their history intact. |
| Chronicle | Per-day enums and counts of what happened | Kept. It is small by construction and keeps the story coherent after raw facts are thinned. |

Pruning follows the story: nothing a chronicle row or a world thing points at is removed without being folded first.

**Keeping it from corrupting.** The goal is that it cannot corrupt in normal use:
- WAL journal mode with `synchronous=NORMAL`. A power cut can lose the last few commits but cannot corrupt the file.
- Every write is a transaction. Multi-row changes (thinning, migrations, imports) are one transaction each.
- One writer, one connection, one queue. No process copies, moves or edits the live file while it is open.
- `PRAGMA quick_check` at app start and after each backup.

**Backups.** Weekly, and once after the first migration, the app writes a copy with `VACUUM INTO` to a temporary file, checks it with `quick_check`, and compresses it with LZMA from Apple's Compression framework (no new library) to `JEB_HOME/backups/world-<YYYYMMDD>.db.lzma` (0600). The two newest backups are kept. A backup is skipped under the same conditions as jobs (section 3.14).

**If it corrupts anyway.** When `quick_check` fails or the file cannot be opened:
1. The damaged file is moved aside as `world.db.corrupt-<stamp>`. Only the newest such copy is kept.
2. The newest backup that decompresses and passes `quick_check` is restored, and the loss is logged in plain words ("Jeb's world was restored from the backup of 2026-12-07").
3. If no backup is usable, the app starts a fresh, empty world and says so once. The farm, the store and the user's settings live outside `world.db` and are unaffected.

Doctor shows the last backup date, the last check result, and any restore or fresh start.

**Schema versions.** `PRAGMA user_version` holds the schema number. Changes are ordered migrations from that number, each in its own transaction. A database newer than the build is left alone and reported, never downgraded. The first migration includes the one-time import of `story.json` (section 5, chunk 2d). `notifications.json` is not imported: it holds the user's notification settings and the greeted record, which are not world data and stay where they are.

### 3.14 Background jobs

Connector work runs as queued background jobs, aimed at the least CPU, battery and network a job can use.

**Declared in the manifest.** A plugin lists its jobs in an optional `jobs` block:

```json
"jobs": [
  { "id": "presence", "every": "1h", "argv": ["job", "presence"], "timeout": "20s" },
  { "id": "folk-refresh", "every": "7d", "argv": ["job", "folk-refresh"], "timeout": "60s" }
]
```

`id` is `[a-z0-9-]`, at most 32 characters. `every` is a minimum interval, never a schedule to catch up on, from 1h to 365d. At most 4 jobs per plugin. The block is all or nothing: one bad entry drops every job of that plugin (the plugin itself still loads and serves). `argv` is appended to `exec.path`. `timeout` is 1 to 120 s. A job speaks the same wire as `serve` (section 3.4), so everything it reports passes `Sanitize.accept`, and its accepted events land in the raw tier.

**One queue, one worker.** Jeb runs one job-queue worker with concurrency 1 across all plugins. At most 8 jobs wait. A job that comes due while the queue is full stays due and joins at a later check (the queue checks every minute and whenever a job finishes); it is neither skipped nor replayed. Oldest due first, and a job is never queued twice. An overdue job runs once, however many intervals it missed. A job that overruns its timeout gets the shutdown ladder (section 3.2) and counts as an abnormal exit. The built-in weekly backup (section 3.13) is plugin `jeb`, job `backup`; it holds the same single slot but runs in-process, not as a child. A job runs beside the plugin's `serve` connection (open question 24).

**Job parking.** The queue counts a job's crashes and timeouts in a row, saved with its state so an app restart does not reset the count. A job that ends `ok` resets it; `failed` and `skipped` leave it alone. At 3 in a row, all of that plugin's jobs are parked (one log line, ids only). They stay parked until the plugin's version changes: each saved job record carries the version, and a parked record whose plugin has a different version is unparked with the count at 0. Crashes and timeouts never touch its `serve` connection. A job that prints a secret-shaped line parks the whole plugin at once, jobs and serve alike, the same rule as serve. The same holds the other way: a leak from serve parks every job at once. Both directions end the same way: parked until the version changes or Retry, with one log line (`<id> parked: it printed a secret-shaped line`).

**When the Mac is busy, jobs wait.** No job or backup starts while:
- the Mac is going to sleep or asleep (`NSWorkspace` sleep and wake notifications),
- Low Power Mode is on (`ProcessInfo.isLowPowerModeEnabled`),
- the thermal state is `serious` or `critical` (`ProcessInfo.thermalState`).

A running job is allowed to finish. Missed runs are not replayed: when conditions clear, each overdue job runs once. The same gates apply to the built-in backup.

## 4. First connector: Slack

### 4.0 External facts and assumptions

Verified on 2026-11-25:

- **Socket Mode** (docs.slack.dev/apis/events-api/using-socket-mode): uses an app-level `xapp-` token. The WebSocket URL comes from `apps.connections.open`, with the token in the `Authorization` header. Up to 10 connections. Each envelope has an `envelope_id` that must be acknowledged. Connections refresh "once every few hours", with `warning` and `refresh_requested` disconnects. Socket Mode apps are "not currently allowed in the public Slack Marketplace".
- **Rate limits** (docs.slack.dev/apis/web-api/rate-limits): Tier 1 is 1+ per minute, Tier 2 20+, Tier 3 50+, Tier 4 100+. A 429 carries `Retry-After`. Posting is "no more than one message per second per channel".
- **Changelog 2025-05-29** (docs.slack.dev/changelog/2025/05/29/rate-limit-changes-for-non-marketplace-apps): `conversations.history` and `conversations.replies` drop to 1 request per minute for commercially distributed non-Marketplace apps. "Internal customer-built applications are not impacted."
- **`app_mention`** needs `app_mentions:read`. No event is sent when the app is not in the conversation. DMs do not trigger it, so `message.im` is used for those.
- **`message.im`** needs `im:history` and has `channel_type: "im"`.
- **`users.profile.get`**: bot or user token with `users.profile:read`. Tier 4. `status_text` up to 100 characters, `status_emoji`, and `status_expiration` as a Unix timestamp where 0 means no expiry.
- **`user_status_changed`** needs `users:read`, and its payload carries `name`, `real_name` and `display_name`.
- **`tokens_revoked`** and **`app_uninstalled`** need no scope. The first lists user IDs, not tokens. The second may arrive before or after the first, and the app is uninstalled "until its final user and bot tokens are revoked".
- **`chat.postMessage`** needs `chat:write`. The app must be in the channel unless it has `chat:write.public`. A user ID as `channel` opens a DM with the app. About 1 message per second per channel.
- **OAuth v2**: `redirect_uri` "must use HTTPS". The exchange in `oauth.v2.access` needs the client secret. "OAuth tokens do not expire" unless token rotation is on.

Assumptions to check in chunk 0:

- **A1.** App-level token scope `connections:write` for `apps.connections.open`. Check docs.slack.dev/reference/methods/apps.connections.open.
- **A2.** Envelope ack time limit and the retry window. Check the Socket Mode page and docs.slack.dev/apis/events-api.
- **A3.** App manifest format (`settings.socket_mode_enabled`, `oauth_config.scopes.bot`, `settings.event_subscriptions.bot_events`). Check docs.slack.dev/app-manifests.
- **A4.** Error strings `invalid_auth`, `token_revoked`, `account_inactive`. Check the "Errors" section of the auth.test and users.profile.get pages.
- **A5.** `auth.revoke` with a bot token. Check docs.slack.dev/reference/methods/auth.revoke.
- **A6.** `message.im` also delivers the bot's own messages (with `bot_id` or a subtype), which must be filtered. Check the message event subtypes page.
- **A7.** Adding a scope later (`chat:write`) requires reinstalling the app. Check docs.slack.dev/authentication/installing-with-oauth.
- **A8.** Calendar integrations set a calendar emoji for "In a meeting". Check the help pages of the Google Calendar and Outlook Calendar apps for Slack.
- **A9.** `apps.connections.open` rate tier. Check its reference page.
- **A10.** Workspace admin approval may be required to install a custom app. Check Slack's help center, "Manage app approval".
- **A11.** Web API responses carry the token's granted scopes in an `X-OAuth-Scopes` header, so `auth.test` can verify them (section 4.3). Check the auth.test page and a live response.
- **A12.** `users.profile.get` with a `user` argument returns another member's `pronouns` and `title` with only `users.profile:read`. Check its reference page.
- **A13.** A member's timezone needs `users.info` and therefore `users:read`. Check whether any field reachable with `users.profile:read` gives it instead.
- **A14.** Whether the avatar's main colour can be taken without image decoding (Foundation has none), for example from a profile field. Check `users.profile.get` and `users.info` output. If not, `palette` comes from the `folk` ID (section 4.10).
- **A15.** Mentioning the bot in a channel with a code works for pairing when the app has no DM scopes (section 4.4).

### 4.1 Transport

| Approach | Verdict |
|---|---|
| Events API (HTTP) | Needs a public HTTPS endpoint. A laptop has none, so it waits for a Jeb server. |
| Polling `conversations.history` | Needs `*:history` scopes over whole conversations, sees far more than needed, and is 1 request per minute for distributed non-Marketplace apps. |
| **Socket Mode (chosen)** | An outbound WebSocket. No public URL, works behind NAT, and is Foundation `URLSessionWebSocketTask` with no third-party package. Its only limit is no Marketplace listing, which does not matter for an internal app. |

Status is the exception. It is polled with `users.profile.get` for the one paired user every 120 s, which is 0.5 requests per minute against a 100+ tier. The alternative, `user_status_changed`, would stream every colleague's name and status into the plugin.

### 4.2 Tokens and the app

A bot token (`xoxb-`) plus an app-level token (`xapp-`). No user token in v1.

- A bot sees only what people deliberately send to @Jeb, so senders have chosen to address Jeb.
- It can read the owner's status with `users.profile:read`.
- A user token with `im:history` would expose every private conversation the user is in. That is too much for a farm game.

Jeb ships `plugins/slack/slack-app-manifest.json`. The user, or the org's admin, creates the app with "Create from manifest", installs it to the workspace, and pastes the two tokens into `jeb-slack setup`. This makes it an internal customer-built app, exempt from the 2025 limits and fine for Socket Mode. A distributed OAuth app would need an HTTPS redirect, so it waits for a Jeb server.

### 4.3 Minimum scopes: read-only, channels only by default

The connector is read-only, and by default it cannot read DMs at all. The limit lives in the token's scopes, so it holds whatever the plugin's code does, without the host taking over the Slack connection.

| Scope | Token | For | Default |
|---|---|---|---|
| `app_mentions:read` | bot | Counting @Jeb mentions, pairing (A15) | On |
| `users.profile:read` | bot | The owner's status; townsfolk pronouns and title (A12) | On |
| `connections:write` | app-level | Socket Mode (A1) | On |
| none | bot | `tokens_revoked`, `app_uninstalled` | On |
| `dnd:read` | bot | Quiet mode: the owner's Do Not Disturb state | On |
| `im:history` + event `message.im` | bot | Counting DMs to @Jeb | **Opt-in** ("Allow DMs" in setup) |
| `chat:write` | bot | Approved posts | Chunk 6 only, opt-in; needs a reinstall (A7) |

Added for the settings panel (chunk 4b, used from chunk 5): `channels:read` and `users:read`, read only for searches the panel sends. Added for quiet mode (decided, owner 2026-11-30): `dnd:read`, so Slack's Do Not Disturb quiets Jeb the way a meeting status does (question 7). Not requested: `channels:history`, `chat:write.public`, or any user scope.

**Channel whitelist.** A bot only receives `app_mention` from channels it has been invited to. Inviting @Jeb is the outer whitelist, and Slack enforces it. Chunk 4b adds an inner one: in the settings panel (section 3.12) the user picks which channels count and which people's DMs count. The plugin stores those IDs in its data directory and drops anything else before counting. Searching needs `channels:read` and `users:read`, added to both app manifests in chunk 5 (decided, questions 19 to 22). The app itself still stores no channel or user list.

**DMs are an opt-in.** Jeb ships two app manifests, `slack-app-manifest.json` (channels only) and `slack-app-manifest-dms.json` (adds `im:history` and `message.im`). Turning DMs on or off means switching manifest and reinstalling (A7), which issues a new token. Without DMs, `letters` stays 0, and setup says so in one sentence: "Jeb will only see @mentions in channels you invite it to, not direct messages."

**Scope check.** The host never holds a token (section 3.7), so the check runs in the first-party plugin, which ships in the signed release. In `setup`, and again at each `serve` start, the plugin calls `auth.test` and compares the granted scopes (A11) against the allowlist for the chosen mode. Any scope outside it, such as `chat:write` without the chunk 6 grant, fails setup before the token is stored, and at `serve` start it reports `connector.status {state:"needs_auth"}` and exits. Doctor then shows its FIX.

### 4.4 Pairing

- `setup` prints a 6-digit code and asks the user to mention @Jeb with it in any channel the bot is in (A15), or to DM it when DMs are on.
- The plugin takes the sender ID of the `app_mention` (or `message.im`) whose text, minus the mention, equals the code.
- The owner's user ID is stored in `JEB_CONNECTOR_DATA/config.json` (0600). It is an identifier, not a secret, and it never leaves the plugin.
- During pairing, message text is compared in memory and then dropped.

### 4.5 What Jeb does with each input

| Slack input | In the plugin | Event to the host | Desktop | Band (mod) |
|---|---|---|---|---|
| DM to @Jeb, only with DMs opted in (`message.im`, not from the bot itself, A6) | Ack the envelope, `letters += 1` (cap 99), drop text, user, channel and ts at once. A ts set is kept for dedupe only, in memory, capped at 500 and expiring after 24 h. | `slack.inbox`, coalesced to at most one per 10 s | The flag goes up on the mailbox prop with a count shown as 1-9 or "9+". | At the next visit decision, a mail visit may come outside the usual 10:00-14:00 window, with a line written from the count only (section 4.11). |
| @Jeb in a channel (`app_mention`) | Same, `mentions += 1` | Same | Same flag | A line written from the count and, once known, the caller's townsfolk (sections 4.10, 4.11), such as "Old Hollis is hollerin' for you from the fence." |
| Owner's status change (poll) | Map `status_emoji` through a fixed allowlist (calendar to `meeting`, plate to `lunch`, palm tree to `vacation`, and so on) and everything else to `other`. `status_text` is never read. Expiry is rounded to 15 minutes. | `slack.presence` on change only | A pose or sign, such as a "Gone fishin'" sign for vacation. Nothing for `none` or `other`. | `meeting` or `focus` makes the band no louder than `ambient`. The user's own `talk` setting is never raised, and `silent` stays silent. |
| User opens the mailbox (prop click or menu item) | Reset the counts | `jeb.ack {what:"inbox"}` from the host | The flag goes down | None |

Jeb never shows or says a sender, a channel, a body or a status text. A caller appears only as their generated townsfolk. The one exception is the settings panel (section 3.12): it shows channel and people names while it is open, only for picking the whitelist.

### 4.6 Posting

- **v1 (chunk 5): nothing.** The connector is read-only, enforced by its scopes (section 4.3).
- **Chunk 6, opt-in.** A menu item "Post farm report to Slack..." opens a dialog showing the exact host-rendered text, with Post and Cancel. Each post needs its own click. There is at most one post per template per day and six per day in total. The destination is the owner's DM with @Jeb, or one channel ID chosen in `setup`, stored only in the plugin's data directory. Neither Claude Code nor the mod can trigger a post.

### 4.7 Rate limits

| Call | Our rate | Slack's limit |
|---|---|---|
| `users.profile.get` | Every 120 s | Tier 4 |
| `apps.connections.open` | Only on (re)connect, backoff 1 s up to 5 min with jitter, at most 1 per minute when steady (A9) | |
| `chat.postMessage` | At most 6 per day | About 1 per second per channel |

On a 429 the plugin honours `Retry-After`, emits `connector.status {state:"rate_limited", retryAfterS}`, and the menu shows "Slack: waiting". The plugin keeps a single Socket Mode connection.

### 4.8 Offline behaviour

- With no network at start, or after sleep, the plugin reports `offline` and reconnects with backoff. The desktop hides the flag after 10 minutes stale, and the band ignores `connectors.json` once `now - at > ttl`. Otherwise Jeb works as today.
- Events missed while offline are missed (A2). Counts are ambience, not a ledger.
- Live counts live in plugin memory, so a plugin restart resets them. What was accepted before the restart is already in the raw tier of `world.db`.
- On Slack's routine refresh (`refresh_requested`, `warning`), the plugin opens the new connection before closing the old one. Refreshes are **[verified]**. The overlap technique is an assumption (A2).

### 4.9 Revocation

The plugin treats these as revocation: a `tokens_revoked` or `app_uninstalled` event, a Web API error of `invalid_auth`, `token_revoked` or `account_inactive` (A4), or an auth failure from `apps.connections.open`. It then sends `connector.status {state:"revoked"}`, deletes its Keychain items and exits 0.

The host records `revoked` and does not restart it. The menu shows "Slack: signed out (run `jebctl connector add slack`)". Doctor shows a FIX. The farm is unaffected.

`jebctl connector remove slack` runs `forget`, which calls `auth.revoke` (A5), deletes the Keychain items and the data directory. Jeb then tells the user they can also delete the Slack app from the workspace.

### 4.10 Townsfolk

Each Slack teammate who calls on the owner becomes a townsfolk on the farm. The app generates them from what Slack says about the person, and what comes out is a surprise. Nothing identifying crosses the wire.

**In the plugin.** On first sight of a user ID (a mention, or a DM when DMs are on), the plugin reads that member's profile (A12, A13), maps it to the enums of `slack.folk@1` (section 3.5) and drops the profile at once:

| Field | Source | Rule |
|---|---|---|
| `pronouns` | Slack's own pronouns field | `she`, `he` or `they` when the field says so, otherwise `unset`. Never guessed from a name or photo. `unset` is shown as they/them. |
| `palette` | The avatar's main colour (A14) | One of 8 buckets. If A14 fails, taken from the `folk` ID. |
| `hours` | Timezone and activity times (A13) | `early`, `day`, `late` or `unknown` |
| `craft` | The profile title | Matched against a fixed keyword table; `other` when nothing matches. The title itself never leaves the plugin. |
| `chatter` | How often they call, over 30 days, in plugin memory | `quiet`, `some` or `lots` |

The profile is re-read at most weekly per member, and an unchanged mapping sends nothing.

**Identity.** `folk` is `HMAC-SHA256(workspaceKey, teamId + userId)`, cut to 16 lowercase hex. `workspaceKey` is 32 random bytes in the plugin's Keychain items (account `folk`). The same person always maps to the same `folk`, but it can't be traced back to them without the key, and two workspaces can never be linked. The user ID-to-folk table stays in plugin memory and `JEB_CONNECTOR_DATA` only.

**In the app.** The host keeps one record per townsfolk in the world-things tier of `world.db` (section 3.13). The generated character is saved once and never re-rolled, so later generator changes affect new arrivals only. A record, shown as JSON:

```json
{
  "schema": 1,
  "id": "uuid assigned on first sight",
  "source": { "plugin": "com.jeb.slack", "keyId": 1, "folk": "16 hex" },
  "traits": { "pronouns": "they", "palette": 3, "hours": "late", "craft": "build", "chatter": "lots" },
  "character": { "gen": 1, "...": "whatever the generator made" },
  "firstSeen": "2026-12-01",
  "story": {}
}
```

- Everything else in Jeb (story, visits, relationships, a later Jebverse) points at `id`, never at `folk`. Changing how `folk` is made, rotating the key (`keyId`), or merging two sources into one person never breaks a history.
- The owner may rename a townsfolk ("the beekeeper is Dana"). That label is stored in its own local-only table in `world.db`, and is never synced, logged or sent anywhere.
- The character generator and what it makes are the surprise. Tests check the mechanics only: a record is written once, its schema, and that `character` never changes after the first write.

**Jebverse later.** A shared world syncs townsfolk records (`id`, `traits`, `character`, `story`) and never `folk`, Slack IDs or local names. For two teammates' Jebs to agree that a townsfolk is the same person, they need the same `workspaceKey`. Sharing it is an explicit opt-in, with a plain warning that anyone holding the key and a list of user IDs can tell who is who. Until then each install has its own key, and the `schema` and `keyId` fields keep the later migration simple.

**Broadcasting.** While the Broadcast Window or a camera feed is live, townsfolk names and local labels are hidden. Habits such as "always calls at 9 sharp" can identify people on someone else's screen.

### 4.11 Story lines

- Band and visit lines are written fresh by Jeb, not drawn from a fixed list. The only input is counts, enums and generated townsfolk characters, never Slack text, so a line cannot repeat anything said in Slack. It can say that someone came by, never who they really are or what about.
- Every generated line passes an output word filter before it is shown: a small word list kept in the mod, matched on whole words. No library is added, and no Slack text is ever filtered, because none ever arrives.
- Story never invents content for a real message ("a letter from Hollis about the deploy"); at most it says how many letters there are and who called.

## 5. Phased plan

**One release (decided, owner 2026-11-30).** The chunks merge to `main` as they finish, but no release is cut until chunk 5, the first Slack connector, is done. That release carries the macOS 15 minimum (already on `main`), every chunk through 5, and the world.db data migration together. Its notes say "requires macOS 15". New mod tests go in new files.

**Chunk 0: spike (not shipped).** On a throwaway workspace and a scratch macOS user, check A1 to A15, measure the Keychain prompt after re-signing ad-hoc versus with a self-signed identity, and measure `URLSessionWebSocketTask` reconnect behaviour, check `dnd.info` with `dnd:read` for quiet mode, and find whether a Mac Focus state can be read without new entitlements. Output: a short decision record. Risk: none to users.

**Chunk 1: wire codec and Sanitize (pure, unused).**
Files: `desktop/src/ConnectorWire.swift`, `desktop/src/Sanitize.swift`, `desktop/src/build.sh`, `desktop/tests/sanitize-test.swift`.
Tests: the seam is `Sanitize.accept(line:grants:last:)`, observed by return value across a golden table of 40+ lines (valid events, oversize, NUL, bad UTF-8, duplicate key, extra field, wrong types, unknown enum, out-of-range, seq regression, not granted, plugin request, unknown response id, token shape, nested object). A second seam is the pure snapshot fold, observed by the resulting value. Risk: low.

**Chunk 2: connector simulator, then host lifecycle behind markers.**
The simulator comes first. `plugins/sim/` is a plugin like any other (section 3.0), in Swift with Foundation only, and never bundled. It speaks the real wire and goes through the real Sanitize. Its modes:
- **Scenario mode (tests):** reads a scenario file from `plugins/sim/scenarios/`, with a fixed seed and a fake clock, so every run produces the same events. Scenarios: a quiet day, a busy morning, in a meeting, a new townsfolk, a token revoked, an event flood, a reply flood, hostile lines (token shape, an oversize line with a token, bad JSON, seq games including 4294967295), ignoring shutdown, and a crash loop.
- **Live mode (development):** makes up a believable stream, so the band, the mailbox and townsfolk can be watched without Slack, against a separate `JEB_HOME`.

Files: `plugins/sim/` (plugin.json, src/, scenarios/, build.sh), `desktop/src/ConnectorHost.swift`, `desktop/src/main.swift` (start after `takeOver`, never under `JEB_BENCH`, stop on SIGTERM, SIGINT and SIGUSR1), `desktop/src/build.sh`, `desktop/tests/connector-host-test.swift`. The simulator replaces the sh fixture connectors.
Host items from the chunk 1 review: the reply bucket, the token screen in the splitter, parking after repeated seq regressions, a fresh `SeqState` per spawn, and the host-side protocol check (section 3.2).
Tests: the seam is `ConnectorHost(root:home:clock:)` built with a fixture root that holds the simulator. The root is an init parameter, not an environment variable, so no production override exists. Fixtures cover a good plugin (observe the wire transcript and `status.json`), one that ignores shutdown (gone within 6.5 s), a crash loop (restart times on a fake clock, parked after 5), a flood (dropped counts, snapshot publishes at most 1 Hz), a 1 MiB line, a token leak (parked), and an old protocol (`incompatible`). With no markers, no process is spawned and no `plugins/` directory is created. Risk: medium. Nothing runs without a marker, and only `jebctl` in chunk 4 can create one.

**Chunk 2d: world.db, the data migration, and the job queue.**
The store, backups and recovery follow section 3.13, and the job queue follows section 3.14. The data migration is a required step: existing installs keep their data. The first time a world.db build runs, it imports the JSON world data Jeb keeps today under `~/Library/Application Support/Jeb` once. That is `story.json` only. `notifications.json` is out of scope: it holds user settings and the greeted record, not world data.
- The import is one transaction. A crash or a quit part-way leaves no half-imported database, and the next start runs it again.
- The schema version lives in `PRAGMA user_version`. Later changes are ordered migrations from that number. A database newer than the build is left alone and reported, never downgraded.
- `story.json` is a single thread, `{d, id, step}`. It is imported as one `chronicle_day` row (kind `story.thread`, `e1` = id, `n` = step), stamped with the file's own day `d`. The file is mirrored: it stays in place, because the app still reads and writes it. A source that is moved aside instead goes to `migrated/` after the import commits; nothing is ever deleted.
- A missing, unreadable or malformed file is logged in plain words and skipped. It never stops the app from starting.
- It runs after the existing move from `~/.claude/jeb-desktop` (`desktop/cli/Home.swift`), so it always reads the current data folder.
- `jebctl doctor` shows the store state from `world-status.json` (it never opens SQLite); skipped sources appear as a note. With no status file there is no World group.

Files (proposed): `desktop/src/World/` (`WorldStore.swift`: open, `user_version`, migrations, `quick_check`; `WorldImport.swift`: the JSON import; `WorldBackup.swift`: backup, restore, fresh start; `World.swift`: the world API), `desktop/src/JobQueue.swift`, `desktop/src/ConnectorHost.swift` (jobs, raw-tier writes), `desktop/src/build.sh` (FILES), `desktop/cli/Doctor.swift`, `desktop/tests/world-test.swift`, `desktop/tests/job-queue-test.swift`, sim scenarios with jobs.
Tests: the seam is the import run against a fixture data folder, observed by the database rows, `user_version`, and the files moved aside. Cases: a full old home, an empty home, a malformed `story.json` (skipped, the rest imported), a crash simulated mid-import (nothing committed, the second run completes), a second run after success (no change), and a database newer than the build (left alone). Doctor goldens for each state. Backup and recovery, through the store seam with a fixture folder: a backup round-trips; a damaged file is moved aside and the newest good backup restored; a damaged backup falls back to the older one; no usable backup starts a fresh world; observed by files on disk and the world API's return values. Job queue, through `JobQueue` with a fake clock and fake power, thermal and sleep sources: one process at a time across two sim plugins (observed by the spawn log), no start while asleep, in Low Power Mode or at `serious` thermal state, one run per overdue job after conditions clear, a timeout runs the shutdown ladder, 3 crashes or timeouts in a row park every job of that plugin (persisted, `ok` resets the count, `failed` neither counts nor resets, another plugin's jobs keep running, `serve` is never touched), and a changed plugin version unparks them. Risk: medium. It touches every user's existing data once, mitigated by the single transaction and by never deleting the originals.

**Chunk 3: band file and desktop surface.**
Files: `desktop/src/ConnectorHost.swift` (writes and removes `connectors.json`), `desktop/src/Homestead.swift` (flag and poses), a mailbox-flag sprite, `mod/hooks/outside.ts`, `mod/hooks/flags.ts`, `mod/hooks/register.tsx`, `mod/hooks/visits.ts`, `mod/tests/outside.test.tsx`, `desktop/tests/connectors-file-test.swift`.
Tests: `outsideOf` return values for valid, wrong version, stale, oversize, extra key, bad counts and missing file. A register-level test with the `claude-code/testing` mock observes the call log: a quiet tick makes zero `$` calls and a visit decision makes one read. A visit test observes that mail can be drawn outside 10:00-14:00 when letters exist. Swift tests observe the `connectors.json` bytes against a golden (mode 0600) and a golden PNG from a screenshot fixture. Risk: low to medium. Behaviour changes only when the file exists, and only the app writes it.

**Chunk 4: `jebctl connector`, doctor and uninstall.**
Files: `desktop/cli/Connectors.swift`, `desktop/cli/main.swift`, `desktop/cli/Commands.swift`, `desktop/cli/Doctor.swift`, `desktop/cli/Install.swift`, `docs/reference.md`, `desktop/cli/tests/ConnectorTests.swift`, new cases in `desktop/cli/tests/DoctorTests.swift`.
Tests: the existing CLI harness sandbox with a fixture bundle whose setup and forget scripts log their argv. Observes files written (`enabled`, `grants.json` at 0600, nothing without a TTY), golden stdout for `connector list`, doctor goldens (existing output unchanged with no markers, new ones for each state), and that `forget` ran before `JEB_HOME` was purged. Until Slack ships, `add slack` prints "This Jeb version has no Slack connector". Risk: low to medium. It ships without Slack, and doctor stays silent without markers.

**Chunk 4b: plugin settings panel (shared UI).**
Files: `desktop/src/PluginUI/` (`SettingsSchema.swift`, `SettingsPanel.swift`, `PickList.swift`, `JebTheme.swift`), `desktop/src/build.sh` (FILES), `desktop/src/StatusMenu.swift` ("Connectors..."), `desktop/src/ConnectorWire.swift` and `Sanitize.swift` (the `ui.*` schemas), `desktop/src/ConnectorHost.swift` (ref tracking, `PluginSettingsSource`), `plugins/sim/` (a `settings` block and a made-up directory of about 200 channels and people, in live and scenario modes), `desktop/tests/plugin-ui-test.swift`, new rows in the sanitize and connector-host goldens.
Tests: `SettingsSchema` by return value for valid, missing, oversize and bad-kind blocks. The `PickList` view model by return value: filter, add, remove, `max` reached, empty meaning. Through the host seam with the sim fixture, a search puts one `ui.search` on the sim's stdin transcript and its results reach the source. An unsolicited or late `ui.results` is rejected and counted. A byte scan of `status.json`, `plugin.log` and the app log after a session finds no label. A golden PNG of the panel from a fixture source, in light and dark. Risk: medium. It is the first time names enter the app, mitigated by request-only replies, memory-only labels and the byte scan.

**Chunk 5: Slack connector, read-only and opt-in, with townsfolk.**
Files: `plugins/slack/plugin.json`, `plugins/slack/slack-app-manifest.json` and `slack-app-manifest-dms.json`, `plugins/slack/src/` (main, Keychain, SocketMode, WebAPI, SlackCore, StatusMap, FolkMap, Setup), `desktop/src/Sanitize.swift` (the `slack.folk` and `slack.call` schemas), the townsfolk record store in the app, `plugins/slack/build.sh`, the `dev/release` build step and `dev/release/Bundles.swift` (tree and required lists), `desktop/cli/Follow.swift` (architecture check), the network statement in `README.md`, a Slack setup doc.
Tests: the seam is the pure `SlackCore.handle(envelope:)`, observed by return value for recorded-shape envelopes (mention, DM from a user, DM from the bot, duplicate ts, other subtypes, revocation events, hello, warning, refresh), and with a whitelist set, a mention from an unlisted channel and a DM from an unlisted person count nothing. The plugin's `settings` page: `ui.search` maps to `conversations.list` and `users.list` against the loopback server. A property check asserts no user, channel, ts or text string appears in any output. `StatusMap` is checked by return value. `WebAPI` runs against the loopback HTTP test server with the base URL as an init parameter, and observes the wire request (bearer header present, token absent from URL and body), 429 handling, and `invalid_auth` leading to a Keychain delete. `SecretStore` is a protocol with an in-memory fake. An end-to-end test runs the chunk 2 host against a loopback WebSocket fake and observes wire messages and `connectors.json` bytes. The bundle dry run fails when the binary is missing or single-architecture. Risk: high. This is the first networked component that holds secrets, against a third-party API that can change. Mitigations: off by default, read-only, parked on any leak signal, visible in doctor.

**Chunk 6: approved posting (optional).**
Files: `plugins/slack/plugin.json`, the app manifest (`chat:write`), `desktop/src/ConnectorHost.swift`, `desktop/src/StatusMenu.swift`, `desktop/src/Sanitize.swift`, `plugins/slack/src/SlackCore.swift` and `WebAPI.swift`, the grant prompt in `jebctl connector add`.
Tests: through the menu test hook, a Post click produces exactly one outbound wire message with host-rendered text and Cancel produces none. A result with an unknown ref is rejected (return value). The plugin's daily cap turns a seventh post into `failed` with no HTTP request. A post without the grant is never sent (stdin transcript). Risk: medium. Jeb acts for the user, mitigated by per-post approval and fixed templates.

## 6. Open questions

1. **Setup burden.** Each user creates a Slack app from the shipped manifest and pastes two tokens, and many workspaces require admin approval for custom apps (A10). A one-click "Add to Slack" needs an HTTPS OAuth redirect, which means a Jeb server. *Recommendation:* accept the manual setup for v1, state the admin-approval requirement up front in the setup doc, and revisit a hosted OAuth app only if a server exists for other reasons.
2. **Which Slack feature is the point?** Status-driven quieting of the band, or counting DMs and mentions to @Jeb. The second only matters if people message the bot. *Recommendation:* treat status as the core feature and counts as secondary. Chunk 0 should confirm that status alone justifies the setup cost before chunk 5 is built.
3. **Keychain prompt after every update.** Ad-hoc signing gives a new cdhash each release, and probably an "allow access" prompt each time. *Recommendation:* let chunk 0 measure it. If it prompts, sign release binaries with a stable self-signed code-signing identity kept with the `jeb-release` key. That needs no Apple Developer ID. Otherwise accept one prompt per update for Slack users only.
4. **One Jeb Slack app or one per workspace?** *Recommendation:* a per-workspace internal app from the shipped manifest now. A distributed app needs the HTTPS redirect from question 1.
5. **A user token for "you were mentioned anywhere" or unread counts?** *Recommendation:* no for v1. It would expose all of the user's DMs and channels to the plugin.
6. **Should Jeb post at all?** *Recommendation:* ship chunk 5 read-only, then decide on chunk 6 after use. If it ships, keep per-post approval of the exact text.
7. **May Slack presence quiet the band?** *Decided (owner, 2026-11-30):* yes, and Slack's Do Not Disturb (`dnd:read`) counts too. A Mac Focus state joins it if chunk 0 finds it readable. `meeting` and `focus` cap talk at `ambient`, never raise it, and leave `silent` alone.
8. **Letters without the mailbox upgrade?** *Recommendation:* the flag appears only on an owned mailbox. Otherwise show a count in the menu only, so the game's economy stays intact.
9. **Setup surface: Terminal or a menu window?** *Recommendation:* Terminal (`jebctl connector add`) for v1, where the plugin reads tokens itself. A window would make the app the Keychain item's creator and the host a token handler.
10. **Apple Health in-app versus ad-hoc signing.** HealthKit needs entitlements and a provisioning profile, which ad-hoc signing cannot carry **[assumption: Apple HealthKit entitlement docs]**. Whether HealthKit is available on macOS at all also needs checking. *Recommendation:* put Health behind the signing decision in question 3, and route it through `Sanitize.accept` when it comes.
11. **Persist inbox counts across restarts?** *Superseded (owner, 2026-11-30):* accepted events now land in the raw tier of `world.db` (section 3.13). Live counts still reset with the plugin.
12. **Sibling `connectors.json` or keys in `flags.json`?** *Recommendation:* a sibling file with the same reader and writer code, so connector churn can never push user preferences past their 4 KiB cap.
13. **Allow sideloaded connectors before a connector marketplace?** *Recommendation:* no. v1 loads only from the signed `~/.jeb/current/plugins`. Developers test with a dev build and a separate `JEB_HOME`.
14. **Count connector activity in telemetry?** *Recommendation:* no, apart from doctor's local `status.json`.
15. **Townsfolk inputs.** *Decided (owner, 2026-11-25):* generate from Slack-derived enums only (`pronouns`, `palette`, `hours`, `craft`, `chatter`, section 4.10), never from names, photos or bio text. Open: whether `hours` is worth `users:read` if A13 says it needs it. *Recommendation:* no; send `unknown` instead.
16. **Sharing the townsfolk key for a Jebverse.** *Recommendation:* a key per install until a shared world exists, then sharing a workspace key as an explicit opt-in per team, with the warning in section 4.10.
17. **Output word filter.** *Recommendation:* a short word list of our own in the mod, matched on whole words, applied only to generated lines. No library.
18. **DMs.** *Decided (owner, 2026-11-25):* off by default, an opt-in through a second app manifest (section 4.3). Without DMs, `letters` stays 0.
19. **What an empty whitelist means.** *Decided (owner, 2026-11-30):* "all", so the connector behaves as before until the user picks. Per field, through `emptyMeans`.
20. **Names that aren't ASCII.** Sanitize accepts printable ASCII only and no escapes. *Decided (owner, 2026-11-30):* for v1 the plugin folds labels to ASCII (Müller to Muller) and drops what can't fold. Widening Sanitize to UTF-8 is its own decision.
21. **Private channels.** They need `groups:read`. *Decided (owner, 2026-11-30):* no. List public channels plus those Jeb was invited to.
22. **`users:read` exposure.** It lets the bot read the whole member list, not just people who call on Jeb. *Decided (owner, 2026-11-30):* accept it for search only. The plugin keeps no copy beyond the stored whitelist IDs, and it replaces question 15's reason for avoiding the scope.
23. **How the mod sees the world.** The mod cannot read SQLite. *Recommendation:* the app writes a small summary text file next to `connectors.json` (0600, a few KiB, enums and counts only), rewritten at most once a minute, and the mod reads it at decision points as it reads `connectors.json` today. Open until the owner decides.
24. **Slack mentions through an idle Socket Mode connection.** Queued jobs suit polling (presence, profiles), but mentions and DMs arrive as pushed events. *Options:* keep one idle `serve` connection for Slack beside the job queue, or poll for mentions in a job and accept the delay. *Recommendation:* let chunk 0 measure the idle connection's CPU, wake-ups and battery cost, then decide. Unconfirmed.
25. **Thinning windows.** *Recommendation:* raw facts stay as rows for 30 days, then fold into per-day rows kept for a year, then drop. The chronicle and world things are never thinned.
