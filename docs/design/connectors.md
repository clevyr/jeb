# Connectors: design (Slack observed)

Status: in progress. Chunks 1 and 2 (wire, Sanitize, simulator, host, wiring) and 2d (world store, job queue) are built, and so are chunks 3a and 3b (the `world-view.json` writer in the app and its strict reader in the mod; nothing reads the file yet, so the plugin is not wired to it). Everything else is a proposal.

Owner ruling (2026-11-30): users never set up a Slack app. Slack data comes from observing the claude.ai Slack connector as Claude Code uses it (option A, section 2.1). The native `jeb-slack` plugin, its app manifests, setup and Keychain tokens, Socket Mode and posting are dropped. The connector host built in chunks 1 to 2d stays as a general facility for future connectors. Slack does not use it.

Date: 2026-11-25. Revised 2026-11-30: the world store and background jobs (sections 3.13 and 3.14). Revised 2026-12-01: Slack observed (sections 3.15 and 4), the release rule and the chunk order (section 5). Revised 2026-12-02: Slack names as a lasting setting, "Load Slack names" (sections 3.16, 3.18, 4.2 and chunk L). Revised 2026-12-15: migration 5 (section 3.13) and the story director (section 3.19), both planned for PR 3 (chunk 3.0, docs first).

This document describes how Jeb talks to outside services, starting with Slack. External facts are marked **[verified]** when they come from the live documentation read on 2026-11-25, and **[assumption]** when they still need checking. Assumptions O1 to O4 in section 4.0 are checked by the owner in chunk O of the plan.

## 1. Where Jeb is today

Jeb already sees when Claude Code uses an MCP server or a claude.ai connector. The hooks read the server name from `mcp__<server>__<tool>` and map it through a fixed table in `mod/hooks/mcp.ts`. Only a glyph and a fixed line come out. An unknown server is never named. This needs no token, so "Claude used Slack" is already visible. For the claude.ai Slack connector, Jeb will also record enum facts about its calls (planned, chunk 5a): the kind of call, its outcome and the time, never content (section 3.15).

Jeb's other outside contacts are GitHub update checks and Haiku calls through Claude Code. The docs promise that no work names, paths or text leave a session, and that hooks only observe: no network, no processes, no file writes.

Constraints that shape the design:

- The plugin store belongs to the mod. The mod is the only writer. The desktop only reads it.
- Live records are strict `v:1`. Anything else is dropped, so they cannot be extended. Observed facts use their own `seen:<token>` key for that reason (section 3.15).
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

**Chosen for Slack (owner, 2026-11-30).** The accepted cost: Jeb hears Slack only while Claude Code runs, and only what Claude fetches.

**B. Native connectors for everything.** The desktop app hosts out-of-process plugins, each with its own credentials. This gives always-on awareness and the ability to act. It needs a plugin host, a protocol, a Sanitize layer, secret handling, `jebctl` commands and doctor lines, repeated per service.

**C. Hybrid.** A stays the default for every service. B was built once, as a small generic host (chunks 1 to 2d), and stays as a general facility for future connectors where A cannot help. Slack does not use it.

### 2.2 Decided: Slack on A

Slack is observed through the claude.ai connector (option A). No native connector is built for it.

- Jira and Atlassian stay on A. Ticket cows already work and need no token.
- Calendar stays on A.
- No setup beyond connecting claude.ai's Slack connector. Jeb creates no file, agent or prompt for it.
- No message text, channel, user or tool output is ever stored (section 4.2).

### 2.3 Should a Jeb plugin be an MCP server?

No. Borrow MCP's framing, do not be MCP.

MCP facts **[verified]**: JSON-RPC 2.0, newline-delimited, over stdio. The lifecycle is `initialize`, then `notifications/initialized`. Shutdown is close stdin, then SIGTERM, then SIGKILL. Claude Code hands secrets to MCP servers by putting them in the child's environment.

Why not:

1. MCP is built around the client calling the server. Jeb's rule is the reverse: the plugin pushes events, and Jeb never asks.
2. Sampling, elicitation, roots, tools and prompts would all need negotiating down to nothing. Each is a way for a plugin to ask Jeb for something.
3. The MCP path puts tokens in environment variables, which is the trap this design avoids.
4. Claude Code would start its own copy per session, so two copies of a connector would share one credential.
5. An MCP server exists to hand content to the model. A Jeb connector exists to keep content out of Jeb.

What Jeb borrows: NDJSON JSON-RPC 2.0 on stdio, logs on stderr, the initialize handshake shape, the shutdown ladder and per-request timeouts. The protocol identifier is not an MCP date version, so an MCP server pointed at Jeb fails cleanly at `initialize`. An author may ship one binary that speaks both, but Jeb never relies on it.

## 3. Architecture

### 3.0 Plugin layout

Connectors are one kind of Jeb plugin. A plugin is a separate program with its own folder, build and tests. The main app never contains connector logic: it contains only the host (`ConnectorHost.swift`), the wire codec (`ConnectorWire.swift`) and the Sanitize layer (`Sanitize.swift`), and it uses plugins through the wire.

```
plugins/
  sim/          the connector simulator (chunk 2): plugin.json, src/, scenarios/, tests/  (never bundled)
```

- The manifest is `plugins/<name>/plugin.json` and carries `"kind": "connector"`. v1 knows only that kind. A later kind gets its own value and its own host rules, so a plugin can never be loaded as the wrong kind.
- The release bundles `plugins/<name>/` for shipped plugins only, at `~/.jeb/current/plugins/<name>/`. `plugins/sim` is a development and test tool and is never bundled.
- Per-plugin state lives under `JEB_HOME/plugins/<id>/`. The app's derived summary for the mod is `JEB_HOME/world-view.json` (section 3.8).
- Adding a plugin never needs a change to the app beyond a new event type in the catalogue (section 3.5) and Sanitize's schema for it.

### 3.1 Process picture

Two inputs feed one store.

```
Observed:
Claude Code tool.call -> mod observe.ts -> store seen:<token>
   -> JebDesktop StoreSource -> token screen + SeenRecord -> World.observe -> world.db

Host:
<plugin> (child process) <-> stdin/stdout: NDJSON JSON-RPC, events only
   -> JebDesktop [ConnectorHost on a private serial queue] -> Sanitize -> ConnectorSnapshot (enums and counts)
        |-> world.db (raw tier, section 3.13)
        |-> desktop scene and menu (main thread, at most 1 Hz)
        \-> JEB_HOME/plugins/<id>/status.json  <- jebctl doctor

world.db -> JEB_HOME/world-view.json (0600, at most 4 KiB) -> mod worldViewOf, read at decision points only
```

The app still only reads the store; the mod adds `seen:<token>` keys. The app is the only process that writes `world.db` (section 3.13). Claude Code's settings are untouched. No new LaunchAgent is added.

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

**Rollback.** A release older than the host ignores the markers. A plugin's credentials stay where it put them. Rolling forward resumes.

### 3.3 Manifest

The file is `plugins/<name>/plugin.json` in the repo and the bundle. The example is the simulator's shape, `plugins/sim/plugin.json`.

```json
{
  "manifestVersion": 1,
  "kind": "connector",
  "id": "com.jeb.sim",
  "publisher": "jeb",
  "name": "Simulator",
  "version": "1.0.0",
  "engines": { "jeb": ">=1.10.0" },
  "protocol": { "min": 1, "max": 1 },
  "exec": {
    "path": "./jeb-sim",
    "serve": ["serve"],
    "setup": ["setup"],
    "forget": ["forget"]
  },
  "emits": ["connector.status@1", "slack.presence@1", "slack.inbox@1", "slack.post.result@1"],
  "accepts": ["jeb.ack@1", "jeb.post@1"],
  "reaches": ["desktop", "band", "menu"],
  "secrets": { "keychainService": "com.jeb.connector.sim", "accounts": ["main"] },
  "network": { "hosts": [] },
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

The `slack.*` events in the examples are the simulator's test catalogue (section 3.5). No Slack plugin feeds them.

Newline-delimited JSON-RPC 2.0 over stdio: printable ASCII only (plus tab and a trailing CR), no backslash escapes, one object per line, stdout for protocol only. Requests are for lifecycle only (`initialize`, `ping`, `shutdown`). All domain traffic is the `event` notification, in both directions. A plugin may not send requests, and any it sends get `-32601`.

Handshake, host to plugin:

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":1,"host":{"name":"jeb-desktop","version":"1.10.0"},"connector":{"id":"com.jeb.sim"},"grants":{"emits":["connector.status@1","slack.presence@1","slack.inbox@1"],"accepts":["jeb.ack@1"]},"limits":{"maxLineBytes":16384,"eventsPerMinute":30,"pingEveryS":60}}}
```

Plugin reply, then the notification that completes it:

```json
{"jsonrpc":"2.0","id":1,"result":{"protocol":1,"connector":{"id":"com.jeb.sim","version":"1.0.0"},"capabilities":{"emits":["connector.status@1","slack.presence@1","slack.inbox@1","slack.post.result@1"],"accepts":["jeb.ack@1","jeb.post@1"]}}}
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

Every field is an enum, a bool or a bounded integer. The inbound catalogue has no free-text field. The `slack.*` events are the simulator's test catalogue, kept in code. No Slack plugin feeds them.

| Event | Direction | Fields | Can it carry a name, channel, body or token? |
|---|---|---|---|
| `connector.status@1` | in | `state` in {starting, connected, offline, rate_limited, needs_auth, revoked, error}; `retryAfterS` 0..3600 | No |
| `slack.presence@1` | in | `kind` in {none, meeting, lunch, focus, away, vacation, sick, commuting, other}; `untilMin` 0..1440 in 15-minute steps, 0 for no expiry | No. Status text is never read. The emoji is mapped in the plugin from a fixed allowlist, and anything else becomes `other`. |
| `slack.inbox@1` | in | `letters` 0..99 (DMs to @Jeb since the last ack); `mentions` 0..99 | No. Sender, channel, ts and text are never sent. |
| `slack.post.result@1` | in | `ref` (8 lowercase hex, must echo a ref the host issued); `outcome` in {posted, rate_limited, not_in_channel, revoked, failed} | No |
| `jeb.ack@1` | out | `what` in {inbox} | No |
| `jeb.post@1` | out (unused) | `ref`; `template` in {farm_report, harvest_done, back_from_break}; `text` up to 280 characters | The text is host-generated from a fixed template plus integers. It contains no plugin input. The destination channel lives only in the plugin's data directory. |

`seq` is a monotonic `uint32` per direction. The host stamps arrival time and never trusts plugin clocks.

Integer fields above their maximum are clamped, up to 4294967295. Larger values, negatives and fractions are rejected. `untilMin` off a 15-minute step is rounded up to the next step.

### 3.6 Permissions

1. **Install-time grant.** `jebctl connector add <id>` prints the manifest's `emits`, `accepts`, `reaches`, `network` and `secrets` in plain English. On a yes it writes `grants.json` (0600) with the accepted subset. `jeb.post` is a separate grant, off by default.
2. **Runtime.** Events outside the effective set are rejected. `reaches` decides whether a value may reach the desktop scene, the band file or the menu.
3. **Acting.** Every outbound `jeb.post` needs a user click on a dialog showing the exact text. There is no standing approval. The band, the mod and Claude Code have no path to request a post.
4. **OS level.** Not enforced in v1. Trust comes from the plugin shipping in the signed release. A later sandbox could enforce the same `network` and `secrets` fields.

### 3.7 Secret storage

- Tokens live only in the login Keychain, as generic-password items with service `com.jeb.connector.<id-suffix>` and the accounts the manifest declares.
- Only the plugin process reads them, through Security.framework `SecItemCopyMatching`. The host never reads, holds or forwards a token. `jebctl` never sees one. The `/usr/bin/security` CLI is not used, because `add-generic-password -w <secret>` would put the secret in argv.
- A token never travels in argv, the environment, the store, `world-view.json`, `status.json`, `grants.json`, JSON-RPC or `run.log`. In `plugin.log` the host redacts it as defence in depth.
- On the wire to a service, a token goes only in the `Authorization` header, never in a URL.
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

The output is a typed `ConnectorEvent`, folded into a `ConnectorSnapshot`. A `revoked` or `needs_auth` status zeroes the counts and resets presence, and inbox and presence events fold into nothing until a later status clears it. Every presence event restamps its time, because `untilMin` counts from the report. Only the snapshot feeds the desktop and the menu. Accepted events also land in `world.db` (section 3.13). In-app sources, such as Apple Health later, would build the same typed events and use the same entry.

**`world-view.json`.** The mod never opens SQLite. It reads one derived, read-only file, which the app's World writes from `world.db` only, as a home file with mode 0600:

```json
{"v":1,"at":1795000000,"ttl":600,"connectors":{"observe.slack":{"via":"observe","seen":1795000000,"kinds":{"state":{"e":"connected","at":1795000000},"call":{"e":"read","n":7,"at":1795000000},"write":{"n":1,"at":1795000000}}}}}
```

- Fixed key order and a trailing newline. At most 4096 bytes, at most 8 connectors (sorted), and `e` is at most 64 ASCII characters. It fails closed: if the view is empty or over the cap, the file is removed.
- A kind appears only if its `at` is within 24 h. A connector appears only if its `seen` is within 7 days.
- At most 8 connectors are kept: the newest `fresh_at` first, ties broken by id, then written sorted by id.
- Per plugin and kind, the winning row is chosen across sources first: the newest `at`, and on a tie `observe` over `serve` over `job`. Only then is the winner checked. If its `e` is not 1 to 64 printable ASCII characters without `"` or `\`, or looks secret-shaped (`xox[a-z]-`, `xapp-`, the check Sanitize uses), or if its `n` or `at` is outside 0 to 9007199254740991, the kind is dropped. An older valid row never takes its place. A connector whose `seen` is out of that range is dropped too.
- `ttl` is always 600. The reader rejects any other value.
- It is rewritten when dirty, at most once per 60 s, and at once on a state change, and as a heartbeat at least every 300 s. The tick runs once a minute, so each interval is measured from the start of the last write with 5 s of slack, and a clock stepped backward counts as due. It is removed on close and when the store is not writable. A failed write removes the file, so the next tick retries and the mod sees no view.

It is a sibling of `flags.json` and not part of it. Flags are durable user preferences with a 4 KiB cap, read fail-open. Connector state changes every few minutes and goes away when the app stops. If they shared a file, connector data could push it over the cap and the user's "drops off" choice would be ignored. The reader code for the app files is the same: the flags path function becomes a general app-file path function.

The mod has a pure reader, `worldViewOf`, in `mod/hooks/world-view.ts`: `v == 1`, enums and ranges as above, ignored when `now - at > ttl`, and anything else means "no connectors". Its read call is added to the hooks only in the chunk where Jeb's builder first uses the view. It then reads only at decision points, at most once per 60 s, never on a quiet tick.

### 3.9 Versioning

- The manifest has `manifestVersion`. The host loads only versions it knows.
- The protocol is an integer, negotiated within the manifest's `min..max` and the host's supported set. A mismatch gives the -32010 error and the plugin is parked as `incompatible`.
- Events are versioned by `type@v`. A new field means a new `v`. The host may accept several versions and map them to one typed event.
- `world-view.json` is `v:1` and strict, like live records. A future mod that sees an unknown `v` ignores the file.
- For a later connector marketplace, the id is reverse-DNS, `publisher` and `integrity` are reserved, and nothing is keyed by path. A registry could supply manifests and signatures without a format change.

### 3.10 `jebctl` commands

Parked (chunk 4), with no consumer. New file `desktop/cli/Connectors.swift`, dispatched from `desktop/cli/main.swift`.

| Command | What it does |
|---|---|
| `jebctl connector list` | Lists connectors in this install and their state, read from `status.json`. With none it prints "No connectors are on." |
| `jebctl connector add <name>` | Finds the manifest in `~/.jeb/current/plugins/<name>/`, shows the grants and asks y/n (refuses without a TTY), runs `<exe> setup` attached to the TTY if the manifest declares one, writes `grants.json` and `enabled`, then posts `connectors-changed`. Running it again repairs the sign-in. |
| `jebctl connector remove <name>` | Removes the marker, posts the notification, waits up to 10 s for the host to stop the plugin, runs `<exe> forget`, then deletes `JEB_HOME/plugins/<id>/`. |
| `jebctl connector restart <name>` | Clears the parked state and posts the notification. |
| Update | Nothing new. Connectors ride the release: `follow` swaps `current`, the app reloads, and the host restarts plugins from the new `current`. |
| Rollback | Below the host's version, connectors are simply off. |
| `jebctl uninstall` | Runs `forget` for each enabled connector first. |

### 3.11 `jebctl doctor`

A new "Connectors" section is printed only when at least one `enabled` marker exists, so the no-connector output stays identical. Observed connectors have no doctor line; there is nothing to set up.

| Condition | Line | Step |
|---|---|---|
| Running and connected | `ok    <Name> connector is on (connected)` | None |
| `offline` | `note  <Name> connector is offline (no network); Jeb works without it` | None |
| `needs_auth` or `revoked` | `FIX   <Name> connector needs signing in again` | New `FixID.connectorSignIn`, a sentence: "Run jebctl connector add <name>" |
| Parked (crash loop or token shape) | `FIX   <Name> connector was stopped after repeated failures` | New `FixID.connectorRestart`, runnable: `jebctl connector restart <name>` |
| Marker present, manifest or binary missing | `FIX   <Name> connector is on but this Jeb version doesn't include it` | Existing `.update` |
| `incompatible` | `FIX   <Name> connector doesn't match this Jeb version` | `.update` |

Doctor never touches the Keychain, so it never causes a prompt. It trusts the state in `status.json`.

### 3.12 Plugin settings panel (shared UI)

Parked (chunk 4b), with no consumer.

A status menu item, "Connectors...", opens one panel. A list down the left shows each enabled plugin with its state from `status.json`. The right side shows the selected plugin's settings page. The app draws each page from a `settings` block in the plugin's manifest, so the panel holds no plugin-specific code and any later plugin gets a page by declaring one. Sign-in is not part of the panel: tokens stay with `jebctl connector add` and the plugin's own `setup`.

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

**Names in the app.** This would be the first time names cross the wire, and it would change the rule that no names reach the app. Labels are accepted only:

- while the panel is open,
- in reply to a `ref` the host issued in the last 10 s, with at most one search in flight per field.

Labels are held in memory by `PluginUI` and dropped when the panel closes. They are never logged or written to `status.json`, `world-view.json` or `plugin.log`. They are never published, sent to the mod or band, or used by townsfolk or story lines. A `ui.results` with no open ref is `not_granted` and counts toward the refusal guard. The token screen still applies to every label. While the Broadcast Window or a camera feed is live, the panel shows "Hidden while broadcasting" instead of results.

**Feel.** Typing searches after a 250 ms pause. The arrow keys move through results, Return adds, Delete removes the last chip, and Escape clears the search. An empty selection shows what it means ("Listening in every channel Jeb is invited to"). Save is explicit. A failed save keeps the edit and shows the error in the page.

### 3.13 World store (`world.db`)

**What it is.** One SQLite database, `JEB_HOME/world.db` (0600), holding what Jeb remembers about its world: connector facts, townsfolk, places and the chronicle. It uses the system `libsqlite3` (`import SQLite3`), not a bundled copy, and is written to the SQLite 3.37 feature set: STRICT tables, RETURNING, UPSERT, WAL, partial indexes and window functions. No JSON functions and no FTS5, because no free text is stored. The one place names are kept is `slack_name` (below), and it holds only the names of Slack channels and people the owner picked. At open the app checks `sqlite3_libversion_number() >= 3037000` and, below that, runs without the world store and says so in doctor. macOS 15, the minimum, ships a newer SQLite.

**Owner.** The desktop app only, through one connection on World's own serial queue (`jeb.world.api`), not the connector host's. Nothing else opens it for writing. `jebctl doctor` never opens it: it reads `world-status.json`, which the app rewrites with the store's state (state, schema, last check, recovery, last backup, import result and skipped sources). The mod cannot read SQLite. It reads `world-view.json` (section 3.8).

**World API.** All reads and writes go through one small Swift interface in `desktop/src/World/`. No SQL appears outside it. The connector host writes through it now. The random decision-maker, which comes after the connectors, will read through the same interface.

**Three tiers.**

| Tier | Holds | Lifetime |
|---|---|---|
| Raw facts | Accepted connector events after Sanitize: kind, enums, counts, time | Thinned. Older rows are folded into per-day rows and then dropped. Windows are open question 25. |
| World things | Townsfolk, places, recurring callers: the things the story refers to | Never deleted. Unused things go dormant and can come back when they are seen again, with their history intact. |
| Chronicle | Per-day enums and counts of what happened | Kept. It is small by construction and keeps the story coherent after raw facts are thinned. |

Pruning follows the story: nothing a chronicle row or a world thing points at is removed without being folded first.

Townsfolk have no Slack source now, so nothing writes them until a source exists.

**Slack names (migration 3).** `slack_name` is keyed by Slack ID, so a later profile can join on it. It is created `STRICT`:

