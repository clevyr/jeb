# Story engine and simulation split: design (draft)

Status: Draft. Nothing in this document is built. Everything here is a proposal until the matching pull request lands.

Date: 2026-12-08.

This document describes how Jeb's story is produced and how the simulation is separated from the renderer. It covers two pull requests in full (the simulation split and the story engine) and gives the scope of the later ones. Paths are relative to the repository root. Files marked **(new)** do not exist yet. Related design: `docs/design/connectors.md` (world store, Slack observed).

## 1. Overview and goals

Today the story is a small deadline-driven rule set (`desktop/src/Story.swift`) that picks trips, waysides and a daily thread from fixed pools, and the scene renders it as a single strip above the Dock. The farm economy is computed by the mod in TypeScript and only parsed by the app.

Goals:

1. **Separate simulation from rendering.** The rules that decide what happens become a deterministic, Foundation-only module (JebSim). Renderers ("Stages") pull snapshots and own pixels. The first Stage is today's scene; later Stages (more dynamic, bigger, possibly beyond 2D) must be able to replace it without touching the story.
2. **A story that can go anywhere within the content rules.** A language model (Haiku) acts as director and proposes entities, beats and threads. A theme seeds the world and does not limit it. The content rules (safe for work, homage only, no lyrics or real people) are enforced in code.
3. **The world never stops.** The app is the story authority and works without Claude Code. A local director produces beats when Haiku is missing, and a user never sees an error for it.
4. **Surprise.** User-facing surfaces show only the past and the present. What happens next stays hidden, apart from vague teasers.
5. **Privacy by construction.** Source names, ids and message content never reach the model. The ask has no field that could carry them.
6. **Testable without a player.** The whole simulation can run headless on synthetic or recorded player data and a virtual clock, with byte-stable goldens.

Non-goals for the first two pull requests: new art, new Stages, onboarding screens, any change to what the user sees from the existing farm and road scene.

## 2. Architecture

### 2.1 App as story authority

The app (JebSim plus the world store) owns state, cadence, the admission gate, the local director and storage. The mod is a thin transport for Haiku: it reads one file, makes one call, writes one store key. The story runs the same with Claude Code closed.

### 2.2 Director: Haiku proposes, local fallback

- The Haiku director works through the mod (`askModel`, the one generic model call: any model and effort, default Haiku). The local director (`StoryLocal`, in JebSim) works from currents, canon and a filler pool.
- Both only propose. Every proposal, from either director or from an add-on, passes the same admission check (StoryGate) before it becomes canon.
- If Haiku misses a deadline, fails twice, or Creative drops are off, the local director takes over silently. Three consecutive failing days set an inspector flag, never a user-facing message.

### 2.3 JebSim

A separate Swift module (`desktop/src/JebSim/`, **new**) built as a real static library plus `.swiftmodule`, Foundation only, enforced by the compiler.

- Deterministic: clock, seed, calendar and time zone are injected. JebSim never reads the environment, files or `Date()`, and never depends on dictionary order.
- Deadline-driven: no tick, nothing per frame.
- Contents: systems (story and trips, lead, unlocks and looks, almanac, holidays, festival, filler pool; later currents, canon, director, cadence, spotlight), data tables (threads, waysides, coda, reasons, goodbyes, place names; later the style bible), and snapshot types.
- Economy rules are registered systems backed by data tables, not hard-wired, so new economy pieces (for example a growing farm operation) can be added by registering a system. The extension point is documented in `docs/design/engine.md` (new).

### 2.4 SimClock

One injected time source and deadline scheduler replaces Story's timer, the scene clock and the 60-second app tick.

- Lanes: `sim` (never paused, so the story advances while the scene is paused) and pausable `stage:<id>` lanes (scene time: remaining time is frozen while paused).
- API: `now`, `calendar`, `schedule(at:lane:key:_:) -> Token`, `cancel`, `pause(lane)`, `resume(lane)`, `recurring(every:lane:phase:)`.
- `SystemSimClock` uses one RunLoop timer with per-lane tolerance (sim 0.05, stage 0.03, matching today). `ManualSimClock.advance(to:)` fires due wakes in `(at, seq)` order for tests and replay.
- Two small app timers (hand-off and relayout) stay outside the sim as app housekeeping.

### 2.5 Stages

- A Stage renders snapshots. The sim emits progress, phase and meaning; the Stage owns pixels, frame strategy and text-fit policy. The sim asks the active Stage's `TextFit` whether a line fits and never measures pixels itself.
- `RoadStage` is today's Core Animation scene and the permanent fallback. A later `ValleyStage` is a new pixel 2D Stage (PR 6). Several Stages can run at once.
- Broadcast, stats and Probe read the same snapshot. Gate print lines stay byte-identical.

### 2.6 Player event stream

The player is present only as activity data, through one `PlayerEvent` stream into JebSim. Nothing in the scene is clickable (it stays click-through). In the split PR the stream carries live records, areas and the farm view. In the story PR it also carries anonymous signals from the world store (connector kinds and counts, workday, sessions).

### 2.7 Signals, currents, director

- **Signals** are anonymous, transient facts: arrived, left, returned, busy stretch, quiet, late night, long absence, together (two or more sessions), project shift, connector activity (kind and count only). They carry no source name or id and are not stored.
- **Currents** pool signals into fading pools with a kind and a strength between 0 and 1. A current keeps a per-source-kind contribution (an enum only, never ids or names), so that forgetting a source removes its contribution and lets the current fade.
- Currents are many-to-many with entities. Code privately links entities to currents; there is no source-to-entity mapping. The ask carries the top currents with strengths, never sources.

### 2.8 Canon, interpretations, plants

Canon is everything the director keeps: entities, beats, log, thread, interpretations and plants.

- **Interpretation:** what a director decided a current meant (a gist of 48 characters or fewer). Kept 14 days. The ask lists them as "do not repeat"; the local director applies a novelty penalty; a current may be reinterpreted, which adds a new gist and keeps the old one until it expires.
- **Plant:** a hidden, delayed (one to three days), indirect consequence: a changed entity, weather or mood. A plant sprouts into beats. It is visible only in the dev inspector with spoilers on.
- **Anchor:** an entity that stays. It earns this by being present on two or more days. Non-anchors fade after three days through a two-step departure (leaving, then gone).

### 2.9 Three limit layers

All are configuration constants. There are no caps on what the director may invent.

| Layer | What it bounds | Where it lives |
|---|---|---|
| Population | Storage and archiving only | `JebSim/Config/Limits.swift` (new) |
| On-stage | Per-region performance budget plus a density cap | Style bible (data, enforced by code, changed only by the builder) |
| Spotlight | Ask size, about 6 KiB: roughly 12 cast, 8 currents, recent canon, chosen by relevance | `JebSim/Config/Limits.swift` (new) |

There is no cap on beats per day. Pacing comes from the on-stage density constant.

### 2.10 Privacy boundary

