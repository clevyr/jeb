// The world's side of the canon seam (docs/design/story-engine.md 2.8 and 2.10, chunk 3.4): `CanonStore` over the story tables.
// JebSim never sees SQL or a Slack name; this file is where its entities, gists, plants and saved currents meet `StoryStore`.
// `nameTaken` is the privacy backstop: it answers yes or no from the saved Slack names (any row, ignoring case) and the live
// entities, and nothing else leaves. All SQL stays in StoryStore.swift.
//
// An entity's `look` is kept in the table's `look` column. A grammar 2 look (a kit, `{"b":2,"g":2,"kit":{...},"src":"kit"}`) is stored as it
// is; a grammar 1 stock id is stored wrapped, `{"bible_v":1,"grammar_v":1,"source":"<look>"}`, and a row in that shape is read back as the
// stock id (the kit reader upgrades it without rewriting the row). A saved current keeps its per-source shares in current_share; its stored strength is the shares' sum (at most 1000)
// as of `as_of`. A current that dropped out of the sim is deleted unless a gist still refers to it. A beat is kept in story_beat
// (its entity ids in order in story_beat_who, its cue as text); a saved beat only ever changes state.

import Foundation
import JebSim

final class WorldCanon: CanonStore {
    private let story: StoryStore
    init(story: StoryStore) { self.story = story }

    // MARK: Entities

    private static func lookJSON(_ look: String) -> String {
        if isKitLook(look) { return look }
        let object: [String: Any] = ["source": look, "grammar_v": 1, "bible_v": 1]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? StoryStore.legacyLook
    }

    /// A look that is already grammar 2 JSON (the kit's own string), which is stored and read as it is.
    private static func isKitLook(_ look: String) -> Bool {
        guard look.hasPrefix("{"), let o = (try? JSONSerialization.jsonObject(with: Data(look.utf8))) as? [String: Any] else { return false }
        return (o["g"] as? Int) == KitLook.grammar && o["kit"] is [String: Any]
    }

