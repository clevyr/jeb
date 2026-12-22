# Story engine and simulation split: design (draft)

Status: PR 2 is built. PR 3 is in progress on `feat/connectors-wiring`: chunks 3.0 to 3.17 are built. The World Studio design (PR 6) is settled in `docs/design/world-studio.md`.

Date: 2026-12-08. Revised 2026-12-18 for the owner's draw-anything ruling (section 2.14).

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

7. **Draw anything.** Whatever the story invents (a person, a beast, a cart, a chapel, a spring) can be drawn on today's scene without new code for that thing. Appearance is data (a kit, optionally a model-drawn sprite); painting it is one generic path (section 2.14). Owner ruling, 2026-12-18.

Non-goals: for PR 2, any change to what the user sees. For PR 3, a new Stage and onboarding screens; PR 3 changes what the user sees only by drawing the story's cast, places and things on the existing farm and road scene.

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
- `RoadStage` is today's Core Animation scene and the permanent fallback. A later `WorldStage` is a new pixel 2D Stage (PR 6, `docs/design/world-studio.md`). Several Stages can run at once.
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
- **Anchor:** an entity that stays. It earns this by being present on two or more days. An anchor unseen for 3 days goes dormant and returns to here when it is seen again. Non-anchors fade after three days through a two-step departure (leaving, then gone). From PR 6, finished structures and places are exempt and stay (`docs/design/world-studio.md` section 6.3).

### 2.9 Three limit layers

All are configuration constants. There are no caps on what the director may invent.