- The ask travels as `story-ask.json` in the app's private home directory: mode 0600, canonical sorted keys, at most 6144 bytes, time to live 1800 seconds, read in the mod through the existing `readAppFile` helper. The reply returns through a store key `story` (ring of three replies with ask ids, at most 16 KiB).
- `StoryAsk` has no fields for source names or keys. The only names it carries are cast names, and those come from the name generator, never from a source. The ask builder never reads `slack_name`, `local_name` or `entity_current`.
- Names come from a seeded name generator in JebSim (`JebSim/Story/Naming.swift`, new), with theme tables (Appalachian first). Every entity name, whichever director proposed the entity, is drawn from it; directors propose role, kind, trait and look, never a name. A draw is deterministic per world seed, theme, role and entity id, and is never regenerated.
- Sanitizers run on both sides. A Swift `StoryText` carries the banned-word list in byte parity with the TypeScript side, checked against a shared contract fixture.
- A generated name that equals a stored Slack display name (ignoring case), or a live entity's name, is skipped and the next draw is taken. This is a backstop; the generator never sees Slack names as input.
- The reply parser is strict and fails closed. An unknown look is dropped rather than rejecting the whole reply.

### 2.11 Surprise and spoilers

- User surfaces show only past and present.
- Vague teasers are allowed; the gate rejects any teaser that names an entity or a time word.
- Plants are hidden. The dev inspector has a spoilers toggle that defaults to off.

### 2.12 Dev record and replay

Recording requires `JEB_DEV=1` and `JEB_RECORD=1`, stays on the local machine, and is compiled out of releases (`-D JEB_DEV_BUILD`, passed only by `dev/run`). There is no network telemetry. Replay drives a `ManualSimClock`. A headless tool (`desktop/simtool/`, new, not shipped) runs the simulation on a synthetic player and the local director.

### 2.13 One world per Mac

There is one world per Mac, with no sync. "New world..." resets story state but keeps Jeb, Blue and the farm. Export and import may come later.

## 3. Glossary

Terms marked (planned) arrive with the story engine. The long-form glossary lives in `docs/design/glossary.md` (new, written in chunk 2.0).

| Term | Meaning |
|---|---|
| Player | The user, present only as activity data. |
| PlayerEvent | One item on the single input stream into JebSim. |
| Signal (planned) | An anonymous, transient fact from the player stream or the world store. |
| Current (planned) | A fading, anonymous pool of signals with a kind and strength 0 to 1; the only thing about the player the model sees. |
| Interpretation (planned) | What a director decided a current meant; kept 14 days. |
| Plant (planned) | A hidden, delayed, indirect consequence. |
| Entity (planned) | A story thing with id `e` plus 12 hex. Role (code enum): `figure`, `place` (never drawn in RoadStage) or `thing`. Kind is free text, 1 to 16 characters. |
| Look | A structured appearance record with a `source` (stock or real material) and grammar and bible versions. |
| Anchor (planned) | An entity that stays; contrast with passing things that fade. |
| Canon (planned) | Everything the director keeps. |
| Beat (planned) | A timed story unit: meet, farewell, return, moment, thread, setpiece (with a crowd count), teaser. Has a full line (140 or fewer) and a short line (48 or fewer). |
| Cue | Where a beat is placed (road or arrive). Distinct from an anchor. |
| Thread | One open storyline; a filler-pool entry today, director-made later. |
| Filler pool | Threads, waysides, coda, reasons and goodbyes: JebSim data used by the local director, always gated. |
| Director | The proposer of beats and entities: Haiku director (via the mod) or local director (`StoryLocal`). |
| Proposal | A director's output before the gate. |
| Gate (StoryGate) | The single admission check for every proposal. |
| Ask / Reply (planned) | One Haiku request (`story-ask.json`) and one entry in the `story` store key. |
| Slot ask / event ask (planned) | An ask placed at one third or two thirds of working hours, or one triggered by an event. |
| Working hours (planned) | A setting, default 8 to 17 on weekdays, stretched by the day's activity. |
| Spotlight (planned) | The relevance-chosen part of the world sent in an ask. |
| SimClock / Lane | The injected time source and its lanes: `sim` (never paused) and `stage:<id>` (pausable). |
| System | One JebSim rule set; economy rules are registered systems. |
| Snapshot / SimEvent | An immutable view that Stages pull, and a change notice. |
| Stage | A renderer of snapshots. RoadStage is today's scene and the fallback; ValleyStage is PR 6. |
| TextFit | The Stage's policy for whether a line fits. |
| Region (PR 6) | A runtime-data space built from code building blocks; no fixed zones. |
| Style bible | Data, enforced by code, changed only by the builder: density cap, palette and shape caps. |
| Builder | The daily sandboxed Claude described in `creative/brief.md`; one daily build is a builder chapter. |
| Catch-up chapter (planned) | The past-only beats the local director produces headless after a gap. Not the same as a builder chapter. |
| World | `world.db`, its API and its backups. |
| Inspector (planned) | A dev-only window: currents, asks, outage flag, db size, plants behind spoilers. |
| Add-on (StoryPlugin, planned) | A proposal source that is not core; never calls Haiku. Disabling it makes its entities dormant. |

## 4. Decisions

Settled decisions, each with its reason.

**Structure and sequencing**

- The app is the story authority. Reason: the story must run without Claude Code, and the app already owns the world store.
- Haiku only proposes, and the local director is the backup. Reason: one admission gate keeps safety and privacy in code, not in the prompt.
- Simulation is separated from rendering before any story work. Reason: the codebase is getting tangled, and a later engine must be able to reuse the story.
- Behaviour is pinned first with a virtual clock and a golden, and the split changes no behaviour. Reason: a refactor with no reference output cannot be verified.
- JebSim is a real static library with a `.swiftmodule`, not a typecheck fence. Reason: a compiler-enforced boundary is the only one that holds; the cost is `public` churn.
- Native engines only (SpriteKit or Metal, chosen later), no third-party engine. Reason: it matches the project's no-third-party-packages rule.
- Entities are plain records with optional parts, not a full entity-component system. Reason: the scale does not justify one.
- The story PR and its design are separate from the later World Studio, with its own design document. Reason: the studio is a large, still-unsettled scope.

**Determinism and time**

- The simulation is deterministic: clock, seed, calendar and time zone are injected. Reason: goldens, replay and headless play depend on it. Render-only randomness is allowed.
- The simulation is deadline-driven with one SimClock and two lane kinds. Reason: it removes three schedulers and avoids per-frame work.
- The sim lane keeps running while the scene is paused. Reason: the story must not stall because a window is hidden.
- Seeds use FNV-1a 64 into SplitMix64. Reason: JebSim is Foundation-only and has no cryptography; the seed needs stability, not security.
- Working hours default to 8 to 17 on weekdays, so the slots fall at 11:00 and 14:00. Reason: a typical workday, stretched by observed activity.

**Story content**