    private static func lookSource(_ json: String) -> String {
        if isKitLook(json) { return json }
        return ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any])?["source"] as? String ?? "stock"
    }

    private static func date(_ t: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(t)) }

    func loadEntities() -> [CanonEntity] {
        story.allEntities().compactMap { r in
            guard let role = EntityRole(rawValue: r.role), let state = EntityState(rawValue: r.state), let origin = EntityOrigin(rawValue: r.origin) else { return nil }
            return CanonEntity(id: r.id, role: role, name: r.name, kind: r.kind, trait: r.trait, look: Self.lookSource(r.look), origin: origin, plugin: r.plugin, state: state, anchor: r.anchor,
                               daysSeen: r.daysSeen, madeAt: Self.date(r.madeAt), seenAt: Self.date(r.seenAt), goneAt: r.goneAt.map(Self.date))
        }
    }

    func saveEntity(_ e: CanonEntity) -> Bool { save(e, sprite: nil) }

    func saveEntity(_ e: CanonEntity, sprite: EntitySprite) -> Bool { save(e, sprite: sprite) }

    func loadSprite(entity: String) -> EntitySprite? { story.sprite(entity) }

    func setSpriteHidden(entity: String, _ hidden: Bool) -> Bool {
        guard story.sprite(entity) != nil else { return false }
        return (try? story.setSpriteHidden(entity, hidden)) != nil
    }

    /// A new entity and its sprite are inserted together; a known entity takes a sprite only if it has none, and a changed kit replaces
    /// its stored kit (`Canon.relink`). A stock look is never rewritten.
    private func save(_ e: CanonEntity, sprite: EntitySprite?) -> Bool {
        do {
            let known = story.entity(e.id)
            if known == nil {
                _ = try story.insertEntity(origin: e.origin.rawValue, plugin: e.plugin, role: e.role.rawValue, name: e.name, kind: e.kind, trait: e.trait, look: Self.lookJSON(e.look), anchor: e.anchor, id: e.id, sprite: sprite, now: e.madeAt)
            } else if let sprite {
                try story.insertSprite(e.id, sprite, now: e.madeAt)
            }
            try story.updateEntity(e.id, state: e.state.rawValue, anchor: e.anchor, daysSeen: e.daysSeen, seenAt: e.seenAt, goneAt: e.goneAt)
            if let known, known.look != e.look, Self.isKitLook(known.look), Self.isKitLook(e.look) { try story.setLook(e.id, e.look) }
            return true
        } catch { return false }
    }

    // MARK: Interpretations and plants

    func loadInterpretations() -> [Interpretation] {
        story.interpretations().compactMap { r in
            guard let author = CanonAuthor(rawValue: r.author) else { return nil }
            return Interpretation(id: r.id, currentID: r.currentID, entityID: r.entityID, gist: r.gist, author: author, at: Self.date(r.at), expiresAt: Self.date(r.expiresAt))
        }
    }

    /// An interpretation is never edited: a known id is left as it is.
    func saveInterpretation(_ i: Interpretation) -> Bool {
        if story.interpretations().contains(where: { $0.id == i.id }) { return true }
        return (try? story.insertInterpretation(current: i.currentID, entity: i.entityID, gist: i.gist, author: i.author.rawValue, id: i.id, at: i.at)) != nil
    }

    func loadPlants() -> [Plant] {
        story.plants().compactMap { r in
            guard let author = CanonAuthor(rawValue: r.author), let state = PlantState(rawValue: r.state) else { return nil }
            return Plant(id: r.id, author: author, madeAt: Self.date(r.madeAt), dueFrom: Self.date(r.dueFrom), dueTo: Self.date(r.dueTo), kind: r.kind, targetEntity: r.target, payload: r.payload, state: state)
        }
    }

    /// A new plant is inserted; a known one only changes state (the rest is fixed when it is planted).
    func savePlant(_ p: Plant) -> Bool {
        do {
            if story.plants().contains(where: { $0.id == p.id }) {
                try story.setPlantState(p.id, p.state.rawValue)
            } else {
                _ = try story.insertPlant(author: p.author.rawValue, kind: p.kind, target: p.targetEntity, payload: p.payload, dueFrom: p.dueFrom, dueTo: p.dueTo, id: p.id, now: p.madeAt)
                if p.state != .hidden { try story.setPlantState(p.id, p.state.rawValue) }
            }
            return true
        } catch { return false }
    }

    // MARK: Beats

    func loadBeats(day: String) -> [StoryBeat] {
        story.beats(day: day).compactMap { r in
            guard let kind = BeatKind(rawValue: r.kind), let cue = r.cue.flatMap({ $0.isEmpty ? nil : Cue($0) }), let author = CanonAuthor(rawValue: r.author), let state = BeatState(rawValue: r.state) else { return nil }
            return StoryBeat(id: r.id, day: r.day, at: Self.date(r.at), duration: TimeInterval(r.durS), kind: kind, who: r.who, cue: cue,
                             line: r.line, short: r.short, author: author, state: state, crowd: r.crowd, place: r.placeEntity)
        }
    }

    /// A new beat is inserted; a known one only changes state (the rest is fixed when it is planned).
    func saveBeat(_ b: StoryBeat) -> Bool {
        do {
            if story.beat(b.id) == nil {
                try story.insertBeat(StoryBeatRow(id: b.id, day: b.day, at: Int64(b.at.timeIntervalSince1970), durS: Int(b.duration), kind: b.kind.rawValue, who: b.who,
                                                  cue: b.cue.text, line: b.line, short: b.short, author: b.author.rawValue, state: b.state.rawValue, crowd: b.crowd, placeEntity: b.place))
            } else {
                try story.setBeatState(b.id, b.state.rawValue)
            }
            return true
        } catch { return false }
    }

    // MARK: Currents

    func loadCurrents() -> CurrentsExport? {
        let saved = story.savedCurrents()
        guard !saved.rows.isEmpty || saved.sequence > 0 else { return nil }
        let currents: [Current] = saved.rows.compactMap { r in
            guard let kind = CurrentKind(rawValue: r.kind) else { return nil }
            var shares: [SourceKind: Int] = [:]
            for s in r.shares { if let source = SourceKind(rawValue: s.source) { shares[source] = s.milli } }
            return Current(id: r.id, kind: kind, shares: shares, asOf: Self.date(r.asOf), bornAt: Self.date(r.bornAt), fedAt: Self.date(r.fedAt), fadedAt: r.fadedAt.map(Self.date), readMilli: r.readMilli)
        }
        let ids = Set(currents.map(\.id))
        let links = saved.links.filter { ids.contains($0.currentID) }.map { Link(entity: $0.entityID, current: $0.currentID, weightMilli: $0.weight) }
        return CurrentsExport(currents: currents, links: links, sequence: saved.sequence)
    }

    func saveCurrents(_ c: CurrentsExport) {
        let rows = c.currents.map { cur in
            StoryCurrentRow(id: cur.id, kind: cur.kind.rawValue, strengthMilli: min(1000, cur.shares.values.reduce(0, +)), halfLifeSeconds: Int(cur.kind.halfLife),
                            bornAt: Int64(cur.bornAt.timeIntervalSince1970), fedAt: Int64(cur.fedAt.timeIntervalSince1970), fadedAt: cur.fadedAt.map { Int64($0.timeIntervalSince1970) },
                            asOf: Int64(cur.asOf.timeIntervalSince1970), readMilli: cur.readMilli,
                            shares: SourceKind.allCases.compactMap { s in cur.shares[s].map { (s.rawValue, $0) } })
        }
        let links = c.links.map { StoryLinkRow(entityID: $0.entity, currentID: $0.current, weight: $0.weightMilli) }
        try? story.replaceCurrents(rows, links: links, sequence: c.sequence)
    }

    // MARK: Ids and names

    func mintID(prefix: String) -> String { StoryStore.newID(prefix) }

    func nameTaken(_ name: String) -> Bool { story.nameTaken(name) }
}