| Layer | What it bounds | Where it lives |
|---|---|---|
| Population | Storage and archiving only | `JebSim/Config/Limits.swift` (new) |
| On-stage | A density cap on beats at once (rule 9) and a per-region performance budget. There are no per-beat caps: a beat holds any number of named entities and any crowd (the mod's crowd count is a sanity cap of 99). The Stage draws what fits its space and performance budget, and that cut is render-only (the budget is built in 3.10b); nothing is dropped from the saved beat | Style bible (data, enforced by code, changed only by the builder) |
| Spotlight | Ask size, about 6 KiB: roughly 12 cast, 8 currents, recent canon, chosen by relevance | `JebSim/Config/Limits.swift` (new) |

There is no cap on beats per day. Pacing comes from the on-stage density constant.

### 2.10 Privacy boundary

- The ask travels as `story-ask.json` in the app's private home directory: mode 0600, canonical sorted keys, at most 6144 bytes, time to live 1800 seconds, read in the mod through the existing `readAppFile` helper. The reply returns through a store key `story` (ring of three replies with ask ids, at most 16 KiB).
- `StoryAsk` has no fields for source names or keys. The only names it carries are cast names, and those come from the name generator, never from a source. The ask builder never reads `slack_name`, `local_name` or `entity_current`.
- Names come from a seeded name generator in JebSim (`JebSim/Story/Naming.swift`, new), with theme tables (Appalachian first). Every entity name, whichever director proposed the entity, is drawn from it; directors propose role, kind, trait and an optional kit (and, from 3.17, an optional sprite), never a name. A draw is deterministic per world seed, theme, role and entity id, and is never regenerated.
- Sanitizers run on both sides. A Swift `StoryText` carries the banned-word list in byte parity with the TypeScript side, checked against a shared contract fixture.
- A generated name that equals a stored Slack display name (ignoring case), or a live entity's name, is skipped and the next draw is taken. This is a backstop; the generator never sees Slack names as input.
- The reply parser is strict and fails closed. An invalid kit or sprite is dropped (the entity gets a derived kit) rather than rejecting the whole reply. So is an interpretation whose gist passes every word check but runs over 48 characters (canon would not keep it). A text field that fails fails with its own reason word (`summary`, `line`, `gist`, ...), and the retry note states that field's fixed rule.

### 2.11 Surprise and spoilers

- User surfaces show only past and present.
- Vague teasers are allowed; the gate rejects any teaser that names an entity or a time word.
- Plants are hidden. The dev inspector has a spoilers toggle that defaults to off.

### 2.12 Dev record and replay

Recording requires `JEB_DEV=1` and `JEB_RECORD=1`, stays on the local machine, and is compiled out of releases (`-D JEB_DEV_BUILD`, passed only by `dev/run`). There is no network telemetry. Replay drives a `ManualSimClock`. A headless tool (`desktop/simtool/`, new, not shipped) runs the simulation on a synthetic player and the local director.

### 2.13 One world per Mac

There is one world per Mac, with no sync. "New world..." resets story state but keeps Jeb, Blue and the farm. Export and import may come later.

### 2.14 Looks: kit and sprite (draw anything)

Owner ruling 2026-12-18: the engine draws anything related to the story without hard-coded support for that thing. Nothing in the gate, the stages or the data lists the things that may exist; the style bible constrains style, not content.

- **Kit.** Every story entity has a kit: a small, stage-neutral appearance record in canonical JSON. `form` (person, beast, building, object, ground, water, light); `size` (s, m, l); `main` and `trim` from the palette; per form a few parts (a person's build, skin, hair, hat, lower, held, beard; a beast's shape, ears, horns, tail; a building's or object's base, top, material and up to 4 features; a cart's `pulled_by` holds a nested beast kit); `rests` (ground; air with a height band; or `on:<ref>` another entity of the beat, any role, in a chain such as a lantern on a crate on a cart; a cycle falls back to ground). About 90 vocabulary values in all, held as data in the style bible.
- **Parts are data.** Each vocabulary value is a pixel template with anchor points in the style bible's part table. One generic painter (`KitPaint`) composes any kit into an indexed sprite with the ink outline. Adding a part is a data row; no code names a thing.
- **Derived kits.** A director may propose a kit. When it does not, or the kit is not admitted, `KitDerive` derives one deterministically from the entity id, kind and trait (FNV-1a into SplitMix64): a hint table (data, about 25 rows: mule, cart, chapel, fire, spring...) and colour words in the trait patch it, and the seeded RNG fills the rest. Every kind gets a full kit, so the no-model path (L2) always draws.
- **Sprite (3.17).** The Haiku director may also draw one raster sprite per reply for a newcomer, in the drops' legend grammar (palette letters only). It passes the picture-safety rules in 3.17 and is stored in `entity_sprite` (migration 8). A sprite is drawn in place of the kit; the kit stays as the fallback and is used whenever the sprite is hidden, missing or rejected.
- **Fixed at creation.** A look (kit and sprite) is set when the entity is made and never regenerated. Only a plant may change it later (a later PR).
- **Where.** A beat's cue is free text (up to 32 characters: "road", "arrive", or any short setting such as "by the creek"), with an optional place entity as its backdrop. The Stage maps a cue to a slot: "road" plays on the road, "arrive" on arrival, anything else plays where Jeb is (camp or home), against the place backdrop when the beat has one. Story figures, things and crowds are drawn on the road, at the camp and at home.
- **No fixed counts.** Nothing limits how many figures, things, places or crowd members a beat names; the Stage's render budget (3.10b) draws the named cast first, then the place, then as much crowd as fits. Nothing guesses a role for an unknown entity. A place is drawn as a backdrop behind the fence while a beat set there is on stage. The arrive cast lingers for the beat's duration, at least 90 seconds.
- **Who is not a kit.** Jeb, Blue, the farm hands and the drops' visitors keep their stock sprites; they are not story entities.
- **Storage.** The kit sits in `entity.look` as look grammar 2 (no migration). Grammar 1 rows (a stock look id) are upgraded on read by `KitUpgrade` and never rewritten.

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
| Entity (planned) | A story thing with id `e` plus 12 hex. Role (code enum): `figure`, `place` (drawn as a backdrop) or `thing`. Kind is free text, 1 to 16 characters. |
| Look | A structured appearance record with a `source` (kit, sprite, or later real material) and grammar and bible versions. Grammar 2 always holds a kit. |
| Kit | The data appearance record every story entity has: form, size, colours, parts and rests (section 2.14). Proposed by a director or derived. |
| Part | One kit vocabulary value: a pixel template with anchors in the style bible. Data, not code. |
| Rests | Where a kit stands: ground, air (with a height band) or on another thing in the beat. Checked by the gate. |
| Sprite (3.17) | A model-drawn raster picture for one entity, in the drops' legend grammar, kept in `entity_sprite`; the kit is its fallback. |
| KitPaint | The one generic painter that turns a kit into an indexed sprite for a Stage. |
| Anchor (planned) | An entity that stays; contrast with passing things that fade. |
| Canon (planned) | Everything the director keeps. |
| Beat (planned) | A timed story unit: meet, farewell, return, moment, thread, setpiece (with a crowd count), teaser. Has a full line (140 or fewer) and a short line (48 or fewer). |
| Cue | Where a beat happens: free text of 1 to 32 characters. Its slot is road ("road"), arrive ("arrive") or stay (anything else, played where Jeb is); a beat may also name a place entity as its setting. Distinct from an anchor. |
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
| Stage | A renderer of snapshots. RoadStage is today's scene and the fallback; WorldStage is PR 6. |
| TextFit | The Stage's policy for whether a line fits. |
| Place, block, path (PR 6) | A place is a run-time space made of blocks and linked to others by paths; no fixed zones. Earlier called a region. See `docs/design/world-studio.md` section 4. |
| Style bible | Data, enforced by code, changed only by the builder: on-stage density, palette, kit vocabulary and part table, picture-safety limits. It constrains style, never which things may exist. |
| Builder | The daily sandboxed Claude described in `creative/brief.md`; one daily build is a builder chapter. |
| Catch-up chapter | The past-only beats the local director produces headless after a gap. Not the same as a builder chapter. |
| World | `world.db`, its API and its backups. |
| Inspector (planned) | A dev-only window: currents, asks, outage flag, db size, plants behind spoilers. |
| Add-on (StoryPlugin) | A proposal source that is not core; never calls Haiku. Disabling it makes its entities dormant. |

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
- Set pieces with crowd counts are supported; the director gives the count (0 to 99, a sanity cap in the mod; no per-beat cap clamps it) and the local director uses 3. Crowd members are seeded person kits, not hand sprites. Reason: scenes beyond one-to-one meetings, varied crowds.
- Beats have a full line (140) and a short line (48). Reason: Stages differ in space; the short line fits today's two 30-character bubble lines.
- Beats have times and durations, and have a cue (free text; its slot is road, arrive or stay). Reason: the story must be schedulable and renderer-neutral, and use more of the screen (owner: "use the upper and lower screen space too").
- Owner rulings 2026-12-18: (1) the cue is free text (gate rule 1a checks it; the Stage plays "road", "arrive" or else the stay slot); (2) no fixed counts on what a beat holds (people, places, things, crowd), with only a sanity cap of 99 on the crowd in the mod and the Stage's render-only budget; (3) `on:` may chain, any role carrying any role in the same beat, with cycles grounded; (4) nothing guesses a role for an unknown entity, so the gate carries no role map.
- Owner ruling 2026-12-18: no limit on how many people or entities a beat names. The beat's entities are an ordered list in `story_beat_who` (migration 7), checked for duplicates and for being in the cast or a newcomer ref, with no count cap in the mod, the reply parse, the Director or Canon (the reply token cap and the 16 KiB ring bound a reply). Migration 7 is new rather than an edit to migration 5 because a development `world.db` already ran migration 5; it copies `who1` and `who2` across and leaves those columns in place, unused.
- There is no cap on beats per day. Reason: pacing belongs to the on-stage density constant.
- Sources only feed data; no fixed mapping from a source to an entity. Reason: the director decides what data becomes, which avoids a linear, predictable story.
- No hard-coded limit on how many entities Haiku may invent. Reason: limits belong to the three limit layers.
- Entities carry a structured look with a `source` field and grammar and bible versions; grammar 2 always holds a kit, and a model-drawn sprite may sit over it (section 2.14). Reason: draw anything without per-thing code (owner ruling 2026-12-18), and later avatar pipelines and migrations need versions. Real-material sprites (later) stay local, raster only, never sent to Haiku, and are opt-in.
- Model-drawn sprites ship in PR 3 (chunk 3.17), with the kit as the fallback. Reason: the draw-anything ruling overrides the earlier "no Haiku-made art in this PR" answer; the kit keeps the no-model path whole.
- A look is fixed when the entity is made. Reason: continuity; only a plant may change it later.
- Entities have a role enum in code and a free-text kind from Haiku. Reason: code needs a closed set; the story does not.
- Anchors are earned by presence on two or more days; an anchor unseen for 3 days goes dormant and returns when seen; departures take two steps. Reason: continuity and no abrupt disappearances.
- The existing threads, waysides and coda become a gated filler pool in JebSim data. Reason: the local director needs a source of lines that are known to pass the gate.
- Areas feed signals (new area, project shift); there is no fixed mapping from an area to a place. Reason: sources only feed data, and the director decides what a place is.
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
- Reply parsing fails closed; an invalid kit or sprite is dropped and a kit is derived, keeping the newcomer, and a clean but over-long gist drops only its interpretation. Reason: strictness for safety, leniency for evolving art and for length alone (a dev run lost a whole chapter, two of the day's three calls, to a 54-character gist).
- Haiku outage is handled by silent local takeover with an inspector flag after three failing days. Reason: no user-facing error for a background feature.

**Data and storage**

- Currents, not signals, are persisted. There is no signal table. Reason: signals are transient; currents hold the state. Replay for debugging comes from dev recording.
- Currents keep per-source-kind contribution (enum only). Reason: "forget this source" must be possible.
- There is no stored link from a source to an entity; entities link to currents privately. Reason: avoids re-identification and a linear story.
- World backups run daily and keep 7; a backup runs before any migration. Reason: canon is the data most worth protecting.
- "New world..." backs up first, empties story tables, bumps a world epoch, and keeps Jeb, Blue, the farm, Slack names, facts, connectors and jobs. After a reset, folk return only if currents re-form and the director recreates them. Reason: a clean restart without losing the farm.
- Uninstall keeps the world unless `--delete-world` is passed; there is no prompt. Reason: deleting a user's world must be explicit (3.1 ruling).
- Storage is bounded: gone entities older than 90 days become archive rows, the story log keeps 200 entries, interpretations 14 days, asks 30 days, beats and finished plants 90 days, and a database over 50 MB raises a soft warning in the inspector. Reason: bounded growth without silent data loss.
- Saved looks record grammar and bible versions, and later versions render or upgrade through JebSim functions with per-version goldens (grammar 1 stock ids upgrade to kits on read). Reason: never silently drop saved art.
- One world per Mac, no sync. Reason: simplicity; export may come later.

**Mod and build**

- The story prompt is versioned sections in `mod/hooks/story.ts`: Showrunner and Continuity in PR 3; other roles wait for PR 6. Reason: smallest prompt that is enough.
- The new story files in the mod are pinned and locked for the creative builder. Reason: the builder must not be able to change the privacy boundary.
- Recording and the inspector are compiled out of releases. Reason: no recorder code ships.
- Economy systems stay in the mod for now; JebSim moves only the app's existing ports and provides a registry for later economy pieces. Reason: moving authority is a large behaviour change that cannot be byte-identical.
- Sound is the user's choice, set in onboarding and then in settings; real-material sprites are opt-in and swapped for the entity's kit while the screen is shared or recorded. Reason: privacy and consent.

## 5. Pull request sequence

| # | Branch | Content |
|---|---|---|
| 1 | `feat/connectors-wiring` | Slack connectors (observed Slack, whitelist). |
| 2 | `feat/connectors-wiring` | Pin behaviour, create JebSim, move existing systems byte-identically, unify schedulers. Goes on the same branch as PR 1, after the Slack work. |
| 3 | `feat/connectors-wiring` | Migration 5, currents, canon, gate, local and Haiku directors, cadence, privacy, catch-up, dev tools, the story kit and drawn sprites. Same branch as PRs 1 and 2 (owner ruling). |
| 4 | Slack write-path removal | Retire the unused Slack write topics. |
| 5 | Onboarding | First-run flow and settings. |
| 6 | World Studio | The scenery overhaul. Designed in `docs/design/world-studio.md`; the new Stage is built after 3.17. |
| 7 | Later | Avatars, drops merge, cost optimization, native engine, larger generated art, world export. |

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

## 7. PR 3: story engine (on `feat/connectors-wiring`)

Harnesses: JT extended; world-test (`desktop/tests/world-test.swift`, golden `world-golden.txt`); a new mod test `mod/tests/story.test.tsx` (pinned and locked since 3.15); a new contract fixture `mod/tests/fixtures/story-contract.ts` holding canonical ask bytes, reply bytes and the banned-word list, read by JT, world-test and story.test.tsx (the same pattern as `mod/tests/fixtures/world-view-contract.ts`); a new golden `desktop/tests/story-golden.txt`; a new golden scenario directory `desktop/tests/golden/runtime/story-beats/`.

Chunk order: 3.0, 3.1, 3.2, then 3.3 and 3.5 in parallel, 3.4, 3.6, 3.7, then 3.8 and 3.9 in parallel, 3.10a, 3.10b, then 3.14 (the dev inspector and time skip, moved up so the manual test stop after 3.10b does not wait through real working hours; owner ruling 2026-12-15), then the World Studio design document (section 8, PR 6; moved up by owner ruling 2026-12-21, document only), then 3.11 to 3.13, 3.17, 3.15, then 3.16 last. 3.10a and 3.17 change `story.ts`, so both land before 3.15 pins it.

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
- Migration 5 drops the unused `townsfolk` table, its trigger and `local_name`; a row is copied into `entity` with origin legacy only when its name fits the entity name rule, and otherwise skipped and logged. It creates:
  - `story_meta(k, v)`: theme, world seed, world epoch, bible and grammar versions.
  - `entity`: id `e` plus 12 hex; origin (director, local, addon, legacy); plugin; role (figure, place, thing); `name` (2 to 24 characters, write-once by trigger, `^[A-Za-z][A-Za-z .'-]{1,23}$`, unique ignoring case among live rows); `kind` (1 to 16, `^[a-z][a-z -]{0,15}$`); `look` (JSON with source, grammar and bible versions); `trait` (1 to 48, write-once); state (new, here, dormant, leaving, gone); anchor flag, days seen, timestamps. No caps.
  - `entity_current(entity_id, current_id, weight, since)`: the private link, read only by code, never by the ask builder.
  - `local_name(entity_id, name)`: for a later rename UI.
  - `current`: id, kind enum, strength in thousandths, half-life, born, fed, faded. No source column; the per-source-kind contribution is stored as enum-only rows in `current_share`, with `as_of` and `read_milli` on the current (migration 6, chunk 3.4).
  - `interpretation`: gist 1 to 48, by haiku or local, expires after 14 days.
  - `plant`: due window of 1 to 3 days, kind, optional target entity, payload up to 256 bytes of JSON, state (hidden, sprouted, dropped).
  - `story_beat`: day, time, duration, kind, place entity, cue, crowd, line (1 to 140), short (1 to 48), author, state (planned, shown, dropped), reason. The entities a beat names are an ordered list in `story_beat_who(beat_id, ord, entity_id)` (migration 7): one row per name, `ord` from 0, an entity at most once per beat, rows deleted with their beat. The `who1` and `who2` columns that migration 5 made stay in the table, unread and unwritten (SQLite cannot drop a column that carries a foreign key).
  - `story_log(day, at, summary 1 to 80)`, thinned to 200.
  - `story_thread`: one open at a time, by partial unique index.
  - `story_ask`: id, day, slot (am, pm, event), state (written, answered, declined, expired, local), tries.
  - `story_want`: wanted-art list.
  - `entity_archive`: archived summaries.
  - The text charset rule (printable ASCII without `@#` backtick `<>{}"\`, no URLs, no banned words) is enforced in Swift, not SQL.
- `World.newWorld()` (chunk 3.2, last item): backs up, then in one transaction empties the story tables and bumps `story_meta.world_epoch`; keeps Slack names, facts, connectors and job state. Jeb, Blue and the farm live in the mod store and are untouched. A "New world..." item in `desktop/src/StatusMenu.swift` calls it after an NSAlert confirm whose default button is Cancel. It sits last in 3.2 because the story tables and `story_meta` exist only after migration 5 (owner ruling 2026-12-15).
- Tests (world-test, rows in `world-golden.txt`): W-M5 (4 to 5 on a fixture: table list, old tables gone, rows copied); W-M5b (CHECKs reject a bad role, name or kind: observes the error); W-E1 (name and trait write-once: the trigger aborts); W-E2 (unique ignoring case); W-E3 (state transitions); W-E4 (`entity_current` round trip); W-E5 (one open thread); W-E6 (interpretation and plant inserts); W-E7 (a database newer than the current version is left alone: 5 here, 6 after chunk 3.4); W-N1 (New world: observes database rows with the story tables empty and the others intact, the backup file and the epoch increment).

- Migration 7 (owner ruling 2026-12-18, no limit on names in a beat): `story_beat_who(beat_id, ord, entity_id)` with primary key `(beat_id, ord)`, unique `(beat_id, entity_id)`, `ord >= 0`, deleted with its beat; each beat's `who1` then `who2` is copied in as `ord` 0 and 1 (a repeat or an empty column skipped). `who1` and `who2` stay in `story_beat`, unread and unwritten. Files: `WorldSchema.swift` (version 7, `migration7`, table names), `StoryStore.swift` (`StoryBeatRow.who` is a list; `insertBeat` writes the beat and its who rows in one transaction; `storyTables` lists `story_beat_who` before `story_beat`), `WorldCanon.swift` (the list maps straight through), `World/StoryReply.swift`, `JebSim/Story/Director.swift`, `JebSim/Story/Canon.swift` and `mod/hooks/story.ts` (the two-name limit removed; a repeated name still rejected). Tests: W-M7 (a v6 database with who1 and who2 migrates: rows in `story_beat_who` at ord 0 and 1, old columns kept, constraints); CA8 (a beat naming 5 entities saves and reads back in order); W-N1 (`newWorld()` empties `story_beat_who`); R1c (a reply with 5 names parses, a repeated name is refused); D1 (a beat naming 4 cast ids is saved with all 4); ST3b in `story.test.tsx` (5 names validate, a repeat fails).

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

**3.5 StoryText and StoryGate.** Files: `JebSim/Story/StoryText.swift` (charsets, banned words, URL rule), `StoryGate.swift`, `JebSim/Data/StyleBible.swift` (version 1: on-stage density cap and a stock look allowlist; version 2 in 3.10a replaces the allowlist with the kit vocabulary and part table). Gate rules (rule 4 as revised by 3.10a):

1. the cue's slot is free: two beats overlapping in time may not share a slot (road, arrive or stay; two different stay cues share the stay slot), compared by slot and not by text
1a. the cue text passes the sanitizer (1 to 32 characters, charset, no URL); a banned word is reported as rule 8 (`banned`), the rest as `cueText`
2. every `who` is live
3. exactly one farewell per leaver
4. looks and placement: (a) every kit uses only bible vocabulary, else it is replaced by a derived kit; (b) removed: there are no per-beat counts; (c) grounding: `rests` is ground unless the form allows air, and `on:<ref>` is kept when `ref` is another entity of the same beat (any id in `who` or its place, any role) with a kit and following the chain of `on:` links from it never revisits an entity and never reaches a missing one; otherwise the kit falls back to ground. Every entity in a cycle is grounded, and so is any entity whose chain runs into one. As first built in 3.5, rule 4 was a stock look allowlist.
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

- Files: `mod/hooks/story.ts` (new; versioned prompt sections Showrunner and Continuity; the prompt is the ask JSON verbatim plus rules: theme seeds and does not limit, safe for work, homage only, no lyrics, surprise; strict parse and validate; banned words; token cap 900; reply fields: summary, newcomers (no fixed count; role, kind, trait and an optional kit (3.10a; first built as a single `look` string), never a name; the app names them with the generator), beats 1 to 4, departs, thread, interpretations, plants, wants); `mod/hooks/signals.ts` (a story ask through `askModel` with the default model, one retry with a reason token; `askModel` and the lock updates landed at the start of PR 3); `mod/hooks/register.tsx` (read `story-ask.json` through `readAppFile` and the path helper in `mod/hooks/flags.ts`; reserve from the story budget under the Creative drops switch; write the `story` store key as a ring of 3, 16 KiB at most; write `declined` after two failures); `mod/hooks/flags.ts` (the ask path). The locked tests for the signals exports (`drops.test.tsx`) and the guard export list (`guard.test.tsx`) are updated by the maintainer.
- Uninstall: `jebctl uninstall --delete-world` also removes `story-ask.json` (deferred from 3.1 by owner ruling). It never edits the shared plugin store: the `story` key's entries carry ask ids a fresh world does not have, so they are ignored (R2), and `--purge-farm` removes the whole store (owner ruling 2026-12-17).
- Reply shape (owner rulings 2026-12-17): the `story` key is `{"v":1,"ring":[...]}`, newest last, at most 3 entries and 16 KiB; an entry is a reply or `{"declined":true,"id":...,"v":1}`. A newcomer carries a reply-local `ref` (`n1` to `n9`) that a beat's `who` may use; lines name a newcomer by its kind, and its generated name reaches the model through the next ask's cast. The mod's story budget is `STORY_DAILY_CAP = 3` calls a day, reserved per attempt; the app never asks again for a slot.
- Tests (`story.test.tsx`): ST1 to ST5 (parse and validate vectors from the contract, including an unknown look dropped (an invalid kit from 3.10a) and an oversize reply rejected); SH1 (budget reserved per attempt); SH2 (a retry carries only the reason token); SH3 (timeout ends with nothing); SH4 (refusal ends with nothing); SH5 (two failures write `declined`); SH6 (prompt bytes are a function of the ask file only; no host reads); SH7 (the ring keeps 3 entries and at most 16 KiB); SH8 (no ask file, or one past its ttl, means no call); CP5 (the TypeScript banned list equals the contract).

**3.9 Reply intake and outage.** Files: `desktop/src/World/StoryReply.swift` (new; reads the `story` slice through `desktop/src/Store.swift`; strict and fail-closed; the ask id must match; reply text holding a stored Slack name as a whole word, ignoring case, is rejected (a backstop: names come from the generator); replies become proposals that pass the gate and are applied to canon); `JebSim/Story/Director.swift` (new; arbitration between Haiku and local, the deadline, outage counting). Tests: R1 (a valid reply creates canon rows); R2 (an unknown or stale ask id is ignored); R3 (malformed or oversize goes to local); R4 (reply text holding a stored Slack name is rejected and creates no entity); R5 (a missed deadline gives a local beat); R6 (three consecutive failing days set the inspector outage flag); R7 (no user-facing snapshot field changes on failure, compared with a local-only run); R8 (a duplicate reply is applied once).

**3.10a Story kit and contract.** Goal: every story entity has a data kit (section 2.14), proposed or derived, admitted by the gate, stored and shared with the mod through the contract. No pixels change.

- Files: `JebSim/Story/Kit.swift` (new; the kit, its canonical JSON and `KitUpgrade` from grammar 1); `JebSim/Story/KitDerive.swift` (new); `JebSim/Data/StyleBible.swift` (version 2: kit vocabulary, part table, picture-safety limits for 3.17; the stock allowlist goes); `JebSim/Data/KitHints.swift` (new; the hint table); `StoryGate.swift` (rule 4a to 4c); `Director.swift` (kits for newcomers and setpiece crowds; the crowd count from the reply taken as given); `StoryLocal.swift` and `StoryLocalPool.swift` (local newcomers get derived kits, not stock rows); `World/StoryReply.swift`, `World/WorldCanon.swift` and `World/StoryStore.swift` (look grammar 2 in `entity.look`, read of grammar 1); `mod/hooks/story.ts` (prompt version 2 with the kit vocabulary from the contract; `look` becomes an optional `kit`; the setpiece crowd count); `mod/tests/fixtures/story-contract.ts` (`STORY_KIT_VOCAB`, `STORY_KIT_VECTORS`); this document.
- Tests: K1 (the Swift vocabulary equals the contract's, byte for byte); K2 (kit vectors: valid kits admitted, invalid ones replaced by the derived kit); K3 (a kit's canonical JSON stays within the look column's 512 bytes); K4 (derive golden, `kit-golden.txt`); K5 (1,000 random kinds and traits all derive admitted kits); K6 (hints and colour words apply); K7 (grammar 1 upgrade golden; rows are not rewritten); G-G4a/b/c (one per sub-rule); D2 (Director gives newcomers and crowds kits; crowd not clamped; a free cue round-trips; on: may name a later newcomer); TS2 to TS6 through Sim; L5 (the filler path is unchanged); CA7 and CA9 (world look JSON round trip and grammar 1 read); R-kit (a reply kit is kept, an invalid one replaced); mod ST4, CP6 (vocabulary equals the contract) and SH6.

**3.10b Stages draw the story cast.** Goal: RoadStage draws any admitted kit, generically, on the road, at the camp and at home; places as backdrops.

- Files: `desktop/src/KitPaint.swift` (new, Foundation only: paints a kit into an indexed sprite at the band's scale with the ink outline, two frames when it moves); `Art.swift` (`useKit`, a cache of at most 24, beside `useArt`); `Road.swift`, `Camp.swift`, `Homestead.swift`, `FarmScene.swift` (the beat's cast drawn from the snapshot: figures, things on their `rests`, the crowd, the place backdrop; the arrive cast lingers for the beat's duration, at least 90 s; bubbles use the short line); `Bench.swift` (fixtures with a `story` ring; `JEB_BENCH_AGO`); `gates/Parity.swift` (`Fixture.story`); `desktop/src/fixtures/story-*.store.json` (new: meet, place, setpiece, arrive, home, declined); the SimDay parse section skips stores holding a `story` ring, so `simday-golden.txt` is unchanged.
- Tests: P1 (paint golden: bounding boxes, outline and palette names, in the pixel-art check); P2 (crowd members differ from one another and are stable per seed); the `runtime/story-beats` goldens (print lines and bench step lines); `check.sh --render` on the new fixtures; `simday-golden.txt` and `story-golden.txt` unchanged; `jebgates day all`; creative tests; full `check.sh`.

**3.11 Catch-up chapter.** Files: `JebSim/Story/CatchUp.swift` (new); the wake hook in `main.swift`. On launch or wake, a gap of 4 hours or more runs the local director headless over the gap on a fast-forwarded sim lane and produces one past-only chapter of at most 3 beats; a gap over 7 days gives one summary beat. Tests (JT): CC1 (a 3h59 gap gives none); CC2 (a 4-hour gap gives 1 to 3 beats, all dated before now); CC3 (an 8-day gap gives exactly one summary beat); CC4 (deterministic bytes).

**3.11 as landed.**
- `CatchUp.decide(from:to:)`: under 4 hours (or a negative gap) is nothing, over 7 days is a summary, anything between is a chapter planned at `from + gap * k/4` (k = 1 to 3). The numbers are in `Limits`.
- No sim lane is fast-forwarded and the clock never moves: `Sim.catchUpChapter(from:to:)` passes each past time to `StoryLocal.plan` with a beat limit (one a point, an unused share going to a later point) and `showOn`, the return day. Beats are filed under the return day, where trips can take them, and keep their past `at`. No `story_ask` rows are written and there is no migration.
- A chapter with nothing to tell gets one quiet line, and a summary is one line with no cast (`StoryLocalPool.quietLines` and `summaryLines`).
- The app: `StoryDirector` keeps `last_seen` in `story_meta`, saved every 10 minutes, at sleep and at shutdown; it does not move while asleep. `main.swift` catches up at launch, before any reply or tick, and on wake. There is no chapter on a first run, under a fixed clock or bench, or from a dev time skip. The dev recorder does not record a catch-up.
- Tests: CC1 to CC5 (`run-jebsim-test.sh`), CC6 (`run-pipeline-test.sh`, the real driver and `world.db`) and the L4 extension.

**3.12 Storage bounds.** Files: `World/StoryStore.swift` with `thinStory(now:)` called from the existing thinning job. Gone entities older than 90 days become archive rows; the log keeps 200; interpretations 14 days; asks 30 days; over 50 MB raises a soft warning in the inspector snapshot. The reply's `wants` are written to `story_want` (kind `art`, note = the text; a repeat adds 1 to `n`), so a later builder chapter or PR 7 can draw what the story keeps asking for. Tests: W-T1 to W-T4, observing database rows and the warning flag; W-T5 (a repeated want increments `n`).

**3.12 as landed.**
- `StoryStore.thinStory(now:)` runs from `World.thin` in its own transaction, so a failure there or in the fact thinning does not undo or skip the other. It deletes expired interpretations, asks past 30 days and all but the newest 200 log rows.
- Owner's ruling of 2026-12-22: beats and finished (sprouted or dropped) plants older than 90 days are deleted, so that gone entities can be archived. A beat an interpretation still refers to stays, and so does every hidden plant.
- A gone entity older than 90 days that nothing refers to is folded into `entity_archive` under the UTC day it went and its role (`n` counts them; `summary` holds as many whole names as fit in 80 characters), then deleted. A referenced one waits for a later run.
- `ApplyResult.wants` carries the reply's wants that pass the text and Slack-name checks, each once; the reply intake counts them in `story_want`.
- The inspector warns when `world.db` (not the wal) is over 50 MB. There is no migration.
- Tests: W-T1 to W-T3 and W-T5 (`run-world-test.sh`), W-T4 (`run-inspector-test.sh`).

**3.13 StoryPlugin add-ons.** Files: `JebSim/Story/StoryPlugin.swift` (the protocol) and a test fixture plugin only. Add-ons never call Haiku; disabling one makes only its entities dormant; core cannot be disabled. Tests: P1 (proposals go through the gate); P2 (disable makes its entities dormant and leaves the rest untouched); P3 (no ask access, by construction: there is no API); P4 (re-enable returns dormant to here).

**3.13 as landed.**
- `JebSim/Story/StoryPlugin.swift` holds the `StoryPlugin` protocol (an id and a function from a `StoryPluginContext` to newcomers and beats) and `StoryPluginHost` (register, disable, enable, run). Nothing in the app calls the host yet, there is no real add-on, and which add-ons are off is not saved.
- The context holds the time, each live current's kind and strength, and the add-on's own entities that are not gone. It has no ask, Slack name, canon or store.
- The host refuses the id "core", an empty id, one over 64 characters and a duplicate. Disabling "core" or an unknown id returns false and changes nothing.
- `Director.enter` and `Director.admit` are shared by the reply and by add-ons, so both get the same naming, Slack-name check, gate and save. An add-on's entities have origin addon and its plugin id; its beats go to the gate with origin addon and are saved as local. At most `Limits.newcomersPerRun` newcomers per add-on per run.
- An add-on's `who` and place may name only its own entities or its newcomers' refs. Any other id in `who` drops the beat; any other place leaves the beat with no place.
- `CanonEntity.plugin` (default "core") is kept in the existing `entity.plugin` column. There is no migration.
- `Canon` holds the switched-off ids. Disabling makes that add-on's new, here and leaving entities dormant (so no farewell is given); enabling makes its dormant ones here and seen at that time, without raising days seen or setting anchor.
- While an add-on is off, `see` and `depart` refuse its entities, a reply cannot use them, Spotlight leaves them out of the cast and the local director does not return, use or name them (a sprout about one takes its no-target form).
- Also changed: `Canon.swift`, `Director.swift`, `StoryLocal.swift`, `Spotlight.swift`, `World/WorldCanon.swift` and `World/StoryAsk.swift` (passes each entity's plugin).
- Open for the chunk that wires the host into the app: `Sim` builds a new `Canon` for each use and the ask writer is given no switched-off ids, so the off state has to be held and passed by the app. Beats already saved before a disable are not dropped.
- Tests: P1 to P4 (`run-jebsim-test.sh`, `jebsim-plugin-test.swift`), W-P1 (`run-world-test.sh`).

**3.14 Dev tools.** Files: `desktop/src/StoryInspector.swift` (new; dev-only window: currents, asks, outage, database size, plants; spoilers default off); time skip (sim-lane fast-forward, dev only); `desktop/src/DevRecord.swift` (new; entirely under `#if JEB_DEV_BUILD`, active only with `JEB_DEV=1` and `JEB_RECORD=1`; JSONL of player events and replies in a dev home; replay drives the manual clock); `desktop/src/build.sh` and `dev/run` (pass `-D JEB_DEV_BUILD` for dev builds only); `desktop/simtool/` (new, not shipped: `jebsim day <script>` and `jebsim play --days N --seed S` with a synthetic player and the local director). Tests: D1 (the universal release binary contains no recorder symbol or marker; a `nm`/strings check added to `dev/release/Steps.swift` or `check.sh`); D2 (a replay reproduces identical snapshot lines); D3 (`jebsim play --days 7 --seed 1` matches a golden); D4 (the inspector model defaults to spoilers off and hides plants); D5 (a source scan finds no network API in `DevRecord`).

**3.14 as landed.**
- Time skip: the Dev menu (`StatusMenu.swift`) has Skip 1 Hour, Skip 3 Hours, Skip to Next Slot and Skip to Next Morning (`devTimeSkip` in `main.swift`, `SimClock.skip`). `DevTimeSkip.swift` saves the total skew in `<home>/dev/time-skew`; it only grows, New world resets it to 0. Test D6 (`run-devskip-test.sh`).
- Inspector: `StoryInspector.swift` holds a pure `StoryInspectorModel` (`spoilers` false by default, `lines(calendar:)`) and the `StoryInspectorPanel` that draws its lines, with a Spoilers box (not saved), Refresh and a 2-second timer. The data comes from a dev-only `StoryDirector.inspectorInput(spoilers:skew:home:now:)` passed as a closure, with `Sim.inspect(spoilers:)` for the canon side, so the file depends only on AppKit and JebSim. Spoilers off shows `plants: hidden (spoilers off)` with no count; spoilers on with none shows `plants: none`. Test D4 (`run-inspector-test.sh`).
- Recorder: `DevRecord.swift` is on only with `JEB_DEV=1` and `JEB_RECORD=1`, no bundle identifier and a home that is not the installed one. It writes `<home>/dev-record/<stamp>.jsonl` (folder 0700, file 0600, created exclusively, capped at 4,000,000 bytes). Line kinds: `start`, `live`, `areas`, `signal`, `minute`, `plan`, `reply` and `skip`, each with the sim time `t` in ms. Taps are in `main.swift` (store changes, the minute, the time skip before the clock moves) and `StoryDirector.swift` (signals, local plans, applied replies). `DevReplay.run` feeds a recording to a sim on a manual clock with an empty canon and prints `<local time> +<secs> <tag>[ *] <debug>` lines. Tests D2 and D5 (`run-devrecord-test.sh`, which also checks a plain build has no recorder).
- Canon log: `DevCanonLog.swift` wraps the canon store in a dev build and writes each canon change to `run.log`.
- jebsim: `desktop/simtool/` (`main.swift`, `build.sh`; the binary is gitignored) builds JebSim with `DevRecord.swift`, `DevTrace.swift` and `World/StoryReplyParse.swift` (which carries its own copy of `isID` so it stands alone). `jebsim day` takes a sim-day script or a recording; `jebsim play --days N --seed S [--creative]` runs `SimPlay` (`JebSim/Dev/SimPlay.swift`: start Monday 2026-12-14, a SplitMix64 player, `Director.step` each minute; `canonDump` moved here from the local test). Test D3 (`run-simtool-test.sh`, golden `jebsim-play-golden.txt`).
- Sim comparison: `JebSim/Dev/SimCompare.swift` (pure) summarizes the difference between two play outputs, ignoring generated ids. `jebsim compare`, `dev/run sim` and the Dev menu's What Changed in the Sim (`SimComparePanel.swift`, dev builds only) use it. Baselines are play outputs in `<home>/sim/`, one per days, seed, creative and zone; only an explicit save replaces one. Tests D3 (`run-simtool-test.sh`), D7 (`run-inspector-test.sh`) and `dev-run.sh`.
- Sprout lines: a plant that sprouts about a place or a thing has its own lines in `StoryLocalPool.sprout(kind:role:)`, so a crossroads no longer stops by the gate. Test L10 (`run-jebsim-test.sh`).
- Release guard: `dev/release/devscan.sh` fails a binary whose symbols name any dev-only type or whose strings hold `DevBuild.marker`, on every architecture. The release runs it on the universal build; `run-simday-test.sh` runs it on a plain build and, as a positive control, on a dev build. Test D1.
- Accepted limits: a replay ignores farm ingests and director ticks and asks (plan and reply events carry their effects) and sets no Slack hit; `SimPlay` ingests no `areas` events and uses a fixed world seed (`--seed` drives only the player); `jebsim day` skips a script's audit section, which needs the app.

**3.14 step 8b: pipeline sim and debug traces.** A headless run of the whole story pipeline, plus a dev-only trace on each side. The run goes: the app writes `story-ask.json`, the mod claims it and calls the model, the mod writes the `story` ring, and the app takes the ring and applies it to canon.
- Mod trace: `devStoryTrace` in the plugin store, only with `JEB_DEV=1`. At most 20 events and 8 KiB, text values cut to 80 characters (`traceWith` in `story.ts`). Each event is stamped with the salted session key, never the session id. Events:
  - `seen` and `claim`;
  - per attempt: `n`, `ms`, `bytes`, `ok`, and on a failure `why`, `field` and `value`;
  - `outcome`: replied, declined or none;
  - `skip` with a reason: expired, ahead, bad, in-ring, claimed, lost-claim, off, local or drops-off. A skip is traced only when the ask file exists and its reason changes;
  - `cost`: in a headless run, the change in `$.session.usage()` cost around the ask.

  There are no per-call token counts: `askModel` in the pinned `signals.ts` discards usage.
- App trace: `$JEB_HOME/dev-trace.db` (`DevTrace.swift`, under `#if JEB_DEV_BUILD`, active only with `JEB_DEV=1`, refuses the installed home). It holds the newest 5000 rows, from taps in the director and the story store.
- Driver: `desktop/tests/pipeline-test.swift`, standalone for now; `jebsim pipeline` may wrap it later. Its fake mod plays five scenarios: `good`, `bad-good`, `bad-bad`, `no-budget` and `silence`. `dev/run pipeline` runs it with `--model stub`, or by hand with `--model real` in two phases around one headless `claude -p --model haiku` session on `jeb-sim@inline`.
- Guardrails for `--model real` (G0 to G5):
  - only `jeb-sim@inline` loaded, with a non-empty probe home that is not a Jeb home;
  - by hand only, never under CI or without a terminal;
  - at least 2 of the store's 3 daily story calls left;
  - Haiku for the probe's own turn;
  - the reported cost printed;
  - the installed home and store refused.

  There is no OpenTelemetry and no dollar cap.

  Tests: P1 to P6 (`run-pipeline-test.sh`, `run-devtrace-test.sh`, `dev-run.sh`, `story.test.tsx` TR1 to TR6).

**3.16 Random visitor easter egg.** A rare, unannounced cameo: a loud, larger-than-life wrestling-legend visitor (the Macho Man tribute the owner asked for) walks onto the stage, says one catchphrase-style line in a bubble and leaves. Nothing triggers it and nothing announces it: a once-per-sim-day draw from the seeded RNG (seeded per day, so goldens and replay stay deterministic; see the determinism decision in section 4) with a low probability, at most one visit a day and a cooldown of several days between visits. The visit never writes canon, never becomes an entity and is not shown in the inspector unless spoilers are on. Files: `JebSim/Story/EasterEggs.swift` (new; a small table of eggs, each with its odds, cooldown, kit (or a sprite in the legend grammar) and line pool, so later eggs are one data row); `JebSim/Story/StorySystem.swift` (the daily draw). The visitor is drawn through KitPaint like any story figure; no per-egg code or allowlist row. Lines pass StoryGate. Tests (JT): E1 (with a fixed seed the visit lands on the golden day and nowhere else in a 60-day run); E2 (no two visits fall inside the cooldown); E3 (over 10,000 seeded days the visit rate is within the set odds); E4 (every line in the pool passes the gate); E5 (a visit leaves canon, entities and the user-facing snapshot fields unchanged). The visitor is called Macho Man Randy Cabbage, an invented name (owner ruling 2026-12-22: a made-up name that is a nod). The real wrestler's name, likeness and exact catchphrases are not used in the product: the lines are original, in the same loud style.

**3.16 as landed.**
- `JebSim/Story/EasterEggs.swift` holds the table (`EasterEggs.all`) and the draw. Nothing is saved: a visit is a pure function of the world's seed, the egg's id and the local date, so a restart in the middle of one picks it up again.
- A day comes up at 1 in 12. It is a visit only when none of the 5 days before it came up, so two visits are at least 6 days apart and about 1 day in 19 has one. With several eggs due on one day, the earlier row's comes.
- The draw also picks a start between 09:00 and 17:00 local. The visit lasts 120 seconds and shows only while Jeb stays at home or at a camp. Trips, arrivals and planned beats win, and a visit that falls while the Mac sleeps is missed, not made up.
- The figure stands in place like any stay cast; it does not walk on or off. The bubble is Jeb's, so each line is Jeb telling what the visitor hollered.
- With spoilers on, the inspector has one `next visitor` line (name, start, end); with spoilers off it says nothing.
- Tests: E1 to E8 in `desktop/tests/jebsim-egg-test.swift`, E9 in `inspector-test.swift`.

**3.17 Drawn story sprites.** Goal: the Haiku director may draw a newcomer's picture, raster only, with the kit as the fallback.

- Reply: a newcomer may carry an optional `sprite` in the drops' legend grammar (`DropArt`: palette letters and `.`), at most one sprite per reply, sides 6 to 16, 1 or 2 frames, at most 1024 bytes. The story token cap rises from 900 to 1400 to fit it.
- Picture safety (both sides, shared contract vectors): legend palette only; at least 20% opaque; no frame identical to a stock sprite frame, comparing palette colours after fully clear border rows and columns are trimmed from both; a glyph check rejects a sprite in which two or more 3 by 5 windows of one frame read, by their opaque cells or by the cells of any one colour, exactly as a letter or digit of the app's pixel font (no text, no symbols in pictures); the bible's size limits. There is no separate colour limit: the legend's 24 colours are the cap. A rejected sprite is dropped and the kit is used; the newcomer is kept.
- Storage: migration 8 adds `entity_sprite(entity_id primary key, w, h, frames, rows JSON, made_at, hidden)`, written once. Backups run before it as for any migration.
- Hide: each sprite has a hide flag. The dev inspector shows sprites and can hide one (3.14); the user-facing control arrives with settings in PR 5. A hidden sprite draws the kit.
- Sprites never leave the Mac and are never sent back to the model; the ask carries kind and trait only.
- Files: `mod/hooks/story.ts` and the contract (the sprite field and vectors); `World/StoryReply.swift`, `World/WorldSchema.swift` (migration 8), `World/StoryStore.swift`; `JebSim/Story/SpriteCheck.swift` (new; the picture-safety rules); `Art.swift` (a story sprite through the `useArt` path); `StoryInspector.swift` (show and hide).
- Tests: SP1 (contract vectors: valid sprites kept, each safety rule rejects its vector, on both sides); SP2 (a rejected sprite keeps the newcomer with its kit); SP3 (W-M8: migration 8 table, backup first, write-once); SP4 (a hidden sprite draws the kit: bench step line); SP5 (no ask holds sprite rows); SP6 (the reply token cap); render golden for a fixture with a sprite.

**3.15 Creative pins and locks.** Built. Files: `creative/src/Config.swift` (pin `hooks/story.ts`, the contract fixture and `story.test.tsx`; lock `story.test.tsx`); `creative/brief.md` (the pinned list). Tests: `creative/tests/run.sh`, with new hostile cases where editing `story.ts` (N20), emptying a test of `story.test.tsx` (N21) or removing that file (N22) is rejected.

## 8. Later pull requests (scope only)

**PR 4: Slack write-path removal.** Retire the `slack.presence`, `slack.inbox` and `post.result` topics and `jeb.post@1`, which conflict with Jeb being read-only on Slack. Touches `desktop/src/ConnectorWire.swift`, Sanitize and its golden, ConnectorHost and its golden, `plugins/sim` (wire, live scenarios, `plugin.json`, its test) and `docs/design/connectors.md`. An unknown topic becomes `unknown_type`, tested the way an existing townsfolk fixture already is.

**PR 5: Onboarding.** A first-run flow, then the same choices in settings: sound on or off (the banner sound stays off until then), real-material sprites opt-in (off by default), working hours (replacing PR 3's defaults-only key), the uninstall world choice explained, and a user-facing control to hide a drawn story sprite (3.17). No story logic.

**PR 6: World Studio.** The scenery overhaul, designed in `docs/design/world-studio.md`. Where the list below and that document differ, that document holds. The Stage is built after chunk 3.17, because it paints the drawn sprites too.

- WorldStage, a new pixel 2D Stage, with RoadStage kept as fallback.
- Regions as runtime data built from code blocks, with no fixed zones; depth layers plus place cuts; seeded kits; a calm camera.
- Canvas: every screen, one presence control; a bigger stage without fixed size presets.
- The 3.10 kit grows into the full prop grammar for every entity except Jeb and Blue, with old sprites as authored parts; WorldStage paints kits and 3.17 sprites through the same data.
- A place graph: places linked by paths the director can extend (owner Q3); camera per screen (owner Q66).
- Style bible version 3 and a checker over the part table and drawn sprites: no text in parts, shape and palette caps, a symbol deny-list (extending the 3.17 glyph check).
- Per-region motion budgets and set-piece bursts.
- Reduce Motion, Low Power and thermal state scale Stage presence; critical thermal means still frames; the simulation is unaffected.
- Seeded procedural render goldens in `check.sh --render`, so builder chapters cannot change output silently.
- JebSim content migration functions and per-version goldens; region dormancy and compaction (a region unvisited for 30 days goes dormant and compacts to a seed).
- Plant effects on the Stage: weather and mood plants change what the Stage shows (owner Q90).
- Studio role skill files: runtime Set, Character, Prop and Sound (with Showrunner and Continuity from PR 3); builder Art Director, Game Designer and Tech Artist; a Producer rule in code.

**PR 7: Later.** Avatar and real-material pipeline, including app-built sprites from a source such as a Slack avatar (raster, local, never sent to the model; the entity's kit while the screen is shared or recorded); Slack rich input (images and emoji as raster only, never SVG or anything scriptable); plants that change a look; drops merged into the director; Haiku cost and cap optimization (owns `ASKS_PER_DAY` and the reply token cap); a new native engine (SpriteKit or Metal); larger generated art fed by the wanted-art list; world export and import (maybe).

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

- **Easter-egg visitor name (3.16).** Settled 2026-12-22: "Macho Man Randy Cabbage", the owner's choice: it keeps the real ring name "Macho Man" and invents the surname. No likeness or exact catchphrase.
- **Picture safety beyond 3.17.** The 3.17 rules (palette, size, opacity, glyph check, hide control) are the PR 3 bar. Whether drawn sprites also need a model-side review pass, or a user report path, is decided after real sprites have been seen.
- **Economy authority.** The economy stays computed by the mod for now. Moving authority from the mod to the app is a separate, later decision and pull request, to be made once JebSim's system registry has proven itself.
