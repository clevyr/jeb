# Engine: simulation and Stages

Status: Draft, written in chunk 2.0 of the simulation split (PR 2). It describes the shape the split is building toward. Each section says what exists today and what the split changes; chunk 2.10 updates this document to what was built. The plan, chunk by chunk, is in `docs/design/story-engine.md` section 6.

Date: 2026-12-11.

Terms are defined in [glossary.md](glossary.md). Paths are relative to the repository root. Files marked **(new)** do not exist yet.

## 1. Why there is an engine

The desktop app decides what happens on the farm and the road (the story, the lead, looks, holidays) and draws it. Today both halves live in the same files: story rules call AppKit text wrapping, the scene owns the clock, and the environment is read wherever it is needed. The split separates them:

- **JebSim** decides what happens. It is deterministic and has no pixels.
- **Stages** draw what JebSim says. They own pixels, frame timing and text-fit policy.

The split changes no behaviour. Every chunk is checked against a byte-identical golden (section 9).

## 2. The JebSim boundary

JebSim is a separate Swift module in `desktop/src/JebSim/` **(new, chunk 2.3)**, built as a static library plus a `.swiftmodule` and linked into the app. Because it is a real module, the compiler enforces the boundary: JebSim code cannot reach app code, and app code reaches JebSim only through `public` declarations.

JebSim may import Foundation and nothing else: no AppKit, QuartzCore, Metal or SQLite.

What belongs in JebSim:

- Rules: story and trips, lead selection, unlocks and looks, almanac (day flags, night hour, moon phase), holidays, festival, and the filler pool.
- Data tables: threads, waysides, coda, reasons, goodbyes and place names.
- Snapshot and event types that Stages read.
- The SimClock protocol and the manual clock.

What stays in the app:

- Everything that draws: `FarmScene.swift`, `Homestead.swift`, `Strip.swift`, `Cast.swift` (the sprite side), `Art.swift`, banners and the Broadcast Window.
- Everything that touches the system: reading the store, `story.json` on disk, `world.db`, timers, the environment, the menu and windows.
- The system clock (`SystemSimClock`), because it owns a RunLoop timer.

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

A lint in the JebSim test runner enforces rules 1 to 5 by grep (test F2, chunk 2.3). Rule 6 is checked by running the sim-day golden twice with different hashing seeds (test P2, chunk 2.1).

## 4. SimClock

One injected time source and deadline scheduler. It replaces three schedulers that exist today:

| Today | Where | Becomes |
|---|---|---|
| Story's one-shot timer at the next deadline | `Story.reschedule` in `desktop/src/Story.swift` | A keyed wake on the `sim` lane |
| `SceneClock` (scene-time callbacks, frozen while paused) | `desktop/src/FarmScene.swift` | A facade over a `stage:<sceneId>` lane |
| The 60-second app tick | `App.every(60)` in `desktop/src/main.swift` | A recurring wake on the `sim` lane, same phase |

Two small app timers (hand-off and relayout) stay outside the sim as app housekeeping.

**Lanes.**

- `sim`: never paused. The story keeps advancing while the scene is hidden or paused.
- `stage:<id>`: pausable. While paused, remaining time is frozen; on resume a wake fires after the time it still had left.

**API.** `now`, `calendar`, `schedule(at:lane:key:_:) -> Token`, `cancel`, `pause(lane)`, `resume(lane)`, `recurring(every:lane:phase:)`. Scheduling with a key that already has a wake replaces it.

**Implementations.**

- `SystemSimClock` (app): one RunLoop timer for the earliest wake across lanes, with per-lane tolerance (sim 0.05 s, stage 0.03 s, matching today).
- `ManualSimClock` (JebSim): `advance(to:)` fires every due wake in `(at, seq)` order. Used by tests, the sim-day golden and replay.

`JEB_NOW` and `JEB_HOUR` keep their meaning: they fix the system clock's time and hour for fixture renders.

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
- **Sim** **(new, chunk 2.8)**: `Sim(clock:config:stateStore:textFit:)`, `ingest(_:)`, `snapshot() -> SimSnapshot`, `onEvent(_:)`.
- **SimSnapshot** is immutable. Every reader pulls the same snapshot, so the scene, the Broadcast Window and the stats line cannot disagree.
- **SimEvent** tells subscribers that something changed, so they can pull a new snapshot instead of polling.
- **TextFit**: the sim asks the active Stage whether a line fits. It never measures pixels. RoadStage answers with today's 30-character bubble wrap.

The sim emits progress, phase and meaning (who is on stage, what they are doing, which line they say). The Stage turns that into layers, sprites and frames.

## 6. Stages

A Stage renders snapshots. Several can run at once.

- **RoadStage** is today's Core Animation scene above the Dock, and the permanent fallback. In PR 2 it is the existing `FarmScene` code, fed from the snapshot.
- **ValleyStage** is a later pixel 2D Stage (PR 6, World Studio). It must be able to replace RoadStage without touching JebSim.

A Stage owns its frame clock (its `stage:<id>` lane), its frame-rate strategy and its text-fit policy. It never decides story outcomes.

## 7. Three limit layers

All three are configuration constants. None caps what a director may invent. The values are placeholders until PR 3 sets them.