- Theme is a style-hint enum that seeds the world and does not limit it; Appalachian only in the first version. Reason: the story may go anywhere within the content rules.
- Content is always safe for work, homage only, with no lyrics or real people. Reason: a public product.
- Set pieces with crowd counts are supported. Reason: scenes beyond one-to-one meetings.
- Beats have a full line (140) and a short line (48). Reason: Stages differ in space; the short line fits today's two 30-character bubble lines.
- Beats have times and durations, and have a cue (road or arrive). Reason: the story must be schedulable and renderer-neutral.
- There is no cap on beats per day. Reason: pacing belongs to the on-stage density constant.
- Sources only feed data; no fixed mapping from a source to an entity. Reason: the director decides what data becomes, which avoids a linear, predictable story.
- No hard-coded limit on how many entities Haiku may invent. Reason: limits belong to the three limit layers.
- Entities carry a structured look with a `source` field and grammar and bible versions. Reason: later avatar pipelines and migrations need it. Real-material sprites stay local, raster only, never sent to Haiku, and are opt-in.
- Entities have a role enum in code and a free-text kind from Haiku. Reason: code needs a closed set; the story does not.
- Anchors are earned by presence on two or more days; departures take two steps. Reason: continuity and no abrupt disappearances.
- The existing threads, waysides and coda become a gated filler pool in JebSim data. Reason: the local director needs a source of lines that are known to pass the gate.
- Areas become project-backed places. Reason: they are the closest existing signal to "where Claude is working".
- A catch-up chapter covers gaps of 4 hours or more (at most 3 past-only beats); gaps over 7 days give one summary beat. Reason: the world should feel lived in after a long absence.
- User-facing surfaces show only past and present; teasers must not name an entity or a time. Reason: surprise.

**Cadence and cost**

- Haiku is asked during working hours only: two slot asks (at one third and two thirds of the hours) plus at most two event asks with a 10-minute debounce. Off hours, weekends outside hours, and Creative drops off all use the local director. Reason: cost control and relevance.
- At most 3 asks a day including retries, as one config constant. Slot asks win; event asks use what remains. Reason: the cap is a placeholder, and slots give predictable coverage.
- Deadline for an ask is 15 minutes, then local. Reason: the story must not wait on a model.
- Cost and caps are tuned later, in a separate optimization phase. Reason: do not over-tune before there is data.
- A performance regression counts as a fail when CPU or wakes per minute rise more than 10% over baseline beyond measured noise. Reason: a split that costs something has not met its goal.

**Privacy and safety**

- The ask is a private file with no name or key fields, and the mod prompt is a function of the ask file only. Reason: privacy by construction.
- Banned words are checked on both sides with a shared contract fixture. Reason: neither side should trust the other.
- Entity names come from a seeded name generator, not from a director; a generated name that collides with a stored display name is skipped for the next draw. Reason: neither the model nor a source can put a real person's name on a character (owner ruling, 2026-12-15).
- Reply parsing fails closed; an unknown look is dropped. Reason: strictness for safety, leniency for evolving art.
- Haiku outage is handled by silent local takeover with an inspector flag after three failing days. Reason: no user-facing error for a background feature.

**Data and storage**

- Currents, not signals, are persisted. There is no signal table. Reason: signals are transient; currents hold the state. Replay for debugging comes from dev recording.
- Currents keep per-source-kind contribution (enum only). Reason: "forget this source" must be possible.
- There is no stored link from a source to an entity; entities link to currents privately. Reason: avoids re-identification and a linear story.
- World backups run daily and keep 7; a backup runs before any migration. Reason: canon is the data most worth protecting.
- "New world..." backs up first, empties story tables, bumps a world epoch, and keeps Jeb, Blue, the farm, Slack names, facts, connectors and jobs. After a reset, folk return only if currents re-form and the director recreates them. Reason: a clean restart without losing the farm.
- Uninstall asks whether to keep or delete the world (default keep; non-interactive means keep). Reason: deleting a user's world must be explicit.
- Storage is bounded: gone entities older than 90 days become archive rows, the story log keeps 200 entries, interpretations 14 days, asks 30 days, and a database over 50 MB raises a soft warning in the inspector. Reason: bounded growth without silent data loss.
- Saved looks record grammar and bible versions, and later versions render or upgrade through JebSim migration functions with per-version goldens. Reason: never silently drop saved art.
- One world per Mac, no sync. Reason: simplicity; export may come later.

**Mod and build**

- The story prompt is versioned sections in `mod/hooks/story.ts`: Showrunner and Continuity in PR 3; other roles wait for PR 6. Reason: smallest prompt that is enough.
- The new story files in the mod are pinned and locked for the creative builder. Reason: the builder must not be able to change the privacy boundary.
- Recording and the inspector are compiled out of releases. Reason: no recorder code ships.
- Economy systems stay in the mod for now; JebSim moves only the app's existing ports and provides a registry for later economy pieces. Reason: moving authority is a large behaviour change that cannot be byte-identical.
- Sound is the user's choice, set in onboarding and then in settings; real-material sprites are opt-in and swapped for stock while the screen is shared or recorded. Reason: privacy and consent.

## 5. Pull request sequence

| # | Branch | Content |
|---|---|---|
| 1 | `feat/connectors-wiring` | Slack connectors (observed Slack, whitelist). |
| 2 | `feat/connectors-wiring` | Pin behaviour, create JebSim, move existing systems byte-identically, unify schedulers. Goes on the same branch as PR 1, after the Slack work. |
| 3 | `feat/story-engine` | Migration 5, currents, canon, gate, local and Haiku directors, cadence, privacy, catch-up, dev tools. |
| 4 | Slack write-path removal | Retire the unused Slack write topics. |
| 5 | Onboarding | First-run flow and settings. |
| 6 | World Studio | Design document first, then the new Stage. |
| 7 | Later | Avatars, drops merge, cost optimization, native engine, generated art, world export. |

## 6. PR 2: the sim-split (no behaviour change)

Merge bar:

- sim-day golden byte-identical
- `desktop/tests/check.sh` full and `--render` pass
- `jebgates day all`, `jebgates all` and `smoke` pass
- release universal build passes
- perf no worse than the recorded baseline

### 6.1 Facts that shape it

