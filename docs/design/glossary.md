# Glossary

The words used for Jeb's simulation, story and rendering, in code, plans and reviews. Use these terms and no synonyms for them.

Status: written in chunk 2.0 of the simulation split. Terms marked **(planned)** arrive with the story engine (PR 3) or later; the rest exist today or arrive in PR 2. Design: [engine.md](engine.md) and [story-engine.md](story-engine.md).

## People and input

**Player.** The user. Present only as activity data, never as a clickable presence: the scene stays click-through.

**PlayerEvent.** One item on the single input stream into JebSim. In PR 2 its cases are `live`, `areas`, `farm` and `minute`. PR 3 adds anonymous signals.

**LiveRecord.** One Claude Code session's state, read from the plugin store (strict `v:1`). The source of "Jeb is busy" and of trip calls.

**Area.** A project Claude has worked in, as the mod reports it. PR 3 turns areas into project-backed places.

**Farm view.** The farm state the mod computes (crops, coins, unlocks) and the app only parses.

**Signal (planned).** An anonymous, transient fact from the player stream or the world store: arrived, left, returned, busy stretch, quiet, late night, long absence, together, project shift, connector activity (kind and count only). No source name or id. Never stored.

**Current (planned).** A fading, anonymous pool of signals, with a kind and a strength between 0 and 1. Keeps a per-source-kind contribution (an enum only) so a forgotten source stops contributing. The only thing about the player the model sees.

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

**ValleyStage (planned, PR 6).** A new pixel 2D Stage from the World Studio.

**TextFit.** A Stage's answer to "does this line fit?". The sim asks; it never measures pixels.

**Act.** What a figure is doing, as an id. In PR 2 an act id equals today's sprite name, and RoadStage maps it 1:1.

**Region (planned, PR 6).** A space built at run time from code building blocks; no fixed zones.

**Style bible.** Data, enforced by code and changed only by the builder: density cap, palette and shape caps.

## Story

**Trip.** Jeb leaving the farm along the road for a call, and coming back.

**Call.** A reason for a trip, from a LiveRecord (event, hands, ship, weather, long work, new area, area again, errand).

**Lead.** The figure the scene follows.

**Thread.** One open storyline. Today a filler-pool entry with an opening, middle, close and coda; later made by a director.

**Wayside.** A short moment on the road, by day or by night.

**Filler pool.** Threads, waysides, coda, reasons and goodbyes: JebSim data the local director draws on. Always passes the gate.

**Beat (planned).** A timed story unit: meet, farewell, return, moment, thread, setpiece (with a crowd count) or teaser. Has a full line (140 characters or fewer) and a short line (48 or fewer), a time, a duration and a cue.

**Cue.** Where a beat is placed: road or arrive. Not the same as an anchor.

**Entity (planned).** A story thing with id `e` plus 12 hex. Role is a code enum (`figure`, `place`, `thing`; a place is never drawn in RoadStage). Kind is free text, 1 to 16 characters.

**Look.** A structured appearance record with a `source` (stock or real material) and grammar and bible versions.

**Anchor (planned).** An entity that stays, earned by presence on two or more days. Non-anchors fade after three days through a two-step departure (leaving, then gone).

**Canon (planned).** Everything the director keeps: entities, beats, log, thread, interpretations and plants.

**Interpretation (planned).** What a director decided a current meant: a gist of 48 characters or fewer, kept 14 days.

**Plant (planned).** A hidden, delayed (one to three days), indirect consequence that later sprouts into beats. Visible only in the inspector with spoilers on.

**Teaser (planned).** A vague hint of what is coming. Must not name an entity or a time.

**Catch-up chapter (planned).** The past-only beats the local director produces headless after a gap of 4 hours or more. Not the same as a builder chapter.

## Directing

**Director.** The proposer of beats and entities: the Haiku director (through the mod) or the local director (`StoryLocal`, in JebSim).

**Proposal.** A director's or add-on's output before the gate.

**Gate (StoryGate).** The single admission check every proposal passes before it becomes canon.

**Ask / Reply (planned).** One Haiku request (`story-ask.json`, no name or key fields) and one entry in the `story` store key.

**Slot ask / event ask (planned).** An ask placed at one third or two thirds of working hours, or one triggered by an event.

**Working hours (planned).** A setting, default 8 to 17 on weekdays, stretched by the day's activity.

**Spotlight (planned).** The relevance-chosen part of the world sent in an ask.

**Add-on (StoryPlugin, planned).** A proposal source that is not core. Never calls Haiku. Disabling it makes its entities dormant.

## Limits

**Population limit (planned).** Bounds storage and archiving only.

**On-stage limit.** A per-region performance budget plus a density cap, from the style bible.

**Spotlight limit (planned).** Bounds the ask size (about 6 KiB).

## Tools and places

**World.** `world.db`, its API and its backups. One per Mac, no sync.

**Store.** The plugin's store file. The mod is its only writer; the app only reads it.

**Builder.** The daily sandboxed Claude described in `creative/brief.md`. One daily build is a builder chapter.

**Inspector (planned).** A dev-only window: currents, asks, outage flag, database size, and plants behind a spoilers toggle.

**Golden.** A file of reference output a test compares bytes against. The sim-day golden (`desktop/tests/simday-golden.txt`, chunk 2.1) pins the sim's behaviour.

**Bench.** The app's headless mode (`desktop/src/Bench.swift`) for renders, screenshots and the sim-day run.