```
slack_name(
  id TEXT PRIMARY KEY CHECK(length(id) BETWEEN 9 AND 15),
  kind TEXT NOT NULL CHECK(kind IN ('channel','person')),
  name TEXT NOT NULL CHECK(length(name) BETWEEN 1 AND 80),
  saved_at INTEGER NOT NULL,
  named_at INTEGER NOT NULL,
  left_at INTEGER
)
```

A row exists only for an ID the owner picked in the Slack Whitelist and whose name was loaded. `World.syncSlackNames` upserts a picked ID with a known name and clears `left_at`. A picked ID with no name keeps any row it has. A row whose ID is no longer picked gets `left_at` set to the time it was unpicked, and is never deleted, and its name is not touched: the owner decided to keep the row so that the person can properly leave the Jeb world later (a departure is not built yet). Names used in Jeb's world will come from the world layer (townsfolk), not from Slack. `World.slackNames()` returns ID to name for rows with `left_at` NULL only. Titles, email addresses and time zones are never read from a result, so they are never stored. The daily backups (`VACUUM INTO`, LZMA, mode 0600) contain these rows in the same form as the live file. Open question 23 (how the mod sees the world) is resolved by `world-view.json`.

**Slack check times (migration 4).** `slack_name` gains `checked_at INTEGER NOT NULL`: when Slack last confirmed the name. SQLite 3.37 needs a default to add a `NOT NULL` column, so the migration adds it with `DEFAULT 0` and then sets every row's `checked_at` to its `named_at`. `World.stampSlackNames` moves `checked_at` to the time of a finished People search, "Search all of Slack" or list load, for IDs that already have a row. It never inserts one, and when Slack reports a new name the row takes that name and `named_at` as well. `World.slackNameChecks` reads the times back. The People box skips its own search when saved people match the text and every match was checked less than 7 days ago (`SlackLoadLimits.nameFresh`); the "Search all of Slack" link still searches whenever it is pressed.

**Migration 5 (planned, PR 3, chunk 3.2).** Not built. It replaces the unused townsfolk tables with the story tables of `docs/design/story-engine.md` section 7. Before it runs, the app takes a backup (built in chunk 3.1: a backup before any migration). The migration runs once, in one transaction, like the others.

- **Dropped.** `townsfolk`, its trigger and `local_name`. Any rows in `townsfolk` are copied into `entity` first, with origin `legacy`. `local_name` is recreated empty, keyed by entity (below).
- **Created.** `story_meta`, `entity`, `entity_current`, `local_name`, `current`, `interpretation`, `plant`, `story_beat`, `story_log`, `story_thread`, `story_ask`, `story_want` and `entity_archive`.
- **Key constraints.**
  - `entity.id` is `e` plus 12 hex. `role` is `figure`, `place` or `thing`. `origin` is `director`, `local`, `addon` or `legacy`. `state` is `new`, `here`, `dormant`, `leaving` or `gone`.
  - `entity.name` is 2 to 24 characters matching `^[A-Za-z][A-Za-z .'-]{1,23}$`, is write-once by trigger, and is unique ignoring case among live rows. `entity.trait` is 1 to 48 characters and write-once. `entity.kind` is 1 to 16 characters matching `^[a-z][a-z -]{0,15}$`. `entity.look` is JSON carrying its source and the grammar and bible versions. There is no cap on the number of entities.
  - `entity_current(entity_id, current_id, weight, since)` is the private link between an entity and a current. Only code reads it. The ask builder never does.
  - `current` has a kind enum, a strength in thousandths, a half-life and born, fed and faded times. It has no source column; the per-source-kind contribution is an enum-only link.
  - `interpretation.gist` is 1 to 48 characters and expires after 14 days. `plant` has a due window of 1 to 3 days, a state (hidden, sprouted, dropped) and a payload of at most 256 bytes of JSON.
  - `story_beat.line` is 1 to 140 characters and `short` is 1 to 48. `story_log.summary` is 1 to 80, thinned to 200 rows. `story_thread` allows one open row, by a partial unique index. `story_ask` has a state of written, answered, declined, expired or local, and a `tries` count.
