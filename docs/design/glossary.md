# Glossary

The words used for Jeb's simulation, story and rendering, in code, plans and reviews. Use these terms and no synonyms for them.

Status: written in chunk 2.0 of the simulation split. Terms marked **(planned)** arrive with the story engine (PR 3) or later and are not built; the rest exist today or arrive in PR 2. PR 3 terms were last updated in chunk 3.0. Design: [engine.md](engine.md) and [story-engine.md](story-engine.md).

## People and input

**Player.** The user. Present only as activity data, never as a clickable presence: the scene stays click-through.

**PlayerEvent.** One item on the single input stream into JebSim. In PR 2 its cases are `live`, `areas`, `farm` and `minute`. PR 3 adds anonymous signals.

**LiveRecord.** One Claude Code session's state, read from the plugin store (strict `v:1`). The source of "Jeb is busy" and of trip calls.

**Area.** A project Claude has worked in, as the mod reports it. PR 3 turns areas into project-backed places.

**Farm view.** The farm state the mod computes (crops, coins, unlocks) and the app only parses.

**Signal (planned, PR 3).** An anonymous, transient fact from the player stream or the world store: arrived, left, returned, busy stretch, quiet, late night, long absence, together, project shift, connector activity (kind and count only). No source name or id. Never stored.

**Current (planned, PR 3).** A fading, anonymous pool of signals, with a kind and a strength between 0 and 1. Keeps a per-source-kind contribution (an enum only) so a forgotten source stops contributing. The only thing about the player the model sees.

## Simulation

**JebSim.** The Foundation-only Swift module that decides what happens. Deterministic: clock, seed, calendar and time zone are injected. A static library plus `.swiftmodule`, so the compiler enforces the boundary.

**Sim.** The facade object over JebSim: takes PlayerEvents, hands out snapshots and events.

**System.** One JebSim rule set (story, lead, unlocks, almanac, holidays, festival). Economy rules are registered systems backed by data tables.

**Data table.** Plain data a system reads (threads, waysides, place names). Changing a number is a data edit, not a rule edit.

**SimClock.** The one injected time source and deadline scheduler. `SystemSimClock` runs on a RunLoop timer in the app; `ManualSimClock` advances by hand in tests and replay.

**Lane.** A SimClock queue. `sim` is never paused; `stage:<id>` is paused with its Stage and freezes the remaining time of its wakes.

**Wake.** One scheduled callback on a lane, at a time, optionally keyed. A new wake with the same key replaces the old one.

**Snapshot (SimSnapshot).** An immutable view of the sim that Stages and other readers pull. Every reader sees the same one.

**SimEvent.** A notice that something changed, so readers pull a new snapshot.

**SimConfig.** Everything JebSim needs from outside, parsed once by the app (`AppConfig`). JebSim never reads the environment.

**Seed.** FNV-1a 64 of a stable string, fed to SplitMix64. Stable, not secure.

## Rendering

**Stage.** A renderer of snapshots. Owns pixels, frame timing and text-fit policy; never decides story outcomes. Several can run at once.

**RoadStage.** Today's Core Animation scene above the Dock. The first Stage and the permanent fallback.

**WorldStage (planned, PR 6).** A new pixel 2D Stage from the World Studio. Earlier called ValleyStage. See [world-studio.md](world-studio.md).

**TextFit.** A Stage's answer to "does this line fit?". The sim asks; it never measures pixels.

**Act.** What a figure is doing, as an id. In PR 2 an act id equals today's sprite name, and RoadStage maps it 1:1.

**Place (planned, PR 6).** Somewhere Jeb can be, held as run-time data and made of blocks; no fixed zones. Earlier called a region.

**Block (planned, PR 6).** A stretch of a place: its ground, its cover and what stands on it. A place grows by gaining blocks.

**Bay (planned, PR 6).** The stage-neutral unit of width in a place. The sim counts bays, never pixels.

**Path (planned, PR 6).** A link between two places. Places and paths form the place graph.

**Setting (planned, PR 6).** A place's appearance record in canonical JSON. It describes shape, never identity, so any kind of place can be drawn.

**Growth pressure (planned, PR 6).** The number that use and story events raise. At a threshold, the director is offered growth.

**Style bible.** Data, enforced by code and changed only by the builder: density cap, palette and shape caps.

## Story

**Trip.** Jeb leaving the farm along the road for a call, and coming back.

**Call.** A reason for a trip, from a LiveRecord (event, hands, ship, weather, long work, new area, area again, errand).

**Lead.** The figure the scene follows.

**Thread.** One open storyline. Today a filler-pool entry with an opening, middle, close and coda; later made by a director.

**Wayside.** A short moment on the road, by day or by night.

**Filler pool.** Threads, waysides, coda, reasons and goodbyes: JebSim data the local director draws on. Always passes the gate.

**Beat (planned, PR 3).** A timed story unit: meet, farewell, return, moment, thread, setpiece (with a crowd count) or teaser. Has a full line (140 characters or fewer) and a short line (48 or fewer), a time, a duration and a cue.

