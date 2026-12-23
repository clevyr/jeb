# World Studio: design

Status: design settled with the owner 2026-12-22. Nothing here is built. Building starts after story-engine chunk 3.17, because the new Stage paints the drawn sprites too.

Date: 2026-12-22.

This document describes the scenery overhaul (PR 6): a new Stage, a world that grows, and weather and light that follow the story. It builds on `docs/design/story-engine.md` (sections 2.5, 2.8, 2.9 and 2.14) and `docs/design/engine.md`. Paths are relative to the repository root. Values marked *placeholder* are set by measurement during the build.

## 1. Goals

1. **Richer scenes.** Every place has real depth and looks like itself.
2. **A bigger world.** Many places, each able to grow, joined by paths that Jeb travels.
3. **Living weather and light.** The sky, the weather and the mood change with the story.

They are built in that order, because each one uses the one before it.

Non-goals: clickable scenery (the scene stays click-through), a third-party engine, real-world weather or location data, syncing worlds between Macs, and changes to the farm economy.

## 2. Owner rulings (2026-12-22)

| # | Ruling | What it means here |
|---|---|---|
| W1 | All three goals are in scope. | The build order in section 1; none is dropped. |
| W2 | The world starts at the farm and grows as the user's experience does. | A new world holds one place, the farm. Everything else is added at run time. |
| W3 | It can become anything: a mountain, a grocery, a park. The only limit is that nothing is offensive. | No list of allowed places or terrains exists in code, data or prompt. The content rules are the only limit on what may appear. |
| W4 | Use drives the story, and the two together set the pace of growth. | Section 6. There are no visible milestones and no fixed schedule. |

The existing content rules still apply: safe for work, homage only, no lyrics, no real people. They are slightly stricter than W3 because the product is public.

## 3. What is on screen today

- `FarmScene` fills each screen at about 270 scene pixels high, scaled by a whole number (`Layout` in `desktop/src/FarmScene.swift`).
- All action is on one strip above the Dock, 48 pixels high and at most 460 wide (`bandHeight` in `Strip.swift`, `farmWidth` in `Valley.swift`).
- Behind it is one flat picture: two ridges and a hillside. Above that is sky.
- There are three hard-coded kinds of place: home, camp and road. A camp's terrain changes the hillside's speckle colour and moves its crest by one pixel (`AreaTheme`).
- A story place is one kit, drawn as a backdrop behind the fence.

The renderer therefore cannot show a mountain or a grocery as a place to be in, only as a small object at the back of the farm or a camp.

## 4. Places

### 4.1 Place, block, path

- **Place** (the "region" of the earlier documents). Somewhere Jeb can be. It is run-time data: an id, a seed, a setting, an ordered list of blocks, and its paths. The farm is the first one.
- **Block.** A stretch of a place, a few bays wide: its ground, what covers it, and what stands on it. Places are made of blocks and grow by gaining them.
- **Bay.** The stage-neutral unit of width. The sim counts bays and never pixels. WorldStage draws one bay as 24 scene pixels (*placeholder*).
- **Path.** A link between two places. The places and paths form the place graph. The director can extend it from any place.

### 4.2 Canvas size and room to grow

This settles the stage size question that story-engine.md had left open.

- A place is one screen tall and at least one screen wide. The pixel size does not change, so Jeb and the existing sprites still match.
- A place grows sideways, up to 60 bays, about three common screens (*placeholder*). This is a drawing-cost limit, not a content limit. When a place is full, growth goes into a new place on a path.
- There is no limit on how many places a world has.
- On a screen wider than the place, the Stage continues the ground and distance past both ends with seeded filler. This is render-only and is never saved.

### 4.3 Settings: how anything can be drawn

A place needs an appearance that no code has to know by name. This extends the kit idea to land.

- **Setting.** A small canonical JSON record on the place. It describes shape, never identity:

| Field | Meaning | Example values |
|---|---|---|
| `relief` | The profile of the ground and the distance | flat, rolling, steep, stepped, sunken |
| `surface` | What is underfoot | grass, dirt, stone, paved, sand, snow, boards |
| `cover` | What grows or stands across it, with a density | trees, brush, crops, reeds, none |
| `skyline` | What the distance is made of | ridges, peaks, treeline, rooftops, open |
| `water` | Water in the scene | none, stream, pond, shore |
| `palette` | Main and accent colours from the palette legend | |

- **Derived settings.** The place's kind stays free text ("mountain", "grocery", "park", "moon base"). The director may propose a setting. When it does not, or the setting is not admitted, one is derived from the id, kind and trait with a hint table and the seeded RNG, exactly as `KitDerive` does for kits. An unknown word still gets a full setting, so the no-model path always draws.
- **Bigger structures.** A grocery needs more than today's building kit. Kits gain a size `xl`, plus `floors` (1 to 4) and `bays` (1 to 6), and more features such as awning, shopfront, fence and bench. These are data rows in the part table.
- **No readable text.** A sign is a shape. This keeps the rule that pictures carry no text.

Three examples, with no code written for any of them:

| Kind | Setting | Structures |
|---|---|---|
| mountain | steep, stone, sparse trees, peaks | a cabin on a ledge |
| grocery | flat, paved, no cover, rooftops | an `xl` building with shopfront and awning, crates outside |
| park | rolling, grass, trees, treeline, pond | benches, a bandstand, a path |

### 4.4 The farm

- The farm is a place whose middle block is authored. It keeps every economy item (crops, stack, quilt, sign, house, still, jars) in the order `BandLayout` gives today.
- Growth adds blocks on either side of it. No growth moves or hides an economy item.

### 4.5 Session camps

- A camp is no longer a kind of place. It is a tent, a fire and hands pitched at a camp spot in some place of the world.
- The spot is drawn from the seeded RNG by session, among awake places. It is not chosen by project or area. An existing ruling forbids a fixed mapping from an area to a place, and a stable mapping would also show an onlooker which project is active.
- In a new world the only place is the farm, so the first camps are pitched on its outer blocks.

## 5. The picture

### 5.1 Depth layers

From back to front:

| Layer | Holds | Camera factor (*placeholder*) |
|---|---|---|
| Sky | Colour, sun or moon, stars, clouds | 0 |
| Distance | The skyline | 0.2 |
| Far ground | Slopes, woods, far roofs | 0.5 |
| Upper lane | A second line where people and structures stand | 0.8 |
| Main lane | Jeb, Blue, the cast, structures, the road | 1 |
| Foreground | A few edge pieces: branches, reeds, a fence post | 1.2 |

- The upper lane uses the part of the screen that is empty sky today.
- Foreground pieces never cover Jeb, a named figure or a speech bubble.
- Everything important stays inside the safe area: above the Dock and below the menu bar.
- Each layer is painted once and repainted only when its inputs change, as the land is today.

### 5.2 Camera

- The camera moves only sideways, slowly, and only when Jeb nears the edge of a calm zone in the middle of the screen. It eases, then rests.
- Moving between places plays the road, then cuts to the new place. The camera never flies across the world.
- Each screen has its own camera on the same place. Screens can differ in width, so they can show different stretches.
- Reduce Motion replaces every camera move with a cut.

### 5.3 Engine

WorldStage starts on Core Animation, the technology of RoadStage. The scene is a few still pictures that slide and a few small sprites, which Core Animation does without waking the app each frame. The painters produce plain pixel buffers and know nothing about layers, so the native engine planned for PR 7 can reuse them.

## 6. How the world grows

### 6.1 The loop

1. **Use feeds the story.** Sessions, busy stretches, new projects and connector activity become signals, and signals pool into currents. This exists today.
2. **Use and story both build growth pressure.** Pressure is one number in the sim. Active use raises it. So do story events: an anchor earned, a thread closed, a plant sprouting. Time alone does not raise it.
3. **At a threshold, growth is offered.** The next ask tells the director that the world is ready to grow. The threshold is drawn from the seeded RNG within a range, so it cannot be predicted.
4. **The director decides what grows, or declines.** It may add a structure, widen a place, or open a new place on a path. When it declines, the pressure stays for a later ask.
5. **The gate admits it.** The same StoryGate checks apply as for any newcomer.
6. **The local director does the same with no model.** It chooses from the strongest currents and the derived settings.