/// The canon store for the app's sim: every call runs on the world queue (through `World.withStory`), because the sim lives on the main
/// thread and the story tables belong to the world queue. One call is one queue hop; a sequence of calls is not atomic, which the
/// canon (one sim, one thread) does not need.
final class QueuedCanon: CanonStore {
    private unowned let world: World
    init(world: World) { self.world = world }

    private func run<T>(_ body: (WorldCanon) -> T) -> T { world.withStory { body(WorldCanon(story: $0)) } }

    func loadEntities() -> [CanonEntity] { run { $0.loadEntities() } }
    func saveEntity(_ e: CanonEntity) -> Bool { run { $0.saveEntity(e) } }
    func saveEntity(_ e: CanonEntity, sprite: EntitySprite) -> Bool { run { $0.saveEntity(e, sprite: sprite) } }
    func loadSprite(entity: String) -> EntitySprite? { run { $0.loadSprite(entity: entity) } }
    func setSpriteHidden(entity: String, _ hidden: Bool) -> Bool { run { $0.setSpriteHidden(entity: entity, hidden) } }
    func loadInterpretations() -> [Interpretation] { run { $0.loadInterpretations() } }
    func saveInterpretation(_ i: Interpretation) -> Bool { run { $0.saveInterpretation(i) } }
    func loadPlants() -> [Plant] { run { $0.loadPlants() } }
    func savePlant(_ p: Plant) -> Bool { run { $0.savePlant(p) } }
    func saveBeat(_ b: StoryBeat) -> Bool { run { $0.saveBeat(b) } }
    func loadBeats(day: String) -> [StoryBeat] { run { $0.loadBeats(day: day) } }
    func loadCurrents() -> CurrentsExport? { run { $0.loadCurrents() } }
    func saveCurrents(_ c: CurrentsExport) { run { $0.saveCurrents(c) } }
    func mintID(prefix: String) -> String { StoryStore.newID(prefix) }
    func nameTaken(_ name: String) -> Bool { run { $0.nameTaken(name) } }
}

extension World {
    /// The canon store the sim uses (see `QueuedCanon`).
    var canonStore: CanonStore { QueuedCanon(world: self) }

    /// Moves `sim` onto this world's canon store, on the world's seed: at launch, and again after New world, so the old currents are
    /// gone from memory and are not saved back. `wrap` lets the dev build log the changes. False when the world has no seed.
    @discardableResult
    func attachCanon(to sim: Sim, wrap: (CanonStore) -> CanonStore = { $0 }) -> Bool {
        guard let seed = withStory({ $0.meta("world_seed") }).flatMap({ UInt64($0) }) else { return false }
        sim.attachCanon(wrap(canonStore), seed: seed)
        return true
    }
}
