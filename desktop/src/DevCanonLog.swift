// DevCanonLog.swift: a CanonStore that logs every change the sim makes to the canon (adds, state changes, removals), for the dev build only.
// It wraps the app's store, forwards every call and, when a save went through, writes the CanonDiff line to run.log. The previous values it
// compares against are read from the inner store once at start and kept as the saves go by.
// The whole file is wrapped in #if JEB_DEV_BUILD, which only dev/run sets, so a release binary carries none of it
// (dev/release/devscan.sh checks that).
#if JEB_DEV_BUILD
import Foundation
import JebSim

final class DevCanonLog: CanonStore {
    private let inner: CanonStore
    private let log: (String) -> Void
    private let calendar: Calendar
    private var entities: [String: CanonEntity] = [:]
    private var plants: [String: Plant] = [:]
    private var interpretations: [String: Interpretation] = [:]
    private var beats: [String: StoryBeat] = [:]
    private var lastCurrents: String?

    init(inner: CanonStore, log: @escaping (String) -> Void, calendar: Calendar = .current) {
        self.inner = inner
        self.log = log
        self.calendar = calendar
        for e in inner.loadEntities() { entities[e.id] = e }
        for p in inner.loadPlants() { plants[p.id] = p }
        for i in inner.loadInterpretations() { interpretations[i.id] = i }
    }

    func loadEntities() -> [CanonEntity] { inner.loadEntities() }
    func loadInterpretations() -> [Interpretation] { inner.loadInterpretations() }
    func loadPlants() -> [Plant] { inner.loadPlants() }
    func loadCurrents() -> CurrentsExport? { inner.loadCurrents() }
    func mintID(prefix: String) -> String { inner.mintID(prefix: prefix) }
    func nameTaken(_ name: String) -> Bool { inner.nameTaken(name) }

    func loadBeats(day: String) -> [StoryBeat] {
        let loaded = inner.loadBeats(day: day)
        for b in loaded where beats[b.id] == nil { beats[b.id] = b }
        return loaded
    }

    func loadSprite(entity: String) -> EntitySprite? { inner.loadSprite(entity: entity) }

    @discardableResult func setSpriteHidden(entity: String, _ hidden: Bool) -> Bool {
        let saved = inner.setSpriteHidden(entity: entity, hidden)
        if saved { log("sim: sprite \(entity) \(hidden ? "hidden" : "shown")") }
        return saved
    }

    @discardableResult func saveEntity(_ e: CanonEntity) -> Bool { logged(e, saved: inner.saveEntity(e)) }
    @discardableResult func saveEntity(_ e: CanonEntity, sprite: EntitySprite) -> Bool { logged(e, saved: inner.saveEntity(e, sprite: sprite)) }

    private func logged(_ e: CanonEntity, saved: Bool) -> Bool {
        if saved {
            if let line = CanonDiff.entity(old: entities[e.id], new: e) { log(line) }
            entities[e.id] = e
        }
        return saved
    }

    @discardableResult func saveInterpretation(_ i: Interpretation) -> Bool {
        let saved = inner.saveInterpretation(i)
        if saved {
            if let line = CanonDiff.interpretation(old: interpretations[i.id], new: i) { log(line) }
            interpretations[i.id] = i
        }
        return saved
    }

    @discardableResult func savePlant(_ p: Plant) -> Bool {
        let saved = inner.savePlant(p)
        if saved {
            if let line = CanonDiff.plant(old: plants[p.id], new: p, calendar: calendar) { log(line) }
            plants[p.id] = p
        }
        return saved
    }

    @discardableResult func saveBeat(_ b: StoryBeat) -> Bool {
        let saved = inner.saveBeat(b)
        if saved {
            if let line = CanonDiff.beat(old: beats[b.id], new: b, calendar: calendar) { log(line) }
            beats[b.id] = b
        }
        return saved
    }

    func saveCurrents(_ c: CurrentsExport) {
        inner.saveCurrents(c)
        let kinds = Dictionary(grouping: c.currents) { "\($0.kind)" }.map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
        let summary = "sim: currents \(c.currents.count) (\(kinds))"
        if summary != lastCurrents { log(summary) }
        lastCurrents = summary
    }
}
#endif