- Story is already nearly deadline-driven (one timer, off when `JEB_NOW` is set), but it reads the environment through `main.swift` globals and the time through `nowDate()` and `hourNow()` in `desktop/src/FarmScene.swift`.
- Sim code depends on render files: `Story.fitLine` calls `bubbleLines` (AppKit), `makeTrip` uses `hashOf`, lead selection uses `pickLead` in `desktop/src/Cast.swift`.
- There are three schedulers (Story's timer, `SceneClock`, `App.every(60)`) plus two housekeeping timers.
- Farm, Holiday, Live, Area and Store are already Foundation-only. Other tools compile some of them by path: `dev/run`, `dev/release/Steps.swift` (the detect tool) and the Slack test runners.
- `jebgates day` runs in real time at 30x story scale and is tolerance-based, so it cannot catch small drift. The deterministic golden is the real pin.
- No Swift dev-only compile flag exists today; `JEB_DEV` is a runtime variable.

### 6.2 Shared test seams

| Seam | What it is | What it observes |
|---|---|---|
| SD (sim-day golden) | Bench mode `JEB_SIMDAY=<script.json>` in `desktop/src/Bench.swift`: a manual clock, scripted store snapshots, advance to each next wake. Runner `desktop/tests/run-simday-test.sh` (new), golden `desktop/tests/simday-golden.txt` (new), scripts `desktop/tests/simday/*.json` (new). Fixed TZ and locale. | Stdout bytes |
| JT (JebSim unit harness) | `desktop/tests/run-jebsim-test.sh` and `desktop/tests/jebsim-test.swift` (both new): plain swiftc, no XCTest, PASS/FAIL lines. Links the prebuilt library. From chunk 2.6 it also runs the SD scripts headless against the same golden. | PASS/FAIL lines and bytes |
| Existing gates | `check.sh --render` (parity against `desktop/src/fixtures/band-out.txt`), `jebgates day all`, `jebgates smoke`, full `check.sh` goldens. | As today |

### 6.3 Chunks

**2.0 Docs first.** Goal: set down engine shape and vocabulary before code moves. Files (new): `docs/design/engine.md`, `docs/design/glossary.md`; link both from `CONTRIBUTING.md`. engine.md covers the JebSim boundary, determinism rules (no `Date()`, `Calendar.current`, environment or `FileManager`; no dependence on dictionary order), SimClock lanes, the flow PlayerEvent to systems to snapshot to Stage, the three limit layers (placeholders), one world per Mac, a performance section (filled in 2.2), the file map, the economy extension point (registered systems and data tables, with moving authority from the mod left as a later decision), and the PR 3 and PR 6 outlook. Tests: none; review only.

**2.1 Pin behaviour.** Goal: add the smallest clock seam needed for virtual time (mechanical, identical production behaviour), capture the golden, and record that existing gates pass before and after the seam commit.

- Files: `desktop/src/SimClock.swift` (new: protocol, `SystemSimClock`, `ManualSimClock`; moves into JebSim in 2.3); `FarmScene.swift` (`nowDate()` and `hourNow()` delegate to the installed clock; `JEB_NOW` and `JEB_HOUR` keep their meaning); `Story.swift` (`reschedule` goes through the clock); `main.swift` (install the system clock); `Bench.swift` (SIMDAY mode); `desktop/src/build.sh` (file list); runner, scripts, golden; `check.sh --only simday`.
- Golden scripts cover: every call kind edge (event, hands, ship, weather, long work, new area, area again, errand); priorities and home spells; the trip limit of 4 an hour; the night rule; goodbye on a session ending; direct hop; thread open, middle, close and coda; waysides by day and night; area arrival and lore lines; lead switching; `JEB_PLACE` seeds; a per-hour looks sweep across every unlock, four months and seven weekdays; day flags and holiday windows at their edge dates; festival tint, moon phase, night hour; a parse section dumping the parsed Farm, LiveRecord and Area of every `desktop/src/fixtures/*.store.json`; the `JEB_STORY_AUDIT` output.
- Tests:
  - P1 (SD): stdout equals the golden.
  - P2 (SD): two runs with different real start times, and a third with a different hashing seed setting, give identical bytes. Observes absence of wall-clock and dictionary-order leaks.
  - P3: `check.sh --render` parity unchanged.
  - P4: `jebgates day all` passes.
  - P5: full `check.sh`, every existing golden unchanged.

**2.2 Performance baseline.** Goal: record what later chunks are measured against. Files: `desktop/src/perf.sh` and `dev/m.sh` (add a wakes-per-minute counter only); `logStats` in `main.swift` prints scene-clock fires plus story wakes (log line only, not in any gate output). Results go in the performance section of engine.md: CPU in the none, several, one-idle and three-busy runs; wakes per minute; resident memory; layer and animated counts from the bench line. Tests: none automated; chunk 2.10 repeats the measurement.

**2.3 Module scaffold and fence.** Goal: a real module with per-folder build lists so the compiler enforces Foundation-only; move `SimClock.swift` into it.

- Files: `desktop/src/JebSim/build.sh` (new; static library plus module, per architecture when universal); `desktop/src/build.sh` (separate app, world and JebSim lists, link flags, universal loop); `.gitignore`; `desktop/src/JebSim/Core/SimClock.swift`; `desktop/tests/jebsim-lib.sh` (new helper that builds the library for test runners).
- Tests:
  - F1: the module compiles alone. The compiler is the seam.
  - F2: a lint in `run-jebsim-test.sh`: every `JebSim/**/*.swift` imports only Foundation and contains none of `ProcessInfo`, `env[`, `Date()`, `Calendar.current`, `FileManager`, `Timer`, `RunLoop` outside the system clock. Observes grep results.
  - F3: a universal build produces a binary with both architectures. Observes `lipo -archs`.
  - F4: SD, render and day all unchanged.

**2.4 Move pure models and helpers.** Goal: move Foundation-only types into JebSim byte-identically and fix every consumer that lists file paths.

- Moves: `LiveRecord` and its parsing (motion tables stay in the app's `Live.swift`); `Farm.swift`; `Area.swift` (look-only `AreaTheme` stays app-side); `Holiday.swift`; `hashOf`; `bubbleLines` (the reference wrapper; policy stays with the Stage).
- Consumers to update: `dev/run`, `dev/release/Steps.swift`, `desktop/tests/run-slackharvest-test.sh`, `desktop/tests/run-slackdir-test.sh`; check `art/tests` for references.
- Tests: M1 (SD bytes unchanged including the parse section); M2 (`--render`); M3 (`jebgates day all`); M4 (`check.sh --only slackharvest` and `slackdir`, and the release Steps build of the detect tool); M5 (F2 lint still passes).

**2.5 SimClock unification.** Goal: one scheduler with lanes; the scene clock becomes a facade over a stage lane.

- Rewires: Story's timer to the `sim` lane; the 60-second app tick to a recurring `sim` wake with the same phase; `SceneClock` to a `stage:<sceneId>` lane keeping its counters, with pause and resume mapped to the lane. Files: `JebSim/Core/SimClock.swift`, `FarmScene.swift`, `Story.swift`, `main.swift`, `Broadcast.swift`.
- Tests:
  - C1 (JT): same `at` fires by sequence; a keyed reschedule replaces the old wake. Observes the fired-id list.
  - C2 (JT): a stage wake 10 s out, paused 30 s and resumed, fires 10 s after resume; a sim-lane wake is unaffected. Observes fire times.
  - C3 (JT): a recurring wake keeps its phase across pauses.
  - C4 SD unchanged; C5 `jebgates day all` on the real clock; C6 `--render`.
  - C7: the 2.2 method shows wakes per minute no higher than baseline.

**2.6 StorySystem into JebSim.** Goal: move story rules and filler data into JebSim with config and persistence injected.

- Files: `Story.swift` splits into `JebSim/Story/StorySystem.swift`, `StoryView.swift` (the `debug` string unchanged), `Lead.swift`, `Act.swift` (the sprite choice becomes an act id equal to today's sprite name; RoadStage maps it 1:1); `JebSim/Data/StoryFiller.swift` (threads, waysides, coda, reasons, goodbyes, place names, as data); `JebSim/Story/StoryStateStore.swift` (protocol; app implementation `desktop/src/StoryStateFile.swift` keeps `story.json` byte-identical, mode 0600, atomic rename; in-memory implementation for tests); `JebSim/Core/TextFit.swift` (protocol; RoadStage supplies a 30-character wrap built on `bubbleLines`); `JebSim/Config/SimConfig.swift`; `JebSim/Dev/SimDay.swift` (a pure driver shared by the Bench mode and JT). `Story.audit` stays app-side. `Cast.swift` and `FarmScene.swift` callers update.
- Tests:
  - S1: JT runs every SD script headless; bytes equal the golden, and so do the app's.
  - S2 (JT): `story.json` round trip in a temp directory. Observes file bytes, mode 0600, and a reload restoring state.
  - S3 (SD): the audit section unchanged.
  - S4: `jebgates day all`, including `story.json` surviving a restart. S5: `--render`.

**2.7 Farm and calendar systems into JebSim.** Goal: move the app's Swift ports of the mod's farm rules into JebSim as registered systems.

- Files: `JebSim/Farm/Unlocks.swift` (looks), `Almanac.swift` (day flags, night hour, moon phase), `Festival.swift` (festival tint), `FarmSnapshot.swift` (the meaning half of the farm moment: lanterns, live squares, rainbow, wet, star, chasing, lead token, story line); `JebSim/Calendar/Holiday.swift` gains a holiday system (the art side keeps its costume cache); a small system registry with a data-table hook as the extension point. Frame-clock fields stay in `Homestead.swift` and `FarmScene.swift`. `Art.swift` and `Cast.swift` are edited.
- Tests: SD and JT looks, holiday, flags and parse sections byte-identical; `--render` including holiday fixtures; `jebgates day all`; JT registers a test economy system through the registry and observes its output in a snapshot.
- The mod's TypeScript economy is not moved.

**2.8 Sim facade, snapshot, player stream.** Goal: one `Sim` object that takes the player stream and hands out snapshots and events.

- Files: `JebSim/Sim.swift` (new): `Sim(clock:config:stateStore:textFit:)`, `ingest(_: PlayerEvent)` with cases live, areas, farm and minute, `snapshot() -> SimSnapshot`, `onEvent(SimEvent)`. `main.swift` feeds the store source into the sim; windows, Broadcast, Probe and `logStats` pull. `FarmScene.swift` takes a snapshot provider. `Bench.swift` step lines print the snapshot's debug string. `Broadcast.swift`, `Probe.swift`.
- Tests: N1 (SD and JT); N2 (`jebgates day all`, step and debug bytes unchanged); N3 (`--render`); N4 (`jebgates smoke` and the Broadcast fixture path: layer names and part keys unchanged); N5 (JT: two subscribers pull equal snapshots; with every stage lane paused, advancing the manual clock still moves the story; observes the debug string).

**2.9 Config out of globals.** Goal: the environment is parsed once in the app and JebSim never reads it. Files: `desktop/src/AppConfig.swift` (new) parses the story, place, time, hour and story-path variables into `AppConfig` and `SimConfig`; header comment of `main.swift` updated. Tests: F2 lint; SD; `jebgates day all` (it sets those variables); `--render`.

**2.10 Close-out.** Re-run the performance method and compare with the baseline; update engine.md to what was built. Tests: full `check.sh`, `check.sh --render`, `jebgates all`, the release Steps universal build, and `creative/tests/run.sh` (checks that the creative builder is not broken by moved files).

Daily backups are deliberately not in this PR. They change `world.db` on-disk behaviour, which would break the no-behaviour-change bar, and the data they protect first appears in migration 5. They ship first in PR 3 (chunk 3.1).

## 7. PR 3: `feat/story-engine`

Harnesses: JT extended; world-test (`desktop/tests/world-test.swift`, golden `world-golden.txt`); a new mod test `mod/tests/story.test.tsx` (not locked); a new contract fixture `mod/tests/fixtures/story-contract.ts` holding canonical ask bytes, reply bytes and the banned-word list, read by JT, world-test and story.test.tsx (the same pattern as `mod/tests/fixtures/world-view-contract.ts`); a new golden `desktop/tests/story-golden.txt`; a new golden scenario directory `desktop/tests/golden/runtime/story-beats/`.

Chunk order: 3.0, 3.1, 3.2, then 3.3 and 3.5 in parallel, 3.4, 3.6, 3.7, then 3.8 and 3.9 in parallel, 3.10, then 3.14 (the dev inspector and time skip, moved up so the manual test stop after 3.10 does not wait through real working hours; owner ruling 2026-12-15), then 3.11 to 3.13 and 3.15, then 3.16 last.

**3.0 Docs and contract first.** Files: `docs/design/engine.md` (story section and limit constants table); `docs/design/connectors.md` (migration 5 section and a new "Story director" section: ask and reply contract, privacy boundary, cadence, outage); `README.md` (Haiku calls per day 9 to 12); `creative/DESIGN.md`; `docs/design/glossary.md`; the contract fixture skeleton. Tests: none.

**3.1 Backups and uninstall world deletion.** Built.

- Files: `desktop/src/World/World.swift` (backup every day instead of every 7); `desktop/src/World/WorldBackup.swift` (keep 7 instead of 2; `backupLocked()` is the store-queue body of `backup()`); `desktop/src/World/WorldStore.swift` (the open sequence takes a backup right after the migration marker is written and before the first migration, for an existing world only; a failure is logged and the migration runs anyway); `desktop/cli/Install.swift` and `desktop/cli/Commands.swift` (new `uninstall --delete-world` flag).
- Uninstall: `--delete-world` removes `world.db`, `world.db-wal`, `world.db-shm`, any `world.db.corrupt-*`, `world-status.json`, `world-migrating`, `world.lock` and the `backups` folder from `JEB_HOME`. There is no prompt. The default keeps the world and prints "kept Jeb's world; --delete-world removes it". `--purge` is unchanged and already covers these files.
- Tests:
  - W-B1 (world-test): a backup is due when none exists and after 1 day, not on the same day. Observes the boolean.
  - W-B2: with 9 dated backups, the 7 newest remain; a same-day backup replaces rather than adds. Observes the directory listing in the golden.
  - W-B3a: reopening an older database with the full migration list first writes a backup carrying the old `user_version` and rows, and the live file reaches the current version. Observes the backup file and the log.
  - W-B3b: when the backup cannot be written (`backups` is a regular file), the open still reaches ready and the failure is logged. Observes the outcome, `user_version` and the log.
  - W-B3c: a fresh home takes no backup. Observes the directory.
  - U1 to U3: goldens under `desktop/tests/golden/runtime/uninstall/` for keep (the kept note), `--delete-world` (a delete line per world file) and `--delete-world --purge` (purge lines only), all dry runs.

**3.2 Migration 5 and the world story API.** Built.

- Files: `desktop/src/World/WorldSchema.swift` (version 5, `migration5`, table names); `desktop/src/World/StoryStore.swift` (new; all story SQL lives here); `World.swift` thin entry points.
- Migration 5 drops the unused `townsfolk` table, its trigger and `local_name` (any rows are copied into `entity` with origin legacy) and creates:
  - `story_meta(k, v)`: theme, world seed, world epoch, bible and grammar versions.
  - `entity`: id `e` plus 12 hex; origin (director, local, addon, legacy); plugin; role (figure, place, thing); `name` (2 to 24 characters, write-once by trigger, `^[A-Za-z][A-Za-z .'-]{1,23}$`, unique ignoring case among live rows); `kind` (1 to 16, `^[a-z][a-z -]{0,15}$`); `look` (JSON with source, grammar and bible versions); `trait` (1 to 48, write-once); state (new, here, dormant, leaving, gone); anchor flag, days seen, timestamps. No caps.
  - `entity_current(entity_id, current_id, weight, since)`: the private link, read only by code, never by the ask builder.
  - `local_name(entity_id, name)`: for a later rename UI.
  - `current`: id, kind enum, strength in thousandths, half-life, born, fed, faded. No source column; the per-source-kind contribution is stored as enum-only rows in `current_share`, with `as_of` and `read_milli` on the current (migration 6, chunk 3.4).
  - `interpretation`: gist 1 to 48, by haiku or local, expires after 14 days.
  - `plant`: due window of 1 to 3 days, kind, optional target entity, payload up to 256 bytes of JSON, state (hidden, sprouted, dropped).
  - `story_beat`: day, time, duration, kind, who, place entity, cue, crowd, line (1 to 140), short (1 to 48), author, state (planned, shown, dropped), reason.
  - `story_log(day, at, summary 1 to 80)`, thinned to 200.
  - `story_thread`: one open at a time, by partial unique index.
  - `story_ask`: id, day, slot (am, pm, event), state (written, answered, declined, expired, local), tries.
  - `story_want`: wanted-art list.
  - `entity_archive`: archived summaries.
  - The text charset rule (printable ASCII without `@#` backtick `<>{}"\`, no URLs, no banned words) is enforced in Swift, not SQL.
- `World.newWorld()` (chunk 3.2, last item): backs up, then in one transaction empties the story tables and bumps `story_meta.world_epoch`; keeps Slack names, facts, connectors and job state. Jeb, Blue and the farm live in the mod store and are untouched. A "New world..." item in `desktop/src/StatusMenu.swift` calls it. It sits last in 3.2 because the story tables and `story_meta` exist only after migration 5 (owner ruling 2026-12-15).
- Tests (world-test, rows in `world-golden.txt`): W-M5 (4 to 5 on a fixture: table list, old tables gone, rows copied); W-M5b (CHECKs reject a bad role, name or kind: observes the error); W-E1 (name and trait write-once: the trigger aborts); W-E2 (unique ignoring case); W-E3 (state transitions); W-E4 (`entity_current` round trip); W-E5 (one open thread); W-E6 (interpretation and plant inserts); W-E7 (a database newer than the current version is left alone: 5 here, 6 after chunk 3.4); W-N1 (New world: observes database rows with the story tables empty and the others intact, the backup file and the epoch increment).

**3.3 Signals and currents.**

- Files: `JebSim/Story/Signals.swift` (new; the signal enum); `JebSim/Story/Currents.swift` (new; deterministic exponential fade per kind with half-lives as constants, feed and merge, birth when nothing matches, many-to-many links, a reinterpretation hook, per-source-kind contribution); `JebSim/Sim.swift` (`PlayerEvent.signal`); `desktop/src/World/StorySignals.swift` (new; the world adapter, which reads only anonymous kinds and counts and emits signals).
- Tests (JT):
  - CU1: strength after k half-lives matches golden numbers.
  - CU2: one signal feeds two currents; one current links to three entities.
  - CU3: a mirror over `Current` and `Signal` shows only enums, ids and numbers. This is the structural privacy test.
  - CU4: the same stream gives identical dump bytes.
  - CU5: signals derived from a world-test fixture whose Slack names and text contain marker strings produce a dump with no marker.
  - CU6: forgetting a source kind removes its contribution and the current then fades.

**3.4 Canon.** Files: `JebSim/Story/Canon.swift` (model and the `CanonStore` protocol; the world implements it from 3.2), `Plants.swift`, `Novelty.swift`, `Naming.swift` (the seeded name generator) and `JebSim/Data/Names/Appalachian.swift` (its theme tables) (all new). Tests (JT with an in-memory store, plus world-test):

- CA1: an entity becomes an anchor after 2 distinct days.
- CA2: a non-anchor unseen for 3 days goes leaving, then gone.
- CA3: interpretations expire at 14 days.
- CA4: plants are absent from user-facing snapshot fields and appear only in the inspector snapshot with spoilers on.
- CA5: a plant sprouts inside its due window, deterministically per seed.
- CA6: reinterpretation adds a gist and keeps the old one until it expires.
- CA7: world-test writes and reads canon (observes rows).
- NM1: a fixed seed, theme, role and id give the golden name; NM2: names match the entity name pattern and are unique ignoring case among live rows; NM3: a draw equal to a stored Slack name or a live name is skipped for the next draw; NM4: over 1,000 draws per role the output stays within the theme tables (no free text).

**3.5 StoryText and StoryGate.** Files: `JebSim/Story/StoryText.swift` (charsets, banned words, URL rule), `StoryGate.swift`, `JebSim/Data/StyleBible.swift` (version 1: on-stage density cap and the look and sprite allowlist). Gate rules:

1. the cue is free
2. every `who` is live
3. exactly one farewell per leaver
4. look or sprite is in the allowlist (an unknown look is dropped)
5. text fits via the Stage's TextFit (RoadStage: short line within two 30-character bubble lines; full line 140 or fewer)
6. a teaser names no entity and no time word
7. user-facing beats are past or present only
8. the safe-for-work denylist
9. on-stage density from the bible
10. priority: farewell, meet, thread, moment, setpiece, teaser

The gate applies to every origin. Tests (JT; observe `GateResult(admitted:[id], rejected:[(id, why)])`): G-T1 (charset vectors); G-T2 (the Swift banned list equals the contract fixture's list byte for byte); G-G1 to G-G10 (one per rule); G-G11 (identical proposals give identical results whether from Haiku, local or an add-on).

**3.6 Local director.** Files: `JebSim/Story/StoryLocal.swift` (new; works from currents and canon, with the novelty penalty, plants and the gated filler pool; seeded per theme, ask and day); `JebSim/Story/StorySystem.swift` (trips take beats from canon and fall back to filler). Tests (JT): L1 (a 7-day scripted player equals `story-golden.txt`); L2 (with no Haiku at all, every working day still gets beats); L3 (three days of identical currents repeat no gist within 14 days); L4 (every filler line passes the gate); L5 (empty canon and no signals reproduce the PR 2 sim-day golden); L6 (seed stability); L7 (catch-up mode uses the same code path).

**3.7 Spotlight, ask writer, cadence.**

- Files: `JebSim/Story/Spotlight.swift` (new; relevance-ranked cast, currents, recent canon and do-not-repeat gists, trimmed to the byte budget deterministically); `JebSim/Story/Cadence.swift` (new; working hours from the setting, default 8 to 17 on weekdays, stretched by the day's first and last activity; slots at start plus one third and two thirds of the span; at most 2 event asks with a 10-minute debounce; working hours only; one `ASKS_PER_DAY = 3` constant including retries; slot asks win; 15-minute deadline then local; Creative drops off means local immediately); `JebSim/Config/Limits.swift` (new); `desktop/src/World/StoryAsk.swift` (new; builds `StoryAsk`, which reads entity (never `local_name`), current, interpretation, story log, thread and meta, and writes `story-ask.json` through the existing private-write helper). The working-hours default is a key in `Defaults.swift` with a development override; the settings UI comes in PR 5.
- Tests: A1 (ask bytes equal the contract fixture); A2 (fill Slack names, local names and entity-current links with markers; `story-ask.json` contains none); A3 (a source scan of `StoryAsk.swift` and `Spotlight.swift` finds no `slack_name`, `local_name`, `entity_current` or `raw_fact`); A4 (oversize canon is trimmed to at most 6144 bytes deterministically); A5 (file mode 0600 and the ttl field); K1 (8 to 17 gives slots at 11:00 and 14:00); K2 (stretched hours); K3 (debounce); K4 (the 4th ask of a day is refused, retries included); K5 (off hours: no ask, a local beat instead); K6 (a weekend outside hours: no ask); K7 (Creative off: local immediately); K8 (at the cap, slot asks win over event asks).

**3.8 Mod side.**

- Files: `mod/hooks/story.ts` (new; versioned prompt sections Showrunner and Continuity; the prompt is the ask JSON verbatim plus rules: theme seeds and does not limit, safe for work, homage only, no lyrics, surprise; strict parse and validate; banned words; token cap 900; reply fields: summary, newcomers (no fixed count; role, kind, trait and look, never a name; the app names them with the generator), beats 1 to 4, departs, thread, interpretations, plants, wants); `mod/hooks/signals.ts` (a story ask through `askModel` with the default model, one retry with a reason token; `askModel` and the lock updates landed at the start of PR 3); `mod/hooks/register.tsx` (read `story-ask.json` through `readAppFile` and the path helper in `mod/hooks/flags.ts`; reserve from the story budget under the Creative drops switch; write the `story` store key as a ring of 3, 16 KiB at most; write `declined` after two failures); `mod/hooks/flags.ts` (the ask path). The locked tests for the signals exports (`drops.test.tsx`) and the guard export list (`guard.test.tsx`) are updated by the maintainer.
- Uninstall: `jebctl uninstall --delete-world` also removes `story-ask.json` (deferred from 3.1 by owner ruling). It never edits the shared plugin store: the `story` key's entries carry ask ids a fresh world does not have, so they are ignored (R2), and `--purge-farm` removes the whole store (owner ruling 2026-12-17).
- Reply shape (owner rulings 2026-12-17): the `story` key is `{"v":1,"ring":[...]}`, newest last, at most 3 entries and 16 KiB; an entry is a reply or `{"declined":true,"id":...,"v":1}`. A newcomer carries a reply-local `ref` (`n1` to `n9`) that a beat's `who` may use; lines name a newcomer by its kind, and its generated name reaches the model through the next ask's cast. The mod's story budget is `STORY_DAILY_CAP = 3` calls a day, reserved per attempt; the app never asks again for a slot.
- Tests (`story.test.tsx`): ST1 to ST5 (parse and validate vectors from the contract, including an unknown look dropped and an oversize reply rejected); SH1 (budget reserved per attempt); SH2 (a retry carries only the reason token); SH3 (timeout ends with nothing); SH4 (refusal ends with nothing); SH5 (two failures write `declined`); SH6 (prompt bytes are a function of the ask file only; no host reads); SH7 (the ring keeps 3 entries and at most 16 KiB); SH8 (no ask file, or one past its ttl, means no call); CP5 (the TypeScript banned list equals the contract).

**3.9 Reply intake and outage.** Files: `desktop/src/World/StoryReply.swift` (new; reads the `story` slice through `desktop/src/Store.swift`; strict and fail-closed; the ask id must match; names equal to a stored Slack name are rejected; replies become proposals that pass the gate and are applied to canon); `JebSim/Story/Director.swift` (new; arbitration between Haiku and local, the deadline, outage counting). Tests: R1 (a valid reply creates canon rows); R2 (an unknown or stale ask id is ignored); R3 (malformed or oversize goes to local); R4 (a name collision rejects the name and creates no entity); R5 (a missed deadline gives a local beat); R6 (three consecutive failing days set the inspector outage flag); R7 (no user-facing snapshot field changes on failure, compared with a local-only run); R8 (a duplicate reply is applied once).

**3.10 RoadStage renders story beats.** Files: `JebSim/Story/StorySystem.swift` (beats onto trips: arrival line, road line, wayside meet); `desktop/src/Road.swift`, `Cast.swift`, `FarmScene.swift` (figures use stock sprites chosen from the look; places are named, never drawn; setpiece crowds capped by bible density; bubbles use the short line); `Bench.swift` (fixtures with a `story` key); `desktop/src/fixtures/story-*.store.json` (new). Tests: the `runtime/story-beats` golden (print lines and bench step lines); `check.sh --render` on the new fixtures; `jebgates day all`; the L5 filler-path regression.

**3.11 Catch-up chapter.** Files: `JebSim/Story/CatchUp.swift` (new); the wake hook in `main.swift`. On launch or wake, a gap of 4 hours or more runs the local director headless over the gap on a fast-forwarded sim lane and produces one past-only chapter of at most 3 beats; a gap over 7 days gives one summary beat. Tests (JT): CC1 (a 3h59 gap gives none); CC2 (a 4-hour gap gives 1 to 3 beats, all dated before now); CC3 (an 8-day gap gives exactly one summary beat); CC4 (deterministic bytes).

**3.12 Storage bounds.** Files: `World/StoryStore.swift` with `thinStory(now:)` called from the existing thinning job. Gone entities older than 90 days become archive rows; the log keeps 200; interpretations 14 days; asks 30 days; over 50 MB raises a soft warning in the inspector snapshot. Tests: W-T1 to W-T4, observing database rows and the warning flag.

**3.13 StoryPlugin add-ons.** Files: `JebSim/Story/StoryPlugin.swift` (the protocol) and a test fixture plugin only. Add-ons never call Haiku; disabling one makes only its entities dormant; core cannot be disabled. Tests: P1 (proposals go through the gate); P2 (disable makes its entities dormant and leaves the rest untouched); P3 (no ask access, by construction: there is no API); P4 (re-enable returns dormant to here).

**3.14 Dev tools.** Files: `desktop/src/StoryInspector.swift` (new; dev-only window: currents, asks, outage, database size, plants; spoilers default off); time skip (sim-lane fast-forward, dev only); `desktop/src/DevRecord.swift` (new; entirely under `#if JEB_DEV_BUILD`, active only with `JEB_DEV=1` and `JEB_RECORD=1`; JSONL of player events and replies in a dev home; replay drives the manual clock); `desktop/src/build.sh` and `dev/run` (pass `-D JEB_DEV_BUILD` for dev builds only); `desktop/simtool/` (new, not shipped: `jebsim day <script>` and `jebsim play --days N --seed S` with a synthetic player and the local director). Tests: D1 (the universal release binary contains no recorder symbol or marker; a `nm`/strings check added to `dev/release/Steps.swift` or `check.sh`); D2 (a replay reproduces identical snapshot lines); D3 (`jebsim play --days 7 --seed 1` matches a golden); D4 (the inspector model defaults to spoilers off and hides plants); D5 (a source scan finds no network API in `DevRecord`).

**3.16 Random visitor easter egg.** A rare, unannounced cameo: a loud, larger-than-life wrestling-legend visitor (the Macho Man tribute the owner asked for) walks onto the stage, says one catchphrase-style line in a bubble and leaves. Nothing triggers it and nothing announces it: a once-per-sim-day draw from the seeded RNG (seeded per day, so goldens and replay stay deterministic; see the determinism decision in section 4) with a low probability, at most one visit a day and a cooldown of several days between visits. The visit never writes canon, never becomes an entity and is not shown in the inspector unless spoilers are on. Files: `JebSim/Story/EasterEggs.swift` (new; a small table of eggs, each with its odds, cooldown, sprite look and line pool, so later eggs are one row); `JebSim/Story/StorySystem.swift` (the daily draw); `desktop/src/Cast.swift` (the visitor figure from stock sprites); `JebSim/Data/StyleBible.swift` (its look on the allowlist). Lines pass StoryGate. Tests (JT): E1 (with a fixed seed the visit lands on the golden day and nowhere else in a 60-day run); E2 (no two visits fall inside the cooldown); E3 (over 10,000 seeded days the visit rate is within the set odds); E4 (every line in the pool passes the gate); E5 (a visit leaves canon, entities and the user-facing snapshot fields unchanged). Open: whether the visitor carries the real wrestler's name or only the catchphrase-style nod (the repo is public; section 10).

**3.15 Creative pins and locks.** Files: `creative/src/Config.swift` (pin `hooks/story.ts`, the contract fixture and `story.test.tsx`; lock `story.test.tsx`); `creative/brief.md` (the pinned list). Tests: `creative/tests/run.sh`, with a new hostile case where editing `story.ts` is rejected.

## 8. Later pull requests (scope only)

**PR 4: Slack write-path removal.** Retire the `slack.presence`, `slack.inbox` and `post.result` topics and `jeb.post@1`, which conflict with Jeb being read-only on Slack. Touches `desktop/src/ConnectorWire.swift`, Sanitize and its golden, ConnectorHost and its golden, `plugins/sim` (wire, live scenarios, `plugin.json`, its test) and `docs/design/connectors.md`. An unknown topic becomes `unknown_type`, tested the way an existing townsfolk fixture already is.

**PR 5: Onboarding.** A first-run flow, then the same choices in settings: sound on or off (the banner sound stays off until then), real-material sprites opt-in (off by default), working hours (replacing PR 3's defaults-only key), and the uninstall world choice explained. No story logic.

**PR 6: World Studio (design document first).**

- ValleyStage, a new pixel 2D Stage, with RoadStage kept as fallback.
- Regions as runtime data built from code blocks, with no fixed zones; depth layers plus place cuts; seeded kits; a calm camera.
- Canvas: every screen, one presence control; a bigger stage without fixed size presets.
- A prop grammar for every entity except Jeb and Blue, with old sprites as authored parts.
- Style bible version 2 and a checker using pixcheck masks: no text in parts, shape and palette caps, a symbol deny-list.
- Per-region motion budgets and set-piece bursts.
- Reduce Motion, Low Power and thermal state scale Stage presence; critical thermal means still frames; the simulation is unaffected.
- Seeded procedural render goldens in `check.sh --render`, so builder chapters cannot change output silently.
- JebSim content migration functions and per-version goldens; region dormancy and compaction (unvisited regions go dormant and compact to a seed).
- Studio role skill files: runtime Set, Prop and Sound; builder Art Director, Game Designer and Tech Artist; a Producer rule in code.

**PR 7: Later.** Avatar and real-material pipeline (raster, local, never sent to the model; stock sprites while the screen is shared or recorded); drops merged into the director; Haiku cost and cap optimization (owns `ASKS_PER_DAY`); a new native engine (SpriteKit or Metal); generated art fed by the wanted-art list; world export and import (maybe).

## 9. Risks

| # | Risk | Mitigation |
|---|---|---|
| R1 | Pinning needs a virtual clock first, so 2.1 changes code before it pins. | Keep the seam mechanical; run render, day all and full `check.sh` before and after it. |
| R2 | Hidden nondeterminism: dictionary order is randomized per process; `Calendar.current` and time-zone dependencies. | The P2 double run with a different hashing seed; the F2 lint; calendar injected. |
| R3 | A real module needs `public` across the JebSim surface, a second compile step and a per-architecture universal build; test runners that compile app files by path must link the library instead. | Shared `jebsim-lib.sh` helper; F3 checks the universal output. |
| R4 | `jebgates day` is tolerance-based on the real clock and cannot catch small timing drift. | The deterministic SD golden is the real pin. |
| R5 | Pinned and locked mod files (`signals.ts` and its tests) need maintainer edits for the generic `askModel`; without them chunk 3.8 is blocked. | Done at the start of PR 3: `askModel` (any model and effort, default Haiku) with the locked export lists updated. A user setting for model and effort is a later step. |
| R6 | A backup before migration is new behaviour and could slow first launch on a large database. | Measure in 3.1; backup is a single file copy. |
| R7 | The `story` key (16 KiB at most) joins a shared store file the terminal band also writes. | Ring of 3 with a hard size cap; SH7. |
| R8 | Cadence arithmetic: two slots plus two event asks is four, above the cap of three. | The cap always wins and slot asks take priority (K4, K8). |

## 10. Open

- **Stage size.** How large the ValleyStage canvas should be, and what "room to grow" means for it, stays open until the World Studio design document (PR 6).
- **Easter-egg visitor name (3.16).** Whether the random wrestling-legend visitor uses the real person's name or likeness, or only a catchphrase-style nod with no name or image. The repo is public, so the nod is the default until the owner decides.
- **Economy authority.** The economy stays computed by the mod for now. Moving authority from the mod to the app is a separate, later decision and pull request, to be made once JebSim's system registry has proven itself.