| Layer | What it bounds | Where it lives | Value |
|---|---|---|---|
| Population | Storage and archiving only | `JebSim/Config/Limits.swift` **(new, PR 3)** | Placeholder |
| On-stage | Per-region performance budget plus a density cap | Style bible (data, enforced by code, changed only by the builder) | Placeholder |
| Spotlight | Ask size, about 6 KiB: roughly 12 cast, 8 currents, recent canon | `JebSim/Config/Limits.swift` **(new, PR 3)** | Placeholder |

There is no cap on beats per day. Pacing comes from the on-stage density constant.

## 8. One world per Mac

There is one world per Mac (`world.db`, its API and its backups), with no sync between Macs. "New world..." (PR 3) resets story state but keeps Jeb, Blue and the farm. Export and import may come later.

## 9. Testing the engine

| Seam | What it is | What it observes |
|---|---|---|
| Sim-day golden (SD) **(new, 2.1)** | Bench mode `JEB_SIMDAY=<script.json>`: a manual clock, scripted store snapshots, advance to each next wake. Runner `desktop/tests/run-simday-test.sh`, golden `desktop/tests/simday-golden.txt`. Fixed time zone and locale. | Stdout bytes |
| JebSim unit harness (JT) **(new, 2.3)** | `desktop/tests/run-jebsim-test.sh`: plain `swiftc`, no XCTest, PASS/FAIL lines, linked against the prebuilt library. From 2.6 it also runs the SD scripts headless against the same golden. | PASS/FAIL lines and bytes |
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

Method: `desktop/src/perf.sh` runs `dev/m.sh` in alternation, a run without the app (`none`) then a run with it, 40 seconds each after an 8-second settle: six pairs against the real store (`several`), six against a scratch store with one idle session (`one-idle`), three against one with three busy sessions (`three-busy`), the scratch stores driven by `jebgates fake`. `BIN=./JebDesktop.dev` measures a development build. Each line gives the app's CPU, WindowServer's CPU, resident memory and footprint, wakes per minute (the first screen's scene-clock fires plus the story's wakes, from the stats line the app logs on exit), and the layer count. The screen must stay awake and unlocked for the whole run: `JEB_NO_PAUSE` turns off only the occlusion pause, and `m.sh` marks a run in which the app paused as `INVALID`. Results go to `desktop/src/meas/p3.txt` (not tracked).

## 11. File map

Target layout after PR 2. Chunk numbers say where each piece arrives.

```
desktop/src/
  JebSim/                       Foundation only, static library + .swiftmodule
    build.sh                    builds the library (per architecture when universal)   2.3
    Sim.swift                   facade: ingest, snapshot, events                        2.8
    Sim.swift                   Sim facade, PlayerEvent, SimEvent, SimSnapshot            2.8
    Core/
      SimClock.swift            protocol, ManualSimClock                                2.1 -> 2.3
      TextFit.swift             protocol; Stages implement it                           2.6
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
    Farm/
      Unlocks.swift  Almanac.swift  Festival.swift  FarmSnapshot.swift                 2.7
    Calendar/
      Holiday.swift             holiday rules and the holiday system                    2.4, 2.7
    Models/                     LiveRecord, Farm, Area, hashOf, bubbleLines             2.4
    Dev/
      SimDay.swift              pure sim-day driver shared by Bench and JT              2.6
  AppConfig.swift               parses JEB_* once into AppConfig and SimConfig          2.9
  StoryStateFile.swift          story.json on disk (0600, atomic rename)                2.6
  SystemSimClock (app side)     RunLoop timer behind the SimClock protocol              2.5
  FarmScene.swift, Homestead.swift, Strip.swift, Cast.swift, Art.swift ...   RoadStage
  main.swift                    wires store -> Sim -> windows, Broadcast, Probe
```

Exact folder names may change as the chunks land; chunk 2.10 brings this map up to date.

## 12. Economy extension point

The farm economy (crops, coins, unlocks earned) is computed by the mod in TypeScript and only parsed by the app. PR 2 does not move it. JebSim holds the app's existing Swift ports of the farm rules (looks, almanac, festival, holidays) as **registered systems**:

- A system is one rule set with a name, the snapshot fields it fills, and the data tables it reads.
- A small registry (chunk 2.7) lists the systems the Sim runs. A new economy piece, for example a growing farm operation, is added by registering a system and its data table, not by editing the Sim.
- Data tables are plain Swift data in `JebSim/Data/`, so a rule change that only changes numbers is a data edit.

Moving economy authority from the mod to the app is a separate, later decision and pull request, made once the registry has proven itself.

## 13. Outlook

- **PR 3, story engine.** Adds signals, currents, canon, the admission gate (StoryGate), the local and Haiku directors, cadence, the privacy boundary for the ask, catch-up chapters and dev tools (record, replay, inspector). All of it lands inside JebSim as new systems and data, plus migration 5 in `world.db`. See `docs/design/story-engine.md` section 7.
- **PR 6, World Studio.** A new ValleyStage with regions as runtime data, a style bible version 2 with a checker, per-region motion budgets and seeded render goldens. It has its own design document first. RoadStage stays as the fallback.