A heavy user's world becomes busy sooner. A light user keeps a quiet farm with a few additions. An idle world does not grow.

### 6.2 Things are built, not switched on

- A new structure goes through steps: staked out, half built, finished. Each step needs a new day with some use (*placeholder*).
- The steps are drawn from the same kit, so the rule that a look is fixed at creation holds.
- A new place is first seen as a path leading off the edge, and Jeb visits it in a later beat.

### 6.3 What stays

- Finished structures and places stay. They do not follow the three-day fade that applies to people and loose things who have not become anchors. **This is a new rule**, needed because a world that loses its buildings would not feel grown.
- A place not visited for 30 days goes dormant and is compacted to its seed, setting and structures. It returns when the story goes back, looking the same.
- Only a plant may change a finished structure, and never by removing it without a beat that says so.
- "New world..." returns to the farm alone, after its usual backup.

### 6.4 Privacy

- The ask gains three things only: whether growth is offered, a short list of nearby places (generated name, kind, trait), and the current weather. It carries no counts, projects or sources.
- Place names come from the seeded name generator, as all names do.

## 7. Weather and light

- **Weather is sim state**, so every screen, the broadcast and a replay agree. It has five parts, each from 0 to 3: cloud, rain or snow, wind, fog, and storm. A free-text weather word from the director maps to these through a hint table.
- **What drives it:** the season and the seeded RNG give a plain daily base. A beat, a mood or a sprouting plant can change it for a while, after which it drifts back.
- **It never uses real weather or location.** That would need a network call and a location permission.
- **Light** follows the hour as today, then the weather, then the story's mood. It is applied as a tint on each layer, stronger in the distance.
- **Lit things.** At night, windows, lamps and fires glow, so a town looks alive after dark.
- **Settings respond.** Snow settles on roofs and branches, rain darkens paving and leaves puddles, wind moves cover.
- **No strobing.** Lightning is a slow brightening, at most once in ten seconds, and is off under Reduce Motion.
- Today's test-status weather over a camp's patch keeps its meaning and stays local to the camp.

## 8. Safety

- Place kinds, traits, weather words and structure notes pass StoryText and StoryGate, with the same banned words on both sides.
- Settings and kits hold vocabulary values only, so a director cannot send arbitrary pixels through them. Drawn sprites keep the 3.17 rules.
- Style bible version 3 adds a checker over the part table and drawn sprites: no text, limits on shape and palette, and a list of banned symbols.
- Parts that are harmless alone could form a bad picture together. The checker runs on the composed structure too, not only on its parts.
- PR 5's hide control for drawn sprites extends to structures and places. A hidden structure draws as plain cover, and a hidden place is not visited.

## 9. Performance and presence

- The rule already in force stands: CPU or wakes per minute more than 10% over baseline, beyond noise, is a failure. The baseline is RoadStage on the same Mac.
- Memory estimate: a full-width place is 1440 by 270 pixels at 4 bytes, about 1.6 MB a layer. Five such layers are about 8 MB for each screen. Only the current place is held.
- Each place has a motion budget: a number of moving things at once (*placeholder*: 12). The named cast is counted first, then weather, then ambience. A set piece may exceed it for a short burst.
- One presence control in settings: Full, Calm or Still.

| Condition | Effect on the Stage |
|---|---|
| Reduce Motion | No camera moves, no weather particles, no lightning |
| Low Power Mode, or serious thermal state | Calm |
| Critical thermal state | Still |
| Window covered, or the scene paused | Paused, as today |

None of these changes the simulation.

- RoadStage stays in the app as the permanent fallback. The app returns to it when WorldStage fails to build a scene. The user can also choose it.

## 10. Data

World store migration 9 (8 belongs to 3.17), with the usual backup first:

| Table | Holds |
|---|---|
| `place` | The entity id, seed, setting, state (awake, dormant), made and last-visited times |
| `place_block` | The place, order, width in bays, and ground details |
| `place_path` | Two places and which edge each leaves from |
| `placement` | An entity standing in a block: lane, position in bays, build step |

- Growth pressure and weather join the saved story state.
- Settings carry grammar and bible versions, as looks do, and later versions upgrade on read.
- Place entities that exist before the migration get a derived setting and a path from the farm, so no story is lost.

## 11. Build order

Each chunk is reviewable alone, and RoadStage remains the default until the last one.

| # | Chunk | Result |
|---|---|---|
| 6.0 | Stage seam | A Stage protocol in the app. RoadStage behind it, no visible change. |
| 6.1 | Settings | Vocabulary, derivation, hint table, gate and the shared contract. No drawing. |
| 6.2 | Painter | Depth layers from a setting. A dev gallery that shows any typed word as a place. |
| 6.3 | WorldStage with the farm | The farm in full depth, the camera, all existing happenings. |
| 6.4 | Structures | `xl` kits, floors and bays, the composed-picture checker. |
| 6.5 | Place graph | Migration 9, travel between places, camps pitched in places. |
| 6.6 | Growth | Pressure, offers, build steps, both directors. |
| 6.7 | Weather and light | Sim weather, tints, particles, lit windows. |
| 6.8 | Presence and power | The presence control, power and thermal behaviour, measurements. |
| 6.9 | Dormancy | Compaction and return, content upgrades. |
| 6.10 | Default on | WorldStage becomes the default. |

The gallery in 6.2 is the first point where the owner can judge the look. Work past it waits for that approval.

The studio role skill files for the builder (Art Director, Game Designer and the others listed in story-engine.md section 8) are not needed to ship the Stage. They follow in their own pull request.

## 12. Tests

Each is named by what it observes.

- **Any word draws:** 500 kinds, including nonsense words, each give a valid setting. Observes the derived JSON.
- **Deterministic picture:** the same seed and setting give the same pixels in two processes. Observes the render hash, in `check.sh --render`.
- **RoadStage unchanged:** every existing golden passes after 6.0.
- **Economy intact:** with the farm at any width, every economy item is present and uncovered. Observes the layout.
- **No growth without use:** 30 idle simulated days add nothing. Observes the database rows.
- **Pace follows use:** over 60 simulated days, a heavy synthetic player gets more growth than a light one, and both get some. Observes the database rows.
- **No model needed:** the same run with no replies still grows.
- **Nothing lost:** a place put to dormancy and woken gives the same render hash.
- **No mapping:** camp spots for two sessions of one project do not depend on the project. Observes the chosen spots.
- **Ask privacy:** the ask holds no project, source or count. Observes the ask file.
- **Safety:** each banned vector is rejected on both sides. Observes the gate's reason.
- **Power:** Low Power, thermal state and Reduce Motion change the Stage and leave the snapshot identical.

How the scenery looks is reviewed by eye in the gallery, not by a test.

## 13. Risks

| # | Risk | Response |
|---|---|---|
| S1 | Generated places look bland or alike. | The gallery comes early, and the owner approves the look before the rest is built. |
| S2 | "Anything" produces odd results for unusual words. | Hints for common words, a full derived setting for the rest, and the hide control. |
| S3 | More layers cost battery. | Still pictures, the motion budget, and the 10% rule checked in every drawing chunk. |
| S4 | A busy desktop distracts from work. | A calm camera, the motion budget and the presence control. |
| S5 | The farm port breaks a happening that depends on strip positions. | Happenings keep using `Anchors`, and WorldStage supplies them. |
| S6 | Larger asks and replies cost more. | Growth is offered only at the threshold and uses the existing daily asks. No new asks. |

## 14. Settled choices (owner, 2026-12-22)

1. Finished buildings and places stay for good (section 6.3).
2. The camera scrolls slowly, and Reduce Motion turns the movement off (section 5.2).
3. This version does not go inside buildings. Life happens in front of them.
4. Weather belongs to the story and never follows the real weather outside (section 7).
5. The new Stage is named WorldStage. Earlier documents called it ValleyStage.