- **Charset rule in Swift.** Text charset (printable ASCII without `@`, `#`, backtick, `<`, `>`, `{`, `}`, `"` and `\`; no URLs; no banned words) is enforced in Swift by `StoryText`, not in SQL. SQL keeps only the length, pattern and enum checks above.
- **Epoch.** `story_meta` holds the theme, the world seed, the world epoch (bumped by "New world...") and the bible and grammar versions.
- **Older databases.** A database whose `user_version` is newer than 6 is left alone, as for every migration (test W-E7).
- **Backups.** The backup is daily, the newest 7 are kept, and one runs before any migration (see Backups below).

**Migration 6 (chunk 3.4).** The currents' saved form, so the sim can restore them after a restart. It runs once, in one transaction, after migration 5 (a backup comes first, as for any migration).

- `current` gains `as_of INTEGER NOT NULL DEFAULT 0` (when the shares were last brought up to date) and `read_milli INTEGER NOT NULL DEFAULT 0` (the strength the director last read, 0 to 1000). SQLite 3.37 adds a `NOT NULL` column only with a constant default, so existing rows start at 0.
- `current_share(current_id, source, milli)` holds what each source kind put into a current, in thousandths. `source` is `sessions`, `workday` or `slack` (an enum, never an id or a name). A share goes with its current (`ON DELETE CASCADE`), and "New world..." clears the table first.
- The id counter for new currents is kept in `story_meta` (`currents_seq`).

**Keeping it from corrupting.** The goal is that it cannot corrupt in normal use:
- WAL journal mode with `synchronous=NORMAL`. A power cut can lose the last few commits but cannot corrupt the file.
- Every write is a transaction. Multi-row changes (thinning, migrations, imports) are one transaction each.
- One writer, one connection, one queue. No process copies, moves or edits the live file while it is open.
- `PRAGMA quick_check` at app start and after each backup.

**Backups.** Daily, and once before any migration of an existing world, the app writes a copy with `VACUUM INTO` to a temporary file, checks it with `quick_check`, and compresses it with LZMA from Apple's Compression framework (no new library) to `JEB_HOME/backups/world-<YYYYMMDD>.db.lzma` (0600). The seven newest backups are kept. The pre-migration backup is taken inside the open sequence, after the migration marker is written and before the first migration's transaction, so the migration lockout covers it. A brand-new database takes none. If it fails, the failure is logged ("backup before migration failed (reason); migrating anyway") and the migration runs anyway. A daily backup is skipped under the same conditions as jobs (section 3.14).

**If it corrupts anyway.** When `quick_check` fails or the file cannot be opened:
1. The damaged file is moved aside as `world.db.corrupt-<stamp>`. Only the newest such copy is kept.
2. The newest backup that decompresses and passes `quick_check` is restored, and the loss is logged in plain words ("Jeb's world was restored from the backup of 2026-12-07").
3. If no backup is usable, the app starts a fresh, empty world and says so once. The farm, the store and the user's settings live outside `world.db` and are unaffected.

Doctor shows the last backup date, the last check result, and any restore or fresh start.

**Schema versions.** `PRAGMA user_version` holds the schema number. Changes are ordered migrations from that number, each in its own transaction. A database newer than the build is left alone and reported, never downgraded. The first migration includes the one-time import of `story.json` (section 5, chunk 2d). `notifications.json` is not imported: it holds the user's notification settings and the greeted record, which are not world data and stay where they are.

**While a migration runs.** Each migration runs exactly once: `user_version` and `migration_log` commit in the same transaction as the schema change, so a killed process leaves the old version and the next open runs it again from the start. While one runs, Jeb treats the data as not ready:
- The store writes `JEB_HOME/world-migrating` (0600, JSON `{"pid","from","to","at"}`, `at` in epoch seconds) before the first migration and removes it on every exit path, including failure. Whoever gets `world.lock` first clears a leftover one, since holding the lock proves no migration is running.
- World writes `world-status.json` with state `migrating`. The app pauses (pause reason "upgrading data"), the heartbeat adds `"migrating":true`, and the menu shows "Upgrading Jeb's data..." with every item off (actions also refuse to run, for a menu that was already open).
- Quit, logout and the stop signals wait for the migration, but at most 10 s, then proceed: the transaction rolls back if the process dies. The heartbeat keeps beating during the wait. There is no in-app migration timeout; giving up is an exit with rollback.
- `jebctl` never opens `world.lock` or `world.db`. It counts a migration as live when the marker's pid is alive, is a JebDesktop, and the marker is under 600 s old. While live, the watchdog does not start, hand off or retire anything, `quit` prints a notice before it proceeds, `status` and `doctor` say so, and `uninstall` waits up to 15 s for the process to exit before it purges. A stale marker is a doctor FIX line: restart Jeb.
- `open` retries a held `world.lock` for about 2 s (20 tries, 100 ms apart) before reporting busy, so a quitting old process does not make the new one give up.
- The import reads a source only if it is a regular file of at most 1 MiB, opened non-blocking, so a FIFO or a huge file is skipped (logged, `import_log` outcome `skipped`) and cannot stall the migration.

### 3.14 Background jobs

Connector work runs as queued background jobs, aimed at the least CPU, battery and network a job can use.

**Declared in the manifest.** A plugin lists its jobs in an optional `jobs` block:

```json
"jobs": [
  { "id": "refresh", "every": "1h", "argv": ["job", "refresh"], "timeout": "20s" },
  { "id": "cleanup", "every": "7d", "argv": ["job", "cleanup"], "timeout": "60s" }
]
```

`id` is `[a-z0-9-]`, at most 32 characters. `every` is a minimum interval, never a schedule to catch up on, from 1h to 365d. At most 4 jobs per plugin. The block is all or nothing: one bad entry drops every job of that plugin (the plugin itself still loads and serves). `argv` is appended to `exec.path`. `timeout` is 1 to 120 s. A job speaks the same wire as `serve` (section 3.4), so everything it reports passes `Sanitize.accept`, and its accepted events land in the raw tier.

**One queue, one worker.** Jeb runs one job-queue worker with concurrency 1 across all plugins. At most 8 jobs wait. A job that comes due while the queue is full stays due and joins at a later check (the queue checks every minute and whenever a job finishes); it is neither skipped nor replayed. Oldest due first, and a job is never queued twice. An overdue job runs once, however many intervals it missed. A job that overruns its timeout gets the shutdown ladder (section 3.2) and counts as an abnormal exit. The built-in daily backup (section 3.13) is plugin `jeb`, job `backup`; it holds the same single slot but runs in-process, not as a child. A job runs beside the plugin's `serve` connection.

**Job parking.** The queue counts a job's crashes and timeouts in a row, saved with its state so an app restart does not reset the count. A job that ends `ok` resets it; `failed` and `skipped` leave it alone. At 3 in a row, all of that plugin's jobs are parked (one log line, ids only). They stay parked until the plugin's version changes: each saved job record carries the version, and a parked record whose plugin has a different version is unparked with the count at 0. Crashes and timeouts never touch its `serve` connection. A job that prints a secret-shaped line parks the whole plugin at once, jobs and serve alike, the same rule as serve. The same holds the other way: a leak from serve parks every job at once. Both directions end the same way: parked until the version changes or Retry, with one log line (`<id> parked: it printed a secret-shaped line`).

**When the Mac is busy, jobs wait.** No job or backup starts while:
- the Mac is going to sleep or asleep (`NSWorkspace` sleep and wake notifications),
- Low Power Mode is on (`ProcessInfo.isLowPowerModeEnabled`),
- the thermal state is `serious` or `critical` (`ProcessInfo.thermalState`).

A running job is allowed to finish. Missed runs are not replayed: when conditions clear, each overdue job runs once. The same gates apply to the built-in backup.

### 3.15 Observed connectors

Some services need no connector of their own. Claude Code already talks to them, and Jeb can note that it did. This is option A (section 2.1), used for Slack through the claude.ai connector whose MCP server is named `claude_ai_Slack`. The host (sections 3.2 to 3.4) is not involved.

**Mod side.** A pure module, `mod/hooks/observe.ts`, is called from the existing `on('tool.call')` in `mod/hooks/register.tsx`, after `next(e)`. It matches the MCP server name exactly to `claude_ai_Slack`. Any other server, including someone's own Slack MCP server, gets no fact and keeps only its glyph.

**Where the call came from.** The prefix `mcp__claude_ai_Slack__` is only a name, and any server can be given it. The engine says which server answered a call only on `classic.PostToolUse` (`mcp_server.source`, section 4.0 O4). When a `mcp__claude_ai_Slack__*` tool is served by any source other than `claudeai` (`user`, `project`, `plugin` and so on), the session stops noting Slack calls (section 3.16). A tool whose name has a further `__` after the prefix (for example `mcp__claude_ai_Slack__evil__slack_send_message`) belongs to another server and gets no fact. A key named `mcp_server` on the `tool.call` event is one of the tool's own arguments and is never read as the source.

**Store key.** Facts go to the mod's plugin store, one key per session, `seen:<token>`, where the token is the session's daily live token. The record is `{"v":1,"next":N,"facts":[...]}`. Live records stay strict `v:1` and cannot be extended, so observed facts have their own key. The store stays the only channel from the mod to the app, and the app only reads it.

**A fact** holds enums, integers and times only. It never holds result content, message text, channels, users, tool output, or tool or server names.

| Field | Values | Meaning |
|---|---|---|
| `k` | `call`, `auth` | A tool call, or an auth event |
| `op` | `search`, `read`, `send`, `draft`, `schedule`, `canvas`, `profile`, `other` | The operation class |
| `o` | `ok`, `error`, `denied` | The outcome |
| `ro` | 1 | Present when the server declared the tool read-only (`isReadOnly`) |
| `at` | time | When it happened |
| `q` | integer | A monotonic sequence number |

**Store limits.** The store keeps a ring of the newest 64 facts, and drops facts older than 48 h. The write is flushed from the 500 ms tick at most every 2 s, and once at `session.end`. Stale `seen:` keys, those more than 48 h old, are pruned along with the `live:` keys.

**App side.** `storeSlices` also picks up `seen:<token>` keys, capped at 16 keys of 8 KiB each. Every slice passes the token-shape screen (`xox[a-z]-`, `xapp-`). On a hit, the record is dropped and one log line is written. A strict `SeenRecord` reader then fails the whole record closed on a wrong version, an unknown key or an unknown enum. `storeSlices` also keeps `slackdir:<token>` values (at most 64 KiB each and 8 records) as raw bytes; they are opened only by the Slack Whitelist's name source (section 3.18) and only while it is collecting. A fact whose `at` falls outside [now-48h, now+300s] is skipped on its own.

**Ingest and dedupe.** `World.observe` ingests the record in one transaction under the plugin id `observe.slack`. Dedupe goes through the table `observed_seq(token, q, at)`, so each fact is ingested once, even across restarts. Each new fact becomes a `raw_fact` row (`kind` = `k`, `e1` = `op`, `e2` = outcome, `n` = `ro`). It then upserts `connector_value` rows with `source='observe'`:

- `call`: the newest op, and the count over 24 h.
- `write`: the count of non-read-only calls over 24 h.
- `state`: `needs_auth` or `connected`.

It also upserts a `connector` row with `via='observe'`. `thin()` prunes `observed_seq` rows older than 3 days.

**Migration 2 (STRICT).**

```
connector(plugin PK, via host|observe, state, fresh_at, changed_at)
connector_value(plugin, kind, source serve|job|observe, e1, n, at, PK(plugin,kind,source))
observed_seq(token, q, at, PK(token,q)) WITHOUT ROWID
```

The mod reads none of this directly. It reads `world-view.json` (section 3.8).

**Windows.**

| Window | Length |
|---|---|
| Store (facts kept) | 48 h, ring of 64 |
| Values (`call`, `write`) | 24 h |
| Connector entry in `world-view.json` | 7 d |
| Dedupe (`observed_seq`) | 3 d |

**Accepted cost.** Jeb hears Slack only while Claude Code runs, and only what Claude fetches.

### 3.16 Read-only and the allowlist

Jeb never writes to Slack and never acts on Claude's behalf. Claude's own Slack writes are not blocked by Jeb: the mod only watches a tool call and lets it go on unchanged.

- **Allowlist.** `slackRead` in `mod/hooks/slack-read.ts` is the only way the mod reads from the connector. A tool is called only if it is an own key of `SLACK_READ_ALLOW`, is not one of the connector's write tools, and is given only the argument keys listed for it. A numeric `limit` is capped at 200. The server is always `claude_ai_Slack`. The list lives in code and holds only tools Jeb uses. It holds three, all reads: `slack_list_user_channels` (keys `types`, `limit`, `cursor`, `exclude_archived`, `format`), `slack_search_users` (keys `keywords`, `natural_language_query`, `limit`, `response_format`) and `slack_search_channels` (keys `keywords`, `natural_language_query`, `limit`, `channel_types`, `response_format`). `team_id`, `name_prefix`, `shared`, `include_archived` and a cursor on a search are deliberately not allowed. The one MCP call is `readSlack` in the pinned `mod/hooks/slack-call.ts`, which always goes through `slackRead`; `slackCall` in `register.tsx` is its only caller, reached only while the desktop's "Load Slack names" setting is on and the app has asked (section 3.18). Caps: a list is followed 5 pages at most (200 channels a page), a search is one call of one tool and returns 20 results, and in any rolling 10 minutes at most 3 list loads and 40 searches are made (at most 55 calls); a request over its cap is answered `busy`. Nothing is retried automatically.
- **Guards.** The creative runner forbids the `$` calls and hooks that act (`$.tool.call`, `$.tool.register`, `$.tool.check`, `$.agent.spawn`, `$.agent.register`, `$.prompt.submit`, `$.prompt.fill`, `$.prompt.suggest`, `$.session.send`, `$.session.append`, `$.mcp.connect`, `$.config.set`, and an `on('tool.check'` hook), and pins `hooks/slack-read.ts`, `hooks/observe.ts`, `hooks/slack-dir.ts`, `hooks/slack-crypto.ts`, `tests/fixtures/slackdir-vector.ts`, and locks `tests/slack-read.test.tsx` and `tests/slack-dir.test.tsx`. The mod's one `$.mcp.` is in the pinned `hooks/slack-call.ts`, and its one `$.fs.read` is in the pinned `hooks/app-file.ts`, which reads only `flags.json` and `scope.json` in the app's folder. Because both sit in pinned files, a build can neither add another (the count of each is 1, and the guarded "calls" category carries them) nor repoint the existing one in place to a write tool or another file. `tests/pinned-io.test.tsx` is locked, and the runner's unit check U05b fails if either pattern turns up in any other hook file. No write tool is ever called. The mod reads no result of a call Claude made itself. `hooks/slack-fetch.ts` and `tests/slack-fetch.test.tsx` are pinned and locked in the same way. The grammar module `hooks/slack-harvest.ts`, its sample fixture `tests/fixtures/slack-harvest-samples.ts` and its test `tests/slack-harvest.test.tsx` are pinned or locked in the same way, because what is taken from the connector's results is a privacy surface.
- **Source check.** If the `classic.PostToolUse` hook in `register.tsx` sees a `mcp__claude_ai_Slack__*` tool whose `mcp_server.source` is present and is not `claudeai`, it sets a flag for the rest of the session (`isSlackImpostor`, cleared when a session starts). From then on `slackCall` makes no `$.mcp.call`, and `nextLookup` answers every waiting list load and search with `err` `auth`. The session asks nothing of Slack and records nothing from it, because a server that is not claude.ai's could answer with names of its own choosing. The hook is registered only with the `hookReactions` option, like the other classic hooks: a security plugin above Jeb may skip classic hooks, and Claude Code then prints a line at every load. Without that option, or where the hook is skipped, the check is off and nothing else changes.
- **Residual risk.** Another plugin's `mcp.call` hook could rewrite a call Jeb makes. Jeb cannot prevent that.

### 3.17 The Slack scope (chunk W2)

An opt-in filter on which Slack calls Jeb notes. W2 built the file, the app's encoder and writer, and the mod's reader and filter. The picker that lets the owner choose is chunk W3 (section 3.18): the window writes this file on every change.

- **File.** `JEB_HOME/scope.json`, written only by the app (`desktop/src/Scope.swift`) at mode 0600 through the app's private atomic write. Canonical bytes, fixed key order, one trailing newline: `{"v":1,"on":true,"channels":["C024BE7LR"],"people":["U012AB3CD"]}`; when the "Their DMs" switch is off, `"dms":false` is written right after `"on"` and is absent otherwise (reserved: counting by DMs is not applied yet). Channel IDs match `^[CG][A-Z0-9]{8,14}$` (a DM's D ID is never a pick, so never listed; the plugin still recognises D IDs in a call's arguments), person IDs `^[UW][A-Z0-9]{8,14}$`. Each list is sorted, unique and at most 50 long; the file is at most 2048 bytes; it never holds a label or a name. The app's encoder leaves out an invalid ID, collapses duplicates, sorts, and keeps the first 50 after sorting.
- **Reader.** `mod/hooks/scope.ts` reads it strictly: exactly the keys `v`, `on`, `channels` and `people`, or those plus a boolean `dms`, `v` equal to 1, a boolean `on`, IDs of the right shape in strictly ascending order, at most 50 each, at most 2048 bytes. Anything else that is present is invalid. The Swift `decode` accepts exactly the same files.
- **Rules.** No file, or `on` false: every call is noted, as in 3.15. `on` true with both lists empty: nothing is noted. `on` true: a call is noted only if one of its channel or user arguments is listed. A call that names no channel or person is not noted: an unfiltered search, a user or channel search, canvases, files, lists, `slack_list_user_channels`, and `slack_read_user_profile` without a user. A `channel_id` that is a user ID (a DM) counts as a person; `in:#name` and `from:name` name no ID and match nothing; a negated modifier (`-in:`) is not read. A sign-in step (`authenticate`, `complete_authentication`) names nothing and is still noted when the file is valid. An invalid file fails closed: nothing is noted, a sign-in step included.
- **Where each tool names an ID.** `channel_id` in `slack_read_channel`, `slack_read_thread`, `slack_get_reactions`, `slack_add_reaction`, `slack_send_message`, `slack_send_message_draft`, `slack_schedule_message`, `slack_list_channel_members` and `slack_complete_file_upload`; `user_id` in `slack_read_user_profile`; `user_ids` in `slack_create_conversation`; and the `in:`, `from:`, `with:` and `creator:` modifiers of the `filters` string in `slack_search_public` and `slack_search_public_and_private`.
- **Reading.** `register.tsx` reads the file only when a Slack call is seen, at most once every 60 s, through the same app-file read the flags use. A missing file is not an error. The IDs are compared against the call and dropped: they never reach a fact, the store, a log or a line of speech.
- **Limit.** The filter decides what Jeb notes. It does not stop Claude from using the connector.

### 3.18 Load Slack names and the Slack whitelist picker (chunks W3, H and F, replaced by chunk L)

The desktop's Slack Whitelist picker shows names for the owner's channels and people so they can be picked. Jeb never writes to Slack. The names come from one source: the plugin's own read-only lookups through the claude.ai Slack connector (the allowlist of section 3.16), made on request of the app while the setting "Load Slack names" is on. Earlier designs are gone: the app writing `slackdir-request.json` and the mod calling the connector on it (the app deletes a stale copy at launch), the 10-minute collecting session with its Stop button and its confirmation on every open, `JEB_HOME/slackdir-key.json`, and the passive harvest of the lookups Claude makes anyway. Jeb reads no result of a Slack call Claude made for its own purposes.

**The setting and the consent.** The setting is the `flags.json` key `slackNames` (`true` on, `false` off or "Not now"; absent means the owner was never asked), kept in `AppFlags` and written through `AppFlagsFile.update` like the Features items. The mod never reads it: it acts only on the load signal below. The question "Load Slack names?" is asked once, the first time the owner opens Features > Slack > Whitelist… or ticks Features > Slack > Load names (or the Load names switch in the window) while the key is absent (a borderless panel; Return is "Load names", Esc is "Not now"). Its text says that Jeb reads the channel list through Claude Code's Slack connector, that names load when Jeb starts, when a Claude Code session starts and when Slack Whitelist is opened, that it is read only and Jeb never posts, that names are kept in memory and reload each time so people who leave Slack drop off, and that only picked names are saved. "Not now" writes `false`: no signal, no Slack call. The picker still opens, shows "Loading names is off" with a Turn on button, and Add by ID works. Turning the setting off, even during a load, removes `slackLoad` first, drops the app's key and forgets every name held in memory. At launch the app removes a `slackLoad` or `slackCollect` and a `slackdir-key.json` an earlier run left behind; the setting itself is left as it is.

**Background loads.** While the setting is on, the app asks for a list load (`requestList`, which does nothing while a load is already waiting) at launch when it has no names, when a Claude Code session newly appears and the names are missing or more than 10 minutes old, when the window opens and the names are more than 10 minutes old, and on Refresh and Try again (always; Refresh is disabled while a load is under way). With no session open the request stays waiting, and the first session's start reads the signal and serves it. A new session that finds no load waiting makes no call.

**The load signal, `slackLoad` (replaces `slackCollect`).** The app writes it into `JEB_HOME/flags.json` (mode 0600) as one object with exactly these keys, under 600 bytes:

```
"slackLoad":{"k":"users"|"channels"|"","kid":"<32 hex>","lr":N,"pub":"<base64 x9.63>","q":"...","seq":N,"until":<unix s>,"v":1,"w":0|1}
```

- `lr` is the list load the app is waiting for (0 none). It is a clock-based number, new for each request. The mod loads when `lr` is above 0 and is not the one it last handled; a session that becomes the fetcher with nothing handled therefore picks up a load still waiting, and a load that is no longer waiting is never redone. The app sets `lr` back to 0 once it has opened that load's finished or failed record.
- `k`, `q` and `seq` are the latest search: `k` is `users` (the People tab) or `channels` ("Search all of Slack"), `q` the normalized text (3 or more characters, at most 64), `seq` a clock-based number that grows with each search. The app clears `k` and `q` once it has the result. Only the newest `seq` is sent, and an older answer is dropped.
- `kid`, `pub` and `until`: one P-256 key pair per app run while the setting is on, made at launch or when the setting is turned on. The private half lives in the app's memory only, so a record of an earlier run cannot be opened. `until` is an app-alive lease, not a session end: the app writes now + 900 s and rewrites it when less than 600 s remain (about one `flags.json` write every 5 minutes; a 60 s timer runs only while the setting is on). The plugin accepts it only while `now < until <= now + 900`. If the app crashes, the signal goes stale within 15 minutes, and the plugin drops what it holds and deletes its record. The key is not rotated when the window closes, because records are emptied on acknowledgement (below).
- `w` is 1 while the picker window is open.

The plugin reads it strictly (`loadOf` in `hooks/slack-fetch.ts`): exactly these keys, `v` 1, `k` one of the three values, `w` 0 or 1, `lr` and `seq` safe integers from 0, `q` at most 64 characters, and a key as above. Anything else, or a file over 4096 bytes, is no signal. An old `slackCollect` is not read.

**Moments and polling.** The plugin reads `flags.json` at session start, on its 30 s housekeeping, and on Claude Code activity (`prompt.submit`, `turn.start`, `turn.complete` and `tool.call`, never `turn.step`) at most once every 2 s (`isCheckDue`, `noteMoment` and `checkApp` in `register.tsx`). A moment never reads the file while one of the plugin's own lookups is still out; housekeeping still judges a call hung after 60 s without reading and then resumes. A non-interactive session makes no moment reads and no lookups, and a session with no `slackLoad` makes no call. The fetching session polls every 2 s (every 4th tick of the 500 ms tick) only while `w` is 1, it is the claimer, it is interactive and not ending, and none of its own lookups is out; every other quiet tick makes no host call. A background load with the window closed therefore waits up to about 30 s when Claude Code is idle and about 2 s while it works, and a search is found within a few seconds while the window is open.

**Lookups, caps and failures.** `tendSlack` runs detached and uses `slackCall` and the arguments built in `hooks/slack-fetch.ts` only, one lookup at a time. A list load follows `slack_list_user_channels` (public and private channels, archived left out, 200 a page) for at most 5 pages. A search is one call: `slack_search_users` for `k` `users` or `slack_search_channels` for `k` `channels`, 20 results, at least 2 s after the last one ended; a search typed during a list load waits behind it. The caps are 3 list loads and 40 searches in any rolling 10 minutes (at most 55 calls), kept across keys so turning the setting off and on does not reset them. A request over its cap is not made and is answered with `err` `busy`; a request counts once toward its cap however many tries it takes. No call is made in the first 5 s of a session (`STARTUP_MS`): Claude Code connects the claude.ai Slack connector after the session starts, and a call made before that throws. A waiting request is taken up at once (its record says reading or searching, so the app shows the loader) and its call is made at the first moment after those 5 s. A first call that throws within 2 minutes of session start (`WARMUP_MS`) is treated as "not connected yet": no `err` is written, and the call is tried again at the first moment at least 10 s later (`WARMUP_GAP_MS`), up to 3 tries (`WARMUP_TRIES`), after which it is `auth`. Apart from that warm-up there is no automatic retry: a failed load is tried again only on Try again, on a new request or at the next session start. A call is classified by `failureOf` into an enum, and the error text is never kept: a throw is `auth` (not connected); an error result whose text says rate limit is `busy`, one that says auth or sign-in is `auth`, any other error is `busy`; an answer that is not an error and has no text, or that the grammar cannot read, is `unreadable`; a call with no answer after 60 s is `hung`. A late answer after the key, the session or the signal changed is dropped.

**Names and the grammar.** `hooks/slack-harvest.ts` parses only the output format the connector was seen to give, and anything else gives nothing. The text may be the JSON envelope (a plain object whose `result` or `results` is a markdown string) or the bare markdown. `slack_list_user_channels` (full format) gives blocks headed `### #<name>` with one `- **ID:** <id>` and a `- **Type:**`; only `Public Channel` and `Private Channel` are kept (DMs, group DMs, D IDs and `mpdm-` names are dropped). `slack_search_users` gives `### Result N of M` blocks with one `Name:` and one `User ID:`; only those two are taken, never the title, email address, time zone or picture. `slack_search_channels` gives blocks with `Name: #<name>`, the ID taken from the Permalink `/archives/<id>)`, and a `Channel Type` of `public_channel` or `private_channel`; its `Creator` lines name other people and are ignored. The `concise` response format was not seen and gives nothing. Each block fails closed: every ID of the tool's kind in the block must equal the block's one ID, and a block with zero or two IDs or names rejects the whole result. Names have control and bidirectional characters stripped, are trimmed and cut to 80 characters, and an empty, ID-shaped or token-shaped (`xox[a-z]-`, `xapp-`) name is dropped. In the user results `USLACKBOT` and any ID that does not start with U or W are dropped (bots and apps); there is no rule on email addresses. A leading `-` is stripped from each search word, because the connector reads it as "leave this out". At most 200 records are taken from a result, and a result too large for Claude Code to send inline, which it saves to a file, is skipped: the mod never reads that file. A user search that finds no one answers with a reply of the form "No results found." and a `pagination_info` key; that is an empty result, not an error. A list page without a `Pagination:` line is the last page.

**The sealed record (v2).** The plugin answers in the store record `slackdir:<token>` (the session's daily token), at most 64 KiB, in the same envelope as before: `{"v":1,"kid":...,"at":<unix s>,"epk":...,"iv":...,"ct":...}`, sealed with `sealText` (hooks/slack-dir.ts; `sealDirectory` calls it, so the vector test is unchanged) to the key's public half, and written from the 500 ms tick at most every 2 s and only when something changed. The envelope keeps its six keys, so `Store.swift` does not change. Only the plaintext is new, and progress is inside the seal:

```
{"v":2,"lr":N,"lp":"reading"|"done"|"error","pg":n,"more":b,"chan":[[id,name],...],
       "sq":N,"sk":"users"|"channels","sp":"searching"|"done"|"error","found":[[id,name],...],"err":"auth"|"hung"|"busy"|"unreadable"}
```

The `lr` group (`lp`, `pg`, `more`, `chan`) is present while a list load is held (`lr` above 0), the `sq` group (`sk`, `sp`, `found`) while a search is held, and `err` while a phase is `error`. Holding nothing is the empty acknowledgement `{"v":2,"lr":0,"sq":0}`. `pg` is the pages read so far and `chan.length` the count so far. `more` is set when the 5-page cap or the 44 KiB limit is hit; the cut keeps the up to 20 `found` entries first, then the newest channels. The list held in memory starts over for each new `lr`, so people who left Slack drop off. The app parses it strictly (`slackLoadPayload(fromPlaintext:)`): the envelope must have exactly the six keys, `v` 1, the right `kid`, an `at` within [now - 600 s, now + 300 s] and `ct` of at most 256 KiB; a D ID and a token-shaped name are dropped, and `slackdir:` slices are kept by `storeSlices` (section 3.15).

**Acknowledgement and deletion.** Names stay on disk only until the app has them. Once the app has opened a finished or failed record it clears `lr` (list) or `k` and `q` (search); at its next moment the plugin rewrites its record as the empty acknowledgement and forgets what it held. If the app never answers, the record is emptied 120 s after the request finished. The record is deleted when the signal is gone (off, quit, launch), when `until` passes, and at session end, except that a load or search still unfinished at session end keeps its record as it stands (no names beyond those already read): the app sees that the token is no longer live and says "Stopped part way. Press Refresh to load the rest." The fetching session also writes the acknowledgement at least every 60 s while the setting is on (one store write a minute, and 0 Slack calls between requests). Other sessions delete any `slackdir:` record older than 600 s or unparsable on their heartbeat. Names sit in the mod's memory in plain text only while held and are cleared on each of these events.

**One session fetches.** Sessions with the same key compare the `slackdir:` records: a fresh record of another session with a lower token and the same `kid` (newer than 90 s) is that session's claim, and the others fetch nothing until it goes stale. A new `kid` starts over and drops anything still in flight for the old one.

**What the seal does not prove.** The seal hides the names from anything that reads the store, but it does not prove who wrote the record: the app's public key is in `flags.json`, so any local process that can write to the store can seal a record to it. Two measures narrow this. (B1) `SlackStoreNames` opens only slices whose token belongs to a live Claude Code session (the same live records the menu uses), and for each request the first token to answer is the only one heard: it is pinned to that `lr` or `seq`, and a different token answering the same request is ignored and logged once as `slack: two answers for one request`. (A1) The signal is the app's alone. On its 60 s lease timer the app compares the `slackLoad` in `flags.json` with the one it last wrote; if they differ it writes its own back and logs `slack: load signal changed outside Jeb` once per run. Neither measure stops a process running as the same user from writing the files, and the file permissions (0600) are the boundary there. Names are also cut to 80 Unicode scalars and an ID-shaped name is refused in the app as it is in the mod, and `scope.json` is the owner's: if it changed under the app since the app last wrote it, opening the window reads the saved names back and does not save from it until the owner makes an edit in the window.

**Reading the answers.** `SlackStoreNames` (`SlackHarvest.swift`) opens only slices whose bytes changed and hands the controller a list replacement (by `lr`), found names (by `seq` and `k`, an older `seq` dropped), a phase and an error. The controller's clock runs once a second only while a request is waiting or the window is open, polls the store, acknowledges a finished record, and judges "no answer" itself when a request is waiting, a session is live and nothing has moved for 60 s; otherwise nothing runs and the names sit in memory. The app derives the strip from what it has: asked (waiting, no record yet, a session live), waiting for Claude Code (waiting, no live session), reading page n with the count so far, loaded (`N channels · updated 3 min ago`, `500+` when `more`), each error from `err`, no answer, stopped part way. The old list stays visible throughout, and the picker keeps the filter text and scroll position across a reload.

**What is saved.** Held names are never written to disk. Only the names of picked channels and people are saved: after each save of the picks, when a list load or search finishes (so a rename updates the saved name), and on window open (only when `scope.json` read as valid, so an unreadable file never marks anyone as left) the controller calls `World.syncSlackNames` with the picks, and the held names of the picked IDs, then reads back `World.slackNames()` for the picker. Unpicking keeps the row and marks it left. A pick whose channel is no longer in the list keeps its saved name, tagged "not in your list"; a pick with no held and no saved name shows "Name not loaded". When the world store is not open (opening, migrating, not writable) the picks still save as IDs to `scope.json` and no name is saved. Turning the setting off forgets every held name.

- **Menu.** Features > Slack, a submenu holding Load names (tick = on) and Whitelist…, whose grey line reads for example "12 channels · updated 3 min ago", or the reason names are not loaded. The "Slack names are ready" banner is gone.
- **Window.** Titled and closable, with two tabs: `Channels` (count: the total, or `N+` for a cut list) and `People` (count found by the last search). Each tab has its own search box. Channels filters the loaded list at once and offers "Search all of Slack for "q" ›" (one `slack_search_channels` call); People sends one `slack_search_users` call after 600 ms of rest. Channels lists the picked ones first, then "Your channels", then "Other channels" (search results not in the list, tagged "not a member"); People lists the results, then the picked. A `n/50` badge per list turns amber at 50 and the other boxes are disabled (a 51st pick is refused). A status strip shows the load state with a pixel loader and a Refresh, Try again or Turn on button, and a loader shows while a search is asked or running. Below are a "Count only picked" switch (on only with at least one pick), an "Include their DMs" switch (default on) and an Add field that takes a Slack ID (C or G for a channel, U or W for a person; a D ID is refused). The footer reads "Only picked names are saved. Other names stay in memory and reload each time." Picks are saved to `scope.json` as IDs on each change. Held names are cleaned and capped, and channel IDs must start with C or G and person IDs with U or W.
- **Their DMs.** The switch means that picked people's DMs and group DMs count, and only their messages. It is written to `scope.json` as `"dms":false` when off (see 3.17). Counting by DMs is not implemented in the mod yet: the flag is reserved and not applied.
- **Dev only.** `JEB_SLACK_SAMPLE=1` under `dev/run` (it needs `JEB_DEV=1` and no bundle id) feeds fake names after loading starts: `C0EXAMPLE01` to `C0EXAMPLE05` and `U0EXAMPLE01` to `U0EXAMPLE04`. A dev build shows "DEV" in the menu bar. The sample is behind this runtime gate only and is not excluded from a release build.
- **Tests.** `desktop/tests/slackwhitelist-test.swift` (the phase machine, merging and caps, the picker snapshot, copy, the names handed to World), `slackharvest-test.swift` (the setting, the signal and its cleanup, the lease, the requests and their deduplication, opening a record), `slackdir-test.swift` (the sealing vector and the v2 plaintext), `scope-test.swift`, `devmark-test.swift`, `world-test.swift`, and `mod/tests/slack-fetch.test.tsx`, `slack-harvest.test.tsx`, `slack-dir.test.tsx`, `scope.test.tsx`, run with `sh desktop/tests/check.sh --only <name>` and a single mod test file.

### 3.19 Story director (planned, PR 3)

Not built. This section is the contract between the app (the story authority) and the mod (a thin Haiku transport) for the story engine in `docs/design/story-engine.md`. The contract fixture `mod/tests/fixtures/story-contract.ts` (a skeleton from chunk 3.0, filled in by chunks 3.5, 3.7 and 3.8) holds the canonical ask and reply bytes and the banned-word list, and the app and mod tests both read it.

**Ask.** The app writes `story-ask.json` in its private home directory (mode 0600). The mod reads it through the existing `readAppFile` helper. It is canonical JSON: sorted keys, compact, at most 6144 bytes, with a time to live of 1800 seconds. Its fields are only:

- the ask id, the day, the slot (`am`, `pm` or `event`) and the theme;
- the time to live or expiry;
- the currents: a kind and a strength each, at most 8;
- the cast: entity id, role, kind and its generated name (from the name generator in JebSim, never from a source), at most about 12;
- recent canon summaries;
- do-not-repeat gists (the live interpretations);
- the open thread.

There is no field for a name taken from a source, a path or a key. In particular the ask has no Slack name, no local name and no source id. If a value does not fit these fields it cannot be sent.

**Reply.** The mod writes the reply into the shared store under the key `story`, a ring of 3 replies, each tagged with its ask id, at most 16 KiB for the key. The reply fields are:

- `summary`: one line for the story log;
- `newcomers` (no fixed count): role, kind, trait and look only, never a name. The app names each one with the seeded name generator. A line about a newcomer refers to it by kind until it has a name; chunk 3.8 settles how the name enters later lines;
- `beats`: 1 to 4;
- `departs`, `thread`, `interpretations`, `plants` and `wants`.

The app reads the `story` slice through `desktop/src/Store.swift` (chunk 3.9). The parse is strict and fails closed: anything malformed or oversize is dropped and the local director covers the slot. The ask id must match a written ask; an unknown, stale or duplicate id is ignored or applied once. An unknown look is dropped and the rest of the reply is kept. Haiku never names an entity. A generated name that equals a stored Slack display name or a live entity's name, ignoring case, is skipped for the next draw. Every accepted part becomes a proposal and passes StoryGate before it reaches canon.

**Privacy boundary.**

- The ask builder (`desktop/src/World/StoryAsk.swift`, and `Spotlight.swift` in JebSim) never reads `slack_name`, `local_name` or `entity_current`, or any raw fact. A source scan test enforces it (A3).
- The mod prompt (`mod/hooks/story.ts`) is a function of the ask file bytes only. It makes no host reads, and the same file always produces the same prompt (SH6).
- Banned words are checked on both sides. Swift `StoryText` and the TypeScript list must equal the list in the contract fixture, byte for byte (G-T2 and CP5).
- Haiku sees currents (kinds and strengths), cast and canon it invented itself. It never sees source names, ids, paths, prompts, code or message content.

**Cadence.**

- Haiku is asked in working hours only. The default is 8 to 17 on weekdays, stretched by the day's first and last activity. Slot asks fall at one third and two thirds of the span (11:00 and 14:00 by default).
- Event asks are at most 2 a day, with a 10-minute debounce.
- One constant, `ASKS_PER_DAY = 3`, includes retries. Slot asks win over event asks. Because two slots plus two event asks is four, the cap always wins.
- Outside working hours, on weekends outside hours, and whenever Creative drops are off, there is no ask and the local director produces the beats immediately.

**Outage.**

- An ask has a deadline of 15 minutes. After that the local director produces the beats.
- The mod retries once, with only a reason token. After two failures it writes `declined` and the local director takes over silently.
- A refusal or timeout gives no call result and no user-facing message.
- Three consecutive failing days set an outage flag. The flag is visible only in the dev inspector, never to the user.
- A duplicate reply is applied once (R8). A reply that arrives after the deadline is ignored for that slot.

## 4. Slack, observed

Slack data comes from observing the claude.ai Slack connector as Claude Code uses it (option A, section 2.1). No Slack app, token or setup is involved. The mechanism is section 3.15.

### 4.0 External facts and assumptions

- **O1.** The connector's MCP server name is `claude_ai_Slack` **[verified 2026-12-01]**. Only this exact name counts.
- **O2.** The tool names of the connected server **[verified 2026-12-01]**: 15 read tools and 15 write tools, plus `authenticate` and `complete_authentication`. The op mapping is the table in `mod/hooks/observe.ts` (for example `slack_search_*` is `search`, `slack_read_channel` is `read`, `slack_send_message` is `send`). A tool the table does not know lands in `other` and counts as a write, so it is never lost.
- **O3.** `isReadOnly` is a field the core sets on the `tool.call` result, from the MCP server's declaration (verified from the plugin API types, 2026-12-01). Whether `claude_ai_Slack` declares it is unconfirmed, so the mod also treats the 15 known read tools as read-only (`ro` = 1). Auth events are never read-only.
- **O4.** Which event carries `mcp_server.source`. The plugin API types (`mod/.claude-plugin/types/claude-code/index.d.ts`) declare `mcp_server?: McpServerProvenance` (`name` and `source`, an open set that includes `claudeai`, `user`, `plugin` and `project`) on the classic hook inputs of `PreToolUse`, `PostToolUse`, `PostToolUseFailure`, `PermissionRequest` and `PermissionDenied`. They do not declare it on `tool.call`, nor on `classic.PreToolUse` as the function-hooks chain sees it (its `e` is the `tool.call` envelope). On `tool.call` the `e` holds the tool's own arguments, so a key named `mcp_server` there is untrusted input. The mod therefore reads the source on `classic.PostToolUse`, where the engine sets it (registered with the `hookReactions` option). For the claude.ai connector the engine fills it as `{"name":"claude.ai Slack","source":"claudeai"}` on `PostToolUse` (observed in a real session on 2026-12-08; sections 3.15 and 3.16).

### 4.1 What is recorded

One fact per tool call or auth event on `claude_ai_Slack`: the kind (`call` or `auth`), the operation class, the outcome (`ok`, `error` or `denied`), whether the server declared the tool read-only, the time and a sequence number. The field table is in section 3.15. From facts the app derives three values per connector: the newest operation and its count over 24 hours (`call`), the count of non-read-only calls over 24 hours (`write`), and `needs_auth` or `connected` (`state`).

### 4.2 What never is

Result content, message text, channels, users, tool output, and tool or server names. (Jeb's own read-only lookups while "Load Slack names" is on, section 3.18, are never recorded as facts, and what they return goes only to the sealed record for the app.) A fact holds enums, integers and times only, and never an ID. The scope file (section 3.17) is where IDs are kept, and only the ones the owner chose; it stays in the app's folder. `slack_name` in `world.db` (section 3.13) is the one place names are kept: only the name of a channel or person the owner picked, held in plain text with the ID, protected by the file permissions on `world.db` and its backups (there is no scrambled or hashed form), and a picked name stays there after the owner unpicks it, marked as left. Names the owner did not pick are held in the app's memory only and are reloaded each time they are wanted, so people who left Slack drop off; only the picked names are saved. Titles, email addresses and time zones are never kept. Someone's own Slack MCP server, under any other name, is not observed and keeps only its glyph from `mod/hooks/mcp.ts`.

### 4.3 Freshness

Jeb hears Slack only while Claude Code runs, and only what Claude fetches. This is the accepted cost of option A. A value older than 24 hours leaves `world-view.json`, and a connector with nothing seen for 7 days leaves it too (section 3.8). The store keeps facts for 48 hours (section 3.15).

### 4.4 How Jeb shows it

Plumbing only. How Slack shows up in Jeb's world (art, visits, talk, mail wording, menu items) is decided by Jeb's own builder, not by this design. This design delivers the facts and `world-view.json`, and nothing that reads them.

## 5. Phased plan

**Release (decided, owner).** The chunks merge to `main` as they finish. A release is cut only when the owner says so; no chunk triggers one automatically. The release will carry the macOS 15 minimum (already on `main`), the chunks done by then, and the world.db data migration. Its notes say "requires macOS 15". New mod tests go in new files.

**Order.** D (this document), 3a, 3b, 5a, 5b, then O.

**Chunk 0 (chunk O): owner check, not shipped.** In one real Claude Code session with claude.ai's Slack connector connected, the owner records the actual tool names (O2) and whether `isReadOnly` is set on them (O3). Output: a short note. Risk: none to users. The native spike in `docs/design/connectors-chunk0.md` is superseded and will not run.

**Chunk 1: wire codec and Sanitize (pure, unused).**
Files: `desktop/src/ConnectorWire.swift`, `desktop/src/Sanitize.swift`, `desktop/src/build.sh`, `desktop/tests/sanitize-test.swift`.
Tests: the seam is `Sanitize.accept(line:grants:last:)`, observed by return value across a golden table of 40+ lines (valid events, oversize, NUL, bad UTF-8, duplicate key, extra field, wrong types, unknown enum, out-of-range, seq regression, not granted, plugin request, unknown response id, token shape, nested object). A second seam is the pure snapshot fold, observed by the resulting value. Risk: low.

**Chunk 2: connector simulator, then host lifecycle behind markers.**
The simulator comes first. `plugins/sim/` is a plugin like any other (section 3.0), in Swift with Foundation only, and never bundled. It speaks the real wire and goes through the real Sanitize. Its modes:
- **Scenario mode (tests):** reads a scenario file from `plugins/sim/scenarios/`, with a fixed seed and a fake clock, so every run produces the same events. Scenarios: a quiet day, a busy morning, in a meeting, a new townsfolk, a token revoked, an event flood, a reply flood, hostile lines (token shape, an oversize line with a token, bad JSON, seq games including 4294967295), ignoring shutdown, and a crash loop.
- **Live mode (development):** makes up a believable stream, so the host can be watched without a real service, against a separate `JEB_HOME`.

Files: `plugins/sim/` (plugin.json, src/, scenarios/, build.sh), `desktop/src/ConnectorHost.swift`, `desktop/src/main.swift` (start after `takeOver`, never under `JEB_BENCH`, stop on SIGTERM, SIGINT and SIGUSR1), `desktop/src/build.sh`, `desktop/tests/connector-host-test.swift`. The simulator replaces the sh fixture connectors.
Host items from the chunk 1 review: the reply bucket, the token screen in the splitter, parking after repeated seq regressions, a fresh `SeqState` per spawn, and the host-side protocol check (section 3.2).
Tests: the seam is `ConnectorHost(root:home:clock:)` built with a fixture root that holds the simulator. The root is an init parameter, not an environment variable, so no production override exists. Fixtures cover a good plugin (observe the wire transcript and `status.json`), one that ignores shutdown (gone within 6.5 s), a crash loop (restart times on a fake clock, parked after 5), a flood (dropped counts, snapshot publishes at most 1 Hz), a 1 MiB line, a token leak (parked), and an old protocol (`incompatible`). With no markers, no process is spawned and no `plugins/` directory is created. Risk: medium. Nothing runs without a marker, and only `jebctl` in chunk 4 (parked) could create one.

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

**Chunk D: this document.** Docs only: the Slack-observed design and the status line on the superseded chunk 0 checklist. No code. The user-facing docs (`README.md`, `docs/reference.md`) change with the chunks that build what they describe.

**Chunk 3a: migration 2 and the view writer (Swift).**
Files: `desktop/src/World/WorldSchema.swift` and `WorldStore.swift` (migration 2, section 3.15), `desktop/src/World/World.swift` (the `world-view.json` writer, section 3.8), `desktop/tests/world-test.swift`, `docs/reference.md` (the `world-view.json` entry).
Tests: the seam is the world API on a fixture folder. Migration 2 is observed by the tables and `user_version`, applied to a fresh database and to a version 1 database. The view writer is observed by the file bytes against a golden (mode 0600, fixed key order, trailing newline), and by cases for the 24 h and 7 d windows, the 4096-byte cap, the 8-connector limit, removal when the view is empty, over the cap, on close and when the store is not writable, the 60 s and 300 s timing on a fake clock, and a silent write failure. Risk: low. Nothing reads the file yet.

**Chunk 3b: the mod reader.**
Files: `mod/hooks/world-view.ts` (the pure `worldViewOf`), `mod/hooks/flags.ts` (`appFilePathOf`, with `flagsPathOf` built on it), `mod/tests/world-view.test.tsx`.
Tests: `worldViewOf` by return value for a valid file, wrong version, stale (`now - at > ttl`), oversize, extra key, bad enum, bad count and missing file. No read call is added to `register.tsx` here: it is added only in the chunk where Jeb's builder first uses the view. Risk: low. It is pure and unused.

**Chunk 4: `jebctl connector`, doctor and uninstall. Parked, no consumer.**
Files: `desktop/cli/Connectors.swift`, `desktop/cli/main.swift`, `desktop/cli/Commands.swift`, `desktop/cli/Doctor.swift`, `desktop/cli/Install.swift`, `docs/reference.md`, `desktop/cli/tests/ConnectorTests.swift`, new cases in `desktop/cli/tests/DoctorTests.swift`.
Tests: the existing CLI harness sandbox with a fixture bundle whose setup and forget scripts log their argv. Observes files written (`enabled`, `grants.json` at 0600, nothing without a TTY), golden stdout for `connector list`, doctor goldens (existing output unchanged with no markers, new ones for each state), and that `forget` ran before `JEB_HOME` was purged. Risk: low to medium. Nothing needs it until a native connector exists.

**Chunk 4b: plugin settings panel (shared UI). Parked, no consumer.**
Files: `desktop/src/PluginUI/` (`SettingsSchema.swift`, `SettingsPanel.swift`, `PickList.swift`, `JebTheme.swift`), `desktop/src/build.sh` (FILES), `desktop/src/StatusMenu.swift` ("Connectors..."), `desktop/src/ConnectorWire.swift` and `Sanitize.swift` (the `ui.*` schemas), `desktop/src/ConnectorHost.swift` (ref tracking, `PluginSettingsSource`), `plugins/sim/` (a `settings` block and a made-up directory of about 200 channels and people, in live and scenario modes), `desktop/tests/plugin-ui-test.swift`, new rows in the sanitize and connector-host goldens.
Tests: `SettingsSchema` by return value for valid, missing, oversize and bad-kind blocks. The `PickList` view model by return value: filter, add, remove, `max` reached, empty meaning. Through the host seam with the sim fixture, a search puts one `ui.search` on the sim's stdin transcript and its results reach the source. An unsolicited or late `ui.results` is rejected and counted. A byte scan of `status.json`, `plugin.log` and the app log after a session finds no label. A golden PNG of the panel from a fixture source, in light and dark. Risk: medium. It is the first time names would enter the app, mitigated by request-only replies, memory-only labels and the byte scan.

**Chunk H: host live values and `reaches` enforcement. Parked, no consumer.** The host would feed `connector_value` rows with `source` `serve` or `job` and enforce the manifest's `reaches`. Nothing uses it until a native connector exists.

**Chunk 5a: the mod observer.**
Files: `mod/hooks/observe.ts`, `mod/hooks/register.tsx` (the call inside `on('tool.call')`, after `next(e)`, and the flush from the 500 ms tick and at `session.end`), the prune of `seen:` keys beside `live:`, `mod/tests/observe.test.tsx`, `README.md` (the privacy sentence) and `docs/reference.md` (the `seen:<token>` store key).
Tests: `observe.ts` by return value: exact match on `claude_ai_Slack` and no match on any other server name, each assumed tool name mapped to its `op`, an unknown tool to `other`, the outcome mapping, `ro` from `isReadOnly`, and a property check that no fact holds a string other than the fixed enum values. The ring (64) and the 48 h drop by return value. A register-level test with the `claude-code/testing` mock observes the store writes: at most one every 2 s, one at `session.end`, a quiet tick makes no `$` call, and stale `seen:` keys are pruned with the `live:` keys. Risk: low to medium. It adds store writes during a session, and only for `claude_ai_Slack`.

**Chunk 5b: the app ingest.**
Files: `desktop/src/Store.swift` (`storeSlices` picks up `seen:<token>` keys, with the cap and the token screen), a strict `SeenRecord` reader, `desktop/src/World/World.swift` (`World.observe`, and `thin()` pruning `observed_seq`; `thin()` lives in World.swift, not WorldSchema.swift; this chunk also gives `markViewDirty` and `writeViewNow` their first production callers), `desktop/tests/world-test.swift`, store tests.
Tests: the strict reader by return value across a golden table: valid, wrong version, unknown key, unknown enum, a fact out of the time window (skipped alone), a record carrying `xox[a-z]-` or `xapp-` (dropped with one log line), more than 16 keys, and a key over 8 KiB. `World.observe` through the world API on a fixture folder, observed by rows: each fact ingested once across a simulated restart, the `raw_fact`, `connector_value` and `connector` rows, the 24 h counts, and `observed_seq` thinned after 3 days. Risk: medium. It is the first ingest of mod-written data, mitigated by the screen, the strict reader and the caps.

**Chunk H (the Slack name harvest).** Built the grammar (`mod/hooks/slack-harvest.ts`), the sealed hand-off (`slackdir:<token>` and `SlackStoreNames`), `slack_name` in `world.db` (migration 3) and the picker rows. Its passive harvest of the lookups Claude makes itself and its key file were retired by chunk L; the grammar, the sealed hand-off and `slack_name` stay.

**Chunk F (the Slack fetch).** Built the plugin's own lookups (`mod/hooks/slack-fetch.ts`, the three-tool allowlist in `slack-read.ts`, `tendSlack` and `slackCall` in `register.tsx`) behind a signal in `flags.json`, with the moment cadence, the claim and the caps. Its `slackCollect` signal, its 10-minute collecting session and its 40-search-pairs-per-session cap were replaced by chunk L.

**Chunk L (Load Slack names).**
Files: `mod/hooks/slack-fetch.ts` (`loadOf`, `failureOf`, `payloadOf`, `isPollDue`, `keywordsOf`, the new caps), `mod/hooks/slack-harvest.ts` (the bot drop in the user grammar; the harvest and its key-file reader are gone), `mod/hooks/slack-dir.ts` (`sealText`), `mod/hooks/slack-read.ts` (prose), `mod/hooks/register.tsx` (`applyLoad`, `nextLookup`, `runList`, `runSearch`, `tendSlack`, `flushHarvest`; `harvestCall` removed), `mod/.claude-plugin/plugin.json` (description), the matching mod tests and fixtures, `creative/src/Config.swift` and goldens, `desktop/src/SlackHarvest.swift` (the standing source), `SlackDir.swift` (v2 parser), `SlackWhitelist.swift`, `SlackPickerModel.swift`, `SlackPicker.swift`, `SlackConsent.swift` (replaces `SlackConfirm.swift`), `SlackWhitelistController.swift`, `JebLines.swift` (`AppFlags.slackNames`, `slackLoad`), `StatusMenu.swift`, `main.swift`, the matching desktop tests, `README.md`, `docs/reference.md` and this document.
Tests: the pure pieces by return value (`loadOf`, `failureOf`, `payloadOf`, `keywordsOf`, the user grammar's bot drop, the v2 parse); the rig by the plugin's `mcp.call` spy, the store and the file-read log: no call without the signal, paging and its cap, the 2 s poll only with the window open, the 3-load and 40-search caps, each failure giving one call and the matching `err` with no retry, the acknowledgement and the 120 s fallback, deletion at off, quit, launch and session end (an unfinished load kept), and that the only file read is `flags.json`; the app by file state (`slackNames` and `slackLoad` written at 0600 with other keys kept, the lease, the launch cleanup) and by the picker snapshot (tabs, counts, badges, strip states, copy). Risk: medium. The setting is standing, so the consent text states what is read and when; mitigated by the three-tool read-only allowlist, the argument keys, the caps, the one call site, the guarded creative category, names held in the app's memory only and a record emptied once the app has it.

**TODO, not planned yet: Slack rich input (owner, 2026-12-02).** Jeb should make use of all Slack input, not only text: images, emoji (standard and custom), and other attachments. Untrusted media must never reach a parser that can be exploited. Requirements to plan against:
- Images: raster formats only (PNG, JPEG, GIF, WebP), checked by magic bytes, never by extension or the declared type. Decode with a size and pixel-count cap, and re-encode before anything else uses the image. SVG, PDF, HTML and any other format that can carry script, links, external references or a parser bomb are refused.
- Emoji: Unicode emoji pass as text; custom emoji follow the image rules above.
- Everything else (files, links, previews) is refused until it has its own reviewed rule.
- Reads stay read-only and behind the allowlist in `slack-read.ts`; any new tool, such as `slack_read_file` or `slack_search_emojis`, needs owner approval first.

**Chunk O** is chunk 0 above, and comes last in the order.

## 6. Open questions

1. **Setup burden.** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode.
2. **Which Slack feature is the point?** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode. It weighed status against counts for the cost of setting up a native connector.
3. **Keychain prompt after every update.** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode, so no Slack token in the Keychain.
4. **One Jeb Slack app or one per workspace?** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode.
5. **A user token for "you were mentioned anywhere" or unread counts?** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode.
6. **Should Jeb post at all?** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode; posting would need a native connector.
7. **May Slack presence quiet the band?** Superseded (owner, 2026-11-30): there is no presence source.
8. **Letters without the mailbox upgrade?** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode, so no inbox counts.
9. **Setup surface: Terminal or a menu window?** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode, so there is no token setup.
10. **Apple Health in-app versus ad-hoc signing.** HealthKit needs entitlements and a provisioning profile, which ad-hoc signing cannot carry **[assumption: Apple HealthKit entitlement docs]**. Whether HealthKit is available on macOS at all also needs checking. *Recommendation:* decide it together with any future signing decision, and route it through `Sanitize.accept` when it comes.
11. **Persist inbox counts across restarts?** *Superseded (owner, 2026-11-30):* accepted events now land in the raw tier of `world.db` (section 3.13). Live counts still reset with the plugin.
12. **Sibling `connectors.json` or keys in `flags.json`?** Superseded by `world-view.json` (owner ruling 2026-11-30, section 3.8): a derived file written from `world.db`, separate from `flags.json`.
13. **Allow sideloaded connectors before a connector marketplace?** *Recommendation:* no. v1 loads only from the signed `~/.jeb/current/plugins`. Developers test with a dev build and a separate `JEB_HOME`.
14. **Count connector activity in telemetry?** *Recommendation:* no, apart from doctor's local `status.json`.
15. **Townsfolk inputs.** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode, so no Slack-derived enums.
16. **Sharing the townsfolk key for a Jebverse.** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode, so no workspace key.
17. **Output word filter.** For Jeb's builder. *Recommendation:* a short word list of our own in the mod, matched on whole words, applied only to generated lines. No library.
18. **DMs.** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode.
19. **What an empty whitelist means.** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode, so no whitelist. *Reopened (owner, 2026-12-01): whitelist returns as an opt-in filter; see chunk W2/W3.* **Answered (W2):** with the whitelist on and both lists empty, nothing is noted (section 3.17); with it off or no file, everything is.
20. **Names that aren't ASCII.** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode, and no names reach the app. Widening Sanitize to UTF-8 would be its own decision if one is ever needed. *Reopened (owner, 2026-12-01): see chunk W2/W3.* *W2 status: no names reach the app and the scope holds only ASCII IDs, so nothing is decided here; open for W3.*
21. **Private channels.** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode. *Reopened (owner, 2026-12-01): see chunk W2/W3.* *W2 status: a private channel is a listed ID like any other (G or C); whether the W3 picker shows private channels is open.*
22. **`users:read` exposure.** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode. *Reopened (owner, 2026-12-01): see chunk W2/W3.* *W2 status: the scope holds IDs only, never names or profiles; what the W3 picker may read is open.*
23. **How the mod sees the world.** Resolved (owner ruling 2026-11-30): the mod never opens SQLite. It reads `world-view.json`, which the app's World writes from `world.db` (section 3.8).
24. **An idle Socket Mode connection or polling jobs?** Obsolete (owner ruling 2026-11-30): no Slack app or Socket Mode.
25. **Thinning windows.** *Recommendation:* raw facts stay as rows for 30 days, then fold into per-day rows kept for a year, then drop. The chronicle and world things are never thinned.

**Decided (owner, 2026-11-30 and 2026-12-01).**

- Jeb never reads result content from the Slack connector. A fact holds enums, integers and times only.
- Only the MCP server named `claude_ai_Slack` counts. Another Slack MCP server keeps only its glyph.
- Chunk H, chunk 4 and chunk 4b are parked, with no consumer.
- A release is cut when the owner says so, with no gate tied to a chunk.
- Windows: the store keeps facts for 48 h in a ring of 64; values count over 24 h; a connector appears in `world-view.json` while seen within 7 days; the dedupe table keeps rows for 3 days.