**Cue.** Where a beat is placed: road or arrive. Not the same as an anchor. Planned for PR 3 (beats are built in PR 3).

**Entity (planned, PR 3).** A story thing with id `e` plus 12 hex. A plain record with optional parts, not an entity-component system. Its origin is director, local, addon or legacy.

**Role (planned, PR 3).** A code enum on an entity: `figure`, `place` (never drawn in RoadStage) or `thing`.

**Kind (planned, PR 3).** Free text on an entity, 1 to 16 characters, from the director (for example "peddler").

**Name generator (planned, PR 3).** `JebSim/Story/Naming.swift`: the seeded, theme-table generator that names every entity. Directors never name an entity; a draw that collides with a stored Slack name or a live name is skipped.

**Look.** A structured appearance record with a `source` (stock or real material) and grammar and bible versions.

**Anchor (planned, PR 3).** An entity that stays, earned by presence on two or more days. Non-anchors fade after three days through a two-step departure (leaving, then gone).

**Canon (planned, PR 3).** Everything the director keeps: entities, beats, log, thread, interpretations and plants.

**Interpretation (planned, PR 3).** What a director decided a current meant: a gist of 48 characters or fewer, kept 14 days. The ask lists live ones as do-not-repeat; a current may be reinterpreted, which keeps the old gist until it expires.

**Plant (planned, PR 3).** A hidden, delayed (one to three days), indirect consequence that later sprouts into beats. Visible only in the inspector with spoilers on.

**Teaser (planned, PR 3).** A vague hint of what is coming. Must not name an entity or a time.

**Catch-up chapter (planned, PR 3).** The past-only beats the local director produces headless after a gap of 4 hours or more (at most 3 beats; a gap over 7 days gives one summary beat). Not the same as a builder chapter.

## Directing

**Director.** The proposer of beats and entities: the Haiku director (through the mod) or the local director (`StoryLocal`, in JebSim).

**Proposal.** A director's or add-on's output before the gate.

**Gate (StoryGate).** The single admission check every proposal passes before it becomes canon.

**Ask (planned, PR 3).** One Haiku request, the file `story-ask.json`: private, mode 0600, canonical sorted keys, at most 6144 bytes, time to live 1800 seconds, no name or key fields.

**Reply (planned, PR 3).** One entry in the `story` store key (a ring of 3, at most 16 KiB), tagged with the id of the ask it answers. Parsed strictly; failure falls back to the local director.

**Slot ask / event ask (planned, PR 3).** A slot ask is placed at one third or two thirds of working hours (11:00 and 14:00 by default). An event ask is triggered by an event: at most 2 a day, with a 10-minute debounce. `ASKS_PER_DAY = 3` includes retries, and slot asks win.

**Working hours (planned, PR 3).** A setting, default 8 to 17 on weekdays, stretched by the day's first and last activity. Haiku is asked only inside them.

**Spotlight (planned, PR 3).** The relevance-chosen part of the world sent in an ask: about 12 cast, 8 currents, recent canon and do-not-repeat gists, trimmed to the byte budget.

**Add-on (StoryPlugin, planned, PR 3).** A proposal source that is not core. Never calls Haiku. Disabling it makes its entities dormant.

**StoryText (planned, PR 3).** The Swift text rules for story lines: charset (printable ASCII without `@`, `#`, backtick, `<`, `>`, `{`, `}`, `"` and `\`), no URLs and the banned-word list, which is byte-equal to the TypeScript list through the contract fixture.

**Outage flag (planned, PR 3).** Set when Haiku fails on three consecutive days. Shown only in the inspector, never to the user; the local director has already covered every slot.

## Limits

**Population limit (planned, PR 3).** Bounds storage and archiving only.

**On-stage limit.** A per-region performance budget plus a density cap, from the style bible.

**Spotlight limit (planned, PR 3).** Bounds the ask size (about 6 KiB). The constants are tabled in [engine.md](engine.md) section 7.

## Tools and places

**World.** `world.db`, its API and its backups. One per Mac, no sync.

**World epoch (planned, PR 3).** A counter in `story_meta` that "New world..." bumps after backing up and emptying the story tables. Jeb, Blue, the farm, Slack names, facts, connectors and jobs are kept.

**Contract fixture (planned, PR 3).** `mod/tests/fixtures/story-contract.ts`: the canonical ask bytes, reply bytes and banned-word list that the Swift and TypeScript tests both read, so neither side trusts the other.

**Store.** The plugin's store file. The mod is its only writer; the app only reads it.

**Builder.** The daily sandboxed Claude described in `creative/brief.md`. One daily build is a builder chapter.

**Inspector (planned, PR 3).** A dev-only window: currents, asks, outage flag, database size, and plants behind a spoilers toggle (off by default).

**Golden.** A file of reference output a test compares bytes against. The sim-day golden (`desktop/tests/simday-golden.txt`, chunk 2.1) pins the sim's behaviour.

**Bench.** The app's headless mode (`desktop/src/Bench.swift`) for renders, screenshots and the sim-day run.
