# Engine: simulation and Stages

Status: Built. Written in chunk 2.0 of the simulation split (PR 2) as the target shape, and updated in chunk 2.10 to what was built. Chunk numbers say where each piece arrived. The plan, chunk by chunk, is in `docs/design/story-engine.md` section 6.

Date: 2026-12-11, updated 2026-12-14. Section 13 and the limit constants in section 7 added 2026-12-15 (chunk 3.0): they describe PR 3 and are planned, not built.

Terms are defined in [glossary.md](glossary.md). Paths are relative to the repository root. Files marked **(new, PR 3)** do not exist yet.

## 1. Why there is an engine

The desktop app decides what happens on the farm and the road (the story, the lead, looks, holidays) and draws it. Before the split both halves lived in the same files: story rules called AppKit text wrapping, the scene owned the clock, and the environment was read wherever it was needed. The split separates them:

- **JebSim** decides what happens. It is deterministic and has no pixels.
- **Stages** draw what JebSim says. They own pixels, frame timing and text-fit policy.

The split changes no behaviour. Every chunk is checked against a byte-identical golden (section 9).

## 2. The JebSim boundary

JebSim is a separate Swift module in `desktop/src/JebSim/` (chunk 2.3), built as a static library plus a `.swiftmodule` and linked into the app. Because it is a real module, the compiler enforces the boundary: JebSim code cannot reach app code, and app code reaches JebSim only through `public` declarations.

JebSim may import Foundation and nothing else: no AppKit, QuartzCore, Metal or SQLite.

What belongs in JebSim:

- Rules: story and trips, lead selection, unlocks and looks, almanac (day flags, night hour, moon phase), holidays, festival, and the filler pool.
- Data tables: threads, waysides, coda, reasons, goodbyes and place names.
- Snapshot and event types that Stages read.
- The SimClock protocol, the manual clock and the system clock. `SystemSimClock` owns a RunLoop timer, so it sits in `JebSim/Core/SimClock.swift` between `sim-lint:system-clock-begin` and `sim-lint:system-clock-end` comments, the one region the lint lets use `Date()`, `Timer` and `RunLoop`. The app installs it; nothing else in JebSim calls it.
- The system registry and its data tables (section 12), and the pure sim-day driver and sections shared by Bench and the JebSim test (`JebSim/Dev`).

What stays in the app:

- Everything that draws: `FarmScene.swift`, `Homestead.swift`, `Strip.swift`, `Cast.swift` (the sprite side), `Art.swift`, banners and the Broadcast Window.
- Everything that touches the system: reading the store, `story.json` on disk (`StoryStateFile.swift`), `world.db`, the environment (`AppConfig.swift`), the local calendar (`FarmCalendar.swift`, `HolidayNow.swift`), the menu and windows.

When a JebSim rule needs something from the outside (a time, a file, a measurement), the app passes it in through a protocol or a config value. JebSim never reaches out for it.

## 3. Determinism rules

Given the same config, seed, clock and player events, JebSim produces the same bytes. Goldens, replay and headless runs depend on this.

Inside JebSim:

1. **No `Date()`.** Time comes from the injected SimClock (`clock.now`).
2. **No `Calendar.current` or `TimeZone.current`.** The calendar and time zone are injected through the clock (`clock.calendar`).
3. **No environment.** No `ProcessInfo`, no `env[...]`. The app parses variables once (`AppConfig`, chunk 2.9) and hands JebSim a `SimConfig`.
4. **No `FileManager` and no file IO.** Persistence goes through the `StoryStateStore` protocol; the app's implementation writes `story.json`.
5. **No `Timer` or `RunLoop`.** Scheduling goes through the SimClock.
6. **No dependence on dictionary or set order.** Swift randomizes hash order per process. Iterate sorted keys, or use arrays.
7. **Seeded randomness only.** Seeds are FNV-1a 64 of a stable string, fed to SplitMix64. Render-only randomness (a Stage's sparkle) stays in the Stage and never feeds back.

A lint in the JebSim test runner enforces rules 1 to 5 by grep (test F2, chunk 2.3), skipping only the system clock's marked region. Rule 6 is checked by running the sim-day golden twice with different hashing seeds (test P2, chunk 2.1).

## 4. SimClock

One injected time source and deadline scheduler (`JebSim/Core/SimClock.swift`, chunks 2.1 to 2.5). It replaced three schedulers:

| Before | Where it was | Now |
|---|---|---|
| Story's one-shot timer at the next deadline | `Story.reschedule` in `desktop/src/Story.swift` | A keyed wake on the `sim` lane, set by `StorySystem` |
| `SceneClock` (scene-time callbacks, frozen while paused) | `desktop/src/FarmScene.swift` | Still `SceneClock` in `FarmScene.swift`, now a facade over a `stage:<n>` lane |
| The 60-second app tick | `App.every(60)` in `desktop/src/main.swift` | `simClock.recurring(every: 60, lane: .sim, phase: 60)` in `main.swift`, same phase |

Two small app timers (hand-off and relayout) stay outside the sim as app housekeeping.

**Lanes.**

- `sim`: never paused. The story keeps advancing while the scene is hidden or paused.
- `stage:<id>`: pausable. While paused, remaining time is frozen; on resume a wake fires after the time it still had left.

**API.** `now`, `calendar`, `schedule(at:lane:key:_:) -> SimToken`, `schedule(after:lane:key:_:)` (in the lane's own time), `recurring(every:lane:phase:_:)`, `cancel(_:)`, `cancel(key:lane:)`, `cancel(lane:)`, `pause(_:)`, `resume(_:)`. Scheduling with a key that already has a wake replaces it.

**Implementations.**

- `SystemSimClock` (JebSim, in the lint-exempt region; installed by the app): one RunLoop timer for the earliest wake across lanes, with per-lane tolerance (sim 0.05 s, stage 0.03 s, matching today).
- `ManualSimClock` (JebSim): `advance(to:)` fires every due wake in `(at, seq)` order. Used by tests, the sim-day golden and replay.

`JEB_NOW` and `JEB_HOUR` keep their meaning: they fix the system clock's time and hour for fixture renders. `AppConfig` parses them once; under `JEB_NOW` the system clock drops only one-shot sim wakes. `JEB_SIMDAY` swaps in a manual clock.

## 5. Flow: player to Stage

The player (the user) is present only as activity data. Nothing in the scene is clickable.

```
store file, areas, farm view          (app reads them)
        |
        v
  PlayerEvent stream  ---->  Sim.ingest(_:)          (JebSim)
                                   |
                         systems run at SimClock wakes
                                   |
                                   v
                        SimSnapshot  +  SimEvent      (JebSim)
                                   |
             +---------------------+----------------------+
             v                     v                      v
        RoadStage            Broadcast Window       Probe, logStats   (app)
```

- **PlayerEvent** cases in PR 2: `live` (session records), `areas`, `farm` (the mod's farm view) and `minute` (the app tick). PR 3 adds anonymous signals from the world store.
- **Sim** (`JebSim/Sim.swift`, chunk 2.8): `Sim(clock:config:stateStore:textFit:registry:)` (the registry defaults to the built-in systems), `ingest(_:)`, `tick()`, `snapshot(isNight:) -> SimSnapshot`, `onEvent(_:)` (any number of subscribers). `main.swift` owns the one Sim (`makeSim()` in `Story.swift`); a scene gets a `SnapshotProvider` and passes its own night flag, which it rebuilds only at the minute tick.
- **SimSnapshot** is immutable: `now`, `story` (a `StoryView`), `farm` (a `FarmSnapshot` with the registered systems filled), `areas`, `records`, `debug`, `holidays`. Every reader pulls the same snapshot, so the scene, the Broadcast Window and the stats line cannot disagree. Frame-clock fields (stitches, stars, the lead's clock, trucks) stay in the scene, because they follow each scene's own frame clock.
- **SimEvent** tells subscribers that something changed, so they can pull a new snapshot instead of polling. PR 2 has one case, `storyChanged`.
- **TextFit**: the sim asks the active Stage whether a line fits. It never measures pixels. RoadStage answers with today's 30-character bubble wrap.

The sim emits progress, phase and meaning (who is on stage, what they are doing, which line they say). The Stage turns that into layers, sprites and frames.

## 6. Stages

A Stage renders snapshots. Several can run at once.

- **RoadStage** is today's Core Animation scene above the Dock, and the permanent fallback. In PR 2 it is the existing `FarmScene` code, fed from the snapshot.
- **WorldStage** is a later pixel 2D Stage (PR 6, World Studio). It must be able to replace RoadStage without touching JebSim.

A Stage owns its frame clock (its `stage:<id>` lane), its frame-rate strategy and its text-fit policy. It never decides story outcomes.

## 7. Three limit layers

All three are configuration constants. None caps what a director may invent. The values are placeholders until PR 3 sets them.

| Layer | What it bounds | Where it lives | Value |
|---|---|---|---|
| Population | Storage and archiving only | `JebSim/Config/Limits.swift` **(new, PR 3)** | Placeholder |
| On-stage | Per-region performance budget plus a density cap | Style bible (data, enforced by code, changed only by the builder) | Placeholder |
| Spotlight | Ask size, about 6 KiB: roughly 12 cast, 8 currents, recent canon | `JebSim/Config/Limits.swift` **(new, PR 3)** | Placeholder |

There is no cap on beats per day. Pacing comes from the on-stage density constant.

**Limit constants (PR 3).** They arrive in chunks 3.2 to 3.12; rows marked planned are not confirmed as built. Values marked placeholder are not fixed by the design and are tuned later; the rest are settled in `docs/design/story-engine.md` section 4.

| Name | Value | Layer | Where it lives |
|---|---|---|---|
| Ask byte budget | 6144 bytes | Spotlight | `JebSim/Config/Limits.swift` (planned) |
| Spotlight cast | about 12 entities (placeholder) | Spotlight | `JebSim/Config/Limits.swift` (planned) |
| Spotlight currents | 8 | Spotlight | `JebSim/Config/Limits.swift` (planned) |
| `ASKS_PER_DAY` | 3, retries included | Spotlight (cadence) | `JebSim/Config/Limits.swift` (planned) |
| Event asks per day | at most 2 | Spotlight (cadence) | `JebSim/Config/Limits.swift` (planned) |
| Event ask debounce | 10 minutes | Spotlight (cadence) | `JebSim/Config/Limits.swift` (planned) |
| Ask deadline | 15 minutes, then local | Spotlight (cadence) | `JebSim/Config/Limits.swift` (planned) |
| Ask time to live | 1800 seconds | Spotlight | `JebSim/Config/Limits.swift` (planned) |
| Reply ring | 3 replies, 16 KiB at most | Spotlight | `JebSim/Config/Limits.swift` (planned) |
| Interpretations kept | 14 days | Population | `JebSim/Story/Canon.swift` and `World/StoryStore.swift` (`interpretationLife`, and a CHECK in `World/WorldSchema.swift`) |
| Story log kept | 200 entries | Population | `JebSim/Config/Limits.swift` |
| Asks kept | 30 days | Population | `JebSim/Config/Limits.swift` |
| Gone to archive | 90 days | Population | `JebSim/Config/Limits.swift` |
| Beats and finished plants kept | 90 days | Population | `JebSim/Config/Limits.swift` |
| Database soft warning | 50 MB | Population | `JebSim/Config/Limits.swift` |
| Non-anchor fade | 3 days | Population | `JebSim/Config/Limits.swift` (planned) |
| Anchor presence | 2 or more days | Population | `JebSim/Config/Limits.swift` (planned) |
| Catch-up gap | 4 hours or more, at most 3 beats; over 7 days, one summary beat | Population | `JebSim/Config/Limits.swift` |
| Full line | 140 characters | Spotlight (text) | `JebSim/Config/Limits.swift` (planned) |
| Short line | 48 characters | Spotlight (text) | `JebSim/Config/Limits.swift` (planned) |
| Interpretation gist | 48 characters | Spotlight (text) | `JebSim/Config/Limits.swift` (planned) |
| On-stage density cap | TBD (placeholder) | On-stage | Style bible, `JebSim/Data/StyleBible.swift` (planned) |
| Population cap on entities | none | Population | Not capped; only archiving bounds storage |
| Working hours | 8 to 17 on weekdays (slots at 11:00 and 14:00) | Cadence | `Defaults.swift` key (planned) |

The population layer bounds storage only, so its rows are retention windows, not limits on what a director may invent.

## 8. One world per Mac

There is one world per Mac (`world.db`, its API and its backups), with no sync between Macs. "New world..." (PR 3) resets story state but keeps Jeb, Blue and the farm. Export and import may come later.

## 9. Testing the engine

| Seam | What it is | What it observes |
|---|---|---|
| Sim-day golden (SD), chunk 2.1 | Bench mode `JEB_SIMDAY=<script.json>`: a manual clock, scripted store snapshots, advance to each next wake. Runner `desktop/tests/run-simday-test.sh`, golden `desktop/tests/simday-golden.txt`. Fixed time zone and locale. | Stdout bytes |
| JebSim unit harness (JT), chunk 2.3 | `desktop/tests/run-jebsim-test.sh`: plain `swiftc`, no XCTest, PASS/FAIL lines, linked against the prebuilt library. From 2.6 it also runs the SD scripts headless against the same golden. | PASS/FAIL lines and bytes |
| Existing gates | `check.sh --render`, `jebgates day all`, `jebgates smoke`, full `check.sh` goldens | As today |

`jebgates day` runs on the real clock and is tolerance-based, so it cannot catch small drift. The SD golden is the real pin.

## 10. Performance

Filled in by chunk 2.2 (baseline) and re-measured in chunk 2.10. A regression is a fail when CPU or wakes per minute rise more than 10% over the baseline, beyond measured noise.

Baseline: 2026-12-11, chunk 2.1 build (`JebDesktop.dev`), Apple silicon, one screen. CPU is the app's share of one core over the run; the median is given with the range in brackets.

| Run | Runs | CPU | Wakes per minute | Resident memory | Layers animated |
|---|---|---|---|---|---|
| none | 12 | - (WindowServer 0 to 10%) | - | - | - |
| several | 6 | 0.26% (0.18 to 0.40) | 5.6 (1.2 to 7.5) | 45 to 61 MB (footprint 23 to 27 MB) | 68 to 71 |
| one-idle | 6 | 0.05% (0.02 to 0.07) | 1.2 (1.2 to 1.2) | 45 to 54 MB (footprint 16 MB) | 18 to 20 |
| three-busy | 3 | 0.17% (0.15 to 0.20) | 8.8 (3.8 to 11.2) | 50 MB (footprint 16 to 17 MB) | 19 to 22 |

One-idle and three-busy were re-measured on 2026-12-14 with the screen unlocked, after runs on 2026-12-11 paused when the screen locked. One-idle combines one valid run from 2026-12-11 with five from 2026-12-14. A run that paused for any reason, including a store upgrade on first launch, is left out.

Re-measured in chunk 2.10: 2026-12-14, the chunk 2.9 build (`cb4cb64`, `JebDesktop.dev`), same machine and method. Three runs (two one-idle, one three-busy) logged no stats line, because the desktop was covered for the whole run; they have no wake count and are left out.

| Run | Runs | CPU | Wakes per minute | Resident memory | Layers animated |
|---|---|---|---|---|---|
| several | 6 | 0.22% (0.10 to 0.45) | 2.5 (0.0 to 6.2) | 49 to 59 MB (footprint 23 to 25 MB) | 68 to 73 |
| one-idle | 4 | 0.05% (0.05 to 0.05) | 1.2 (1.2 to 1.2) | 43 to 50 MB (footprint 16 MB) | 18 to 20 |
| three-busy | 2 | 0.11% (0.07 to 0.15) | 7.5 (6.2 to 8.8) | 50 MB (footprint 17 MB) | 19 |

No regression: every median is at or below the baseline's. The one high run (several, 0.45%) came while WindowServer was at 20%, with the Mac in use. Wakes per minute count the scene clock only while the scene is in view, so `several` (in view 7 to 48 s of 48) varies with how much of the desktop showed.

Method: `desktop/src/perf.sh` runs `dev/m.sh` in alternation, a run without the app (`none`) then a run with it, 40 seconds each after an 8-second settle: six pairs against the real store (`several`), six against a scratch store with one idle session (`one-idle`), three against one with three busy sessions (`three-busy`), the scratch stores driven by `jebgates fake`. `BIN=./JebDesktop.dev` measures a development build. Each line gives the app's CPU, WindowServer's CPU, resident memory and footprint, wakes per minute (the first screen's scene-clock fires plus the story's wakes, from the stats line the app logs on exit), and the layer count. The screen must stay awake and unlocked for the whole run: `JEB_NO_PAUSE` turns off only the occlusion pause, and `m.sh` marks a run in which the app paused as `INVALID`. Results go to `desktop/src/meas/p3.txt` (not tracked).

Drawn story sprites (chunk 3.17): 2026-12-22, a full road stage (14 walking figures) drawn by `Strip.storyCast`, offscreen with CARenderer at 60 Hz, as 14 different kits (persons and beasts, 3,631 pixels in all) and as 14 different 16x16 two-frame sprites of 24 colours (the largest a sprite can be, 4,536 pixels with outlines). 24 rounds of 2 seconds each, the order reversed every other round; the median is given with the range in brackets. This is a scratch harness over the app's own drawing code, so the figures are not comparable with the whole-app runs above.

| Stage | Runs | Render CPU | Process CPU | Build one picture |
|---|---|---|---|---|
| empty | 24 | 0.14% (0.08 to 0.19) | 0.56% (0.42 to 0.93) | - |
| kits | 24 | 0.43% (0.36 to 0.56) | 1.03% (0.79 to 1.51) | 169 us |
| sprites | 24 | 0.42% (0.34 to 0.61) | 0.85% (0.76 to 1.20) | 74 us |

Within the target of 10% over kits: round by round, sprites over kits has a median of 1.03 for render CPU (quartiles 0.82 to 1.12) and 0.91 for process CPU (0.76 to 1.03). The Mac was busy during the run (load average 5 to 12), so the noise is wide.

The cast as one picture (2026-12-22): the table above is from before this change, when every figure had its own layer and animation. `Strip.storyCast` now composes everyone in front of the fence into one two-frame picture on one layer (`CastPaint` in `KitPaint.swift`); the place stays its own layer behind the fence. Same harness and stage, the old build and the new one run in the order old, new, new, old, 3 rounds of 2 seconds each time; each cell gives the medians of the two runs.

| Stage | Render CPU, before | Render CPU, after | Process CPU, before | Process CPU, after |
|---|---|---|---|---|
| empty | 0.10%, 0.10% | 0.09%, 0.10% | 0.44%, 0.46% | 0.42%, 0.45% |
| kits | 0.30%, 0.38% | 0.20%, 0.21% | 0.74%, 0.82% | 0.65%, 0.72% |
| sprites | 0.28%, 0.35% | 0.21%, 0.21% | 0.65%, 0.77% | 0.58%, 0.57% |

Layers and animations for that stage went from 14 to 1. The redraws stay at one per 0.4 s step. Putting a new 14-figure cast on stage, its figures already painted, takes about 0.4 ms of the main thread, once per scene.

## 11. File map

The layout PR 2 built. Chunk numbers say where each piece arrived.

```
desktop/src/
  JebSim/                       Foundation only, static library + .swiftmodule
    build.sh                    builds the library (per architecture when universal)   2.3
    Sim.swift                   Sim facade, PlayerEvent, SimEvent, SimSnapshot          2.8
    Core/
      SimClock.swift            protocol, lanes, ManualSimClock, SystemSimClock         2.1 -> 2.5
      TextFit.swift             protocol; Stages implement it                           2.6
      SystemRegistry.swift      the registered farm systems, run in order               2.7
      DateKey.swift             'YYYY-MM-DD' of a moment in a given calendar            2.6
    Config/
      SimConfig.swift           everything JebSim needs from the environment            2.6, 2.9
    Story/
      StorySystem.swift         story and trip rules                                    2.6
      StoryView.swift           the debug string (unchanged bytes)                      2.6
      Lead.swift                lead selection                                          2.6
      Act.swift                 act ids (today's sprite names)                          2.6
      StoryStateStore.swift     persistence protocol + in-memory store                  2.6
    Data/
      StoryFiller.swift         threads, waysides, coda, reasons, goodbyes, places      2.6
      DataTable.swift           plain-data tables registered systems read               2.7
    Farm/
      Unlocks.swift  Almanac.swift  Festival.swift  FarmSnapshot.swift                 2.7
    Calendar/
      Holiday.swift             holiday rules and the holiday system                    2.4, 2.7
    Models/
      LiveRecord.swift  Farm.swift  Area.swift  Helpers.swift (hashOf, bubbleLines)    2.4
    Dev/
      SimDay.swift              pure sim-day driver shared by Bench and JT              2.6
      SimSections.swift         the pure sections (looks, days, moon, parse)            2.7
  AppConfig.swift               parses the JEB_* story, place, time, hour, story-path
                                and holiday variables once into AppConfig and SimConfig 2.9
  Story.swift                   makeSim(), the state file choice, the bubble wrap, audit 2.6, 2.8
  StoryStateFile.swift          story.json on disk (0600, atomic rename)                2.6
  FarmCalendar.swift            hands the farm rules the local calendar                 2.4
  HolidayNow.swift              Holiday.current: the JEB_HOLIDAY override, real clock   2.4, 2.9
  FarmScene.swift (SceneClock), Homestead.swift, Strip.swift, Cast.swift, Art.swift ...   RoadStage
  Bench.swift                   bench mode; JEB_SIMDAY drives a Sim on a manual clock    2.8
  main.swift                    the one Sim; wires store -> Sim -> windows, Broadcast, Probe, logStats
```

The holidays in `SimSnapshot` are the plain calendar answer. The app's badges, costumes and banners still read `Holiday.current`, which adds the `JEB_HOLIDAY` override and the empty list under `JEB_BENCH`; moving them onto the snapshot would change output, so it is left for a later change.

## 12. Economy extension point

The farm economy (crops, coins, unlocks earned) is computed by the mod in TypeScript and only parsed by the app. PR 2 does not move it. JebSim holds the app's existing Swift ports of the farm rules (looks, almanac, festival, holidays) as **registered systems**:

- A system is one rule set with a name, the snapshot fields it fills, and the data tables it reads.
- A small registry (chunk 2.7) lists the systems the Sim runs. A new economy piece, for example a growing farm operation, is added by registering a system and its data table, not by editing the Sim.
- Data tables are plain Swift data in `JebSim/Data/`, so a rule change that only changes numbers is a data edit.

Moving economy authority from the mod to the app is a separate, later decision and pull request, made once the registry has proven itself.

## 13. Story engine (planned, PR 3)

Nothing in this section is built. It describes how the story engine will sit on JebSim. The full design is `docs/design/story-engine.md`; the ask and reply contract and the world tables are in `docs/design/connectors.md` (section 3.13, "Migration 5", and section 3.19).

The story engine adds no new layer. It adds systems and data inside JebSim, one new app adapter and one new transport in the mod. The flow:

```
world store (anonymous kinds and counts)  +  player events
        |
        v
   Signals        anonymous, transient facts; never stored
        |
        v
   Currents       fading pools with a kind and strength 0 to 1
        |
        v
   Directors      local director (StoryLocal, in JebSim)
                  Haiku director (through the mod, reply read back by the app)
        |   both only propose
        v
   StoryGate      the one admission check, for every origin
        |
        v
   Canon          entities, beats, log, thread, interpretations, plants
        |
        v
   Snapshot       past and present only; Stages pull it as before
```

- **Signals and currents.** The world adapter (`desktop/src/World/StorySignals.swift`, planned) reads only anonymous kinds and counts and hands JebSim signals. Currents pool signals and fade deterministically with per-kind half-lives. A current keeps a per-source-kind contribution as an enum, so forgetting a source lets its current fade. Currents, not signals, are persisted.
- **Local director.** `StoryLocal` works from currents, canon and the gated filler pool, with a novelty penalty and seeded choices. It is the baseline: the story runs the same with Claude Code closed.
- **Haiku director.** The app writes a small private ask (`story-ask.json`); the mod makes one Haiku call and writes the reply to the `story` store key; the app reads it back. The app never waits: after 15 minutes, or after two failures, or with Creative drops off, the local director takes over without any user-facing message. The privacy boundary is in `docs/design/connectors.md` section 3.19.
- **StoryGate.** Every proposal from either director, or from an add-on, passes the same rules: live entities, one farewell per leaver, look allowlist (an unknown look is dropped), text fit through the Stage's TextFit, no teaser that names an entity or a time, past or present only, the content denylist, and the on-stage density cap from the style bible. The gate is origin-blind.
- **Spotlight.** The part of the world sent in an ask: a relevance-ranked cast (about 12), the top 8 currents, recent canon and do-not-repeat gists, trimmed deterministically to the 6144-byte budget.
- **Catch-up** (built). On launch or wake after a gap of 4 hours or more, the local director plans at past points in the gap, without moving the clock, and produces one past-only chapter of at most 3 beats. A gap over 7 days gives one summary beat. It uses the same code path as the normal local director.
- **Add-ons.** A `StoryPlugin` is a proposal source that is not core. It has no API to the ask and never calls Haiku. Disabling one makes only its entities dormant, and enabling it brings them back. The host is in JebSim; nothing in the app calls it yet.
- **Determinism.** The rules in section 3 still hold: the new JebSim files take clock, seed and config by injection, and the F2 lint covers them.

Planned file map additions (all **new, PR 3**): `JebSim/Story/Signals.swift`, `Currents.swift`, `Canon.swift`, `Plants.swift`, `Novelty.swift`, `StoryText.swift`, `StoryGate.swift`, `StoryLocal.swift`, `Spotlight.swift`, `Cadence.swift`, `CatchUp.swift`, `Director.swift`, `StoryPlugin.swift`, `EasterEggs.swift`; `JebSim/Config/Limits.swift`; `JebSim/Data/StyleBible.swift`; and in the app `desktop/src/World/StoryStore.swift`, `StoryAsk.swift`, `StoryReply.swift`, `StorySignals.swift`.

## 14. Outlook

- **PR 3, story engine.** Described in section 13. Adds signals, currents, canon, the admission gate (StoryGate), the local and Haiku directors, cadence, the privacy boundary for the ask, catch-up chapters and dev tools (record, replay, inspector). All of it lands inside JebSim as new systems and data, plus migration 5 in `world.db`. See `docs/design/story-engine.md` section 7.
- **PR 6, World Studio.** A new WorldStage with places as run-time data, a style bible version 3 with a checker, per-place motion budgets and seeded render goldens. See `docs/design/world-studio.md`. RoadStage stays as the fallback.
