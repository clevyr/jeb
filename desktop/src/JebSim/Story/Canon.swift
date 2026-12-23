// Canon: what the director keeps (docs/design/story-engine.md 2.8): entities, interpretations and plants, plus the saved
// currents. `CanonStore` is the seam: the app's world implements it over world.db (desktop/src/World/WorldCanon.swift), and
// `InMemoryCanonStore` stands in for it in the sim's own tests. `Canon` holds the rules (anchors, the two-step departure,
// the 14-day gists, when a plant sprouts) and loads from the store and saves
// back: its only state of its own is which add-ons are switched off.
//
// Names are never proposed. An entity is made from a role, a kind, a trait and a look, and `Naming` gives it its name; when no
// name is found the entity is not made (fail closed). A name is checked against the store only through `nameTaken`, a yes or
// no: this module never sees a Slack name.
//
// Deterministic: ids come from the store, time from the caller, the local day from the injected calendar. Foundation only.

import Foundation

public enum EntityRole: String, CaseIterable { case figure, place, thing }
public enum EntityState: String, CaseIterable { case new, here, dormant, leaving, gone }
public enum EntityOrigin: String, CaseIterable { case director, local, addon, legacy }
public enum CanonAuthor: String, CaseIterable { case haiku, local }
public enum PlantState: String, CaseIterable { case hidden, sprouted, dropped }
public enum BeatState: String, CaseIterable { case planned, shown, dropped }

public struct CanonEntity: Equatable {
    public let id: String                 // "e" + 12 hex
    public let role: EntityRole
    public let name: String
    public let kind: String
    public let trait: String
    public let look: String
    public let origin: EntityOrigin
    public let plugin: String             // the add-on that owns it, "core" for the story's own
    public var state: EntityState
    public var anchor: Bool
    public var daysSeen: Int
    public let madeAt: Date
    public var seenAt: Date               // the last time it was seen (a sweep never moves it)
    /// When it went, once gone. While leaving, when it started to leave.
    public var goneAt: Date?
    public init(id: String, role: EntityRole, name: String, kind: String, trait: String, look: String, origin: EntityOrigin = .director, plugin: String = "core",
                state: EntityState = .new, anchor: Bool = false, daysSeen: Int = 0, madeAt: Date, seenAt: Date, goneAt: Date? = nil) {
        self.id = id; self.role = role; self.name = name; self.kind = kind; self.trait = trait; self.look = look; self.origin = origin; self.plugin = plugin
        self.state = state; self.anchor = anchor; self.daysSeen = daysSeen; self.madeAt = madeAt; self.seenAt = seenAt; self.goneAt = goneAt
    }
}

/// What a director decided a current meant: a gist of 48 characters or fewer, kept 14 days.
public struct Interpretation: Equatable {
    public let id: String                 // "i" + 12 hex
    public let currentID: String
    public let entityID: String?
    public let gist: String
    public let author: CanonAuthor
    public let at: Date
    public let expiresAt: Date            // at + 14 days
    public init(id: String, currentID: String, entityID: String?, gist: String, author: CanonAuthor, at: Date, expiresAt: Date) {
        self.id = id; self.currentID = currentID; self.entityID = entityID; self.gist = gist; self.author = author; self.at = at; self.expiresAt = expiresAt
    }
}

/// A hidden, delayed consequence. It never reaches a user surface; only the dev inspector with spoilers on lists it.
public struct Plant: Equatable {
    public let id: String                 // "p" + 12 hex
    public let author: CanonAuthor
    public let madeAt: Date
    public let dueFrom: Date
    public let dueTo: Date
    public let kind: String               // a token: ^[a-z][a-z_]{0,23}$
    public let targetEntity: String?
    public let payload: String            // JSON object text, at most 256 bytes
    public var state: PlantState
    public init(id: String, author: CanonAuthor, madeAt: Date, dueFrom: Date, dueTo: Date, kind: String, targetEntity: String?, payload: String, state: PlantState = .hidden) {
        self.id = id; self.author = author; self.madeAt = madeAt; self.dueFrom = dueFrom; self.dueTo = dueTo; self.kind = kind
        self.targetEntity = targetEntity; self.payload = payload; self.state = state
    }
}

/// A story beat the director planned: a line for the road or the arrival, held until a trip takes it. Kept in the store so a later
/// run (or the app after a restart) still has it. `at` is the earliest it may show; it is only ever shown on the local day `day`.
public struct StoryBeat: Equatable {
    public let id: String                 // "b" + 12 hex
    public let day: String                // the local day it was planned for, 'YYYY-MM-DD'
    public let at: Date
    public let duration: TimeInterval
    public let kind: BeatKind
    public let who: [String]              // entity ids, none to two
    public let cue: Cue
    public let line: String               // the full line, 140 characters or fewer
    public let short: String              // the bubble line, 48 characters or fewer
    public let author: CanonAuthor
    public var state: BeatState
    public let crowd: Int                 // unnamed onlookers drawn with the beat, 0 or more
    public let place: String?             // the entity id of the place it is set in (drawn as a backdrop), when it has one
    public init(id: String, day: String, at: Date, duration: TimeInterval, kind: BeatKind, who: [String], cue: Cue, line: String, short: String,
                author: CanonAuthor, state: BeatState = .planned, crowd: Int = 0, place: String? = nil) {
        self.id = id; self.day = day; self.at = at; self.duration = duration; self.kind = kind; self.who = who; self.cue = cue
        self.line = line; self.short = short; self.author = author; self.state = state; self.crowd = crowd; self.place = place
    }
}

public protocol CanonStore: AnyObject {
    func loadEntities() -> [CanonEntity]
    /// Adds the entity, or updates the lifecycle fields (state, anchor, days seen, seen, gone) and a changed kit of one with that id. False when it cannot be kept.
    @discardableResult func saveEntity(_ e: CanonEntity) -> Bool
    /// `saveEntity` with the entity's drawn sprite, in one write. A sprite is written once: false, and nothing kept, for a second one.
    @discardableResult func saveEntity(_ e: CanonEntity, sprite: EntitySprite) -> Bool
    func loadSprite(entity: String) -> EntitySprite?
    /// Hides or shows an entity's sprite, the one thing about it that changes. False when it has none.
    @discardableResult func setSpriteHidden(entity: String, _ hidden: Bool) -> Bool
    func loadInterpretations() -> [Interpretation]
    @discardableResult func saveInterpretation(_ i: Interpretation) -> Bool
    func loadPlants() -> [Plant]
    @discardableResult func savePlant(_ p: Plant) -> Bool
    /// Adds the beat, or updates the state of one with that id. False when it cannot be kept.
    @discardableResult func saveBeat(_ b: StoryBeat) -> Bool
    /// The beats planned for one local day ('YYYY-MM-DD'), by time then id.
    func loadBeats(day: String) -> [StoryBeat]
    func loadCurrents() -> CurrentsExport?
    func saveCurrents(_ c: CurrentsExport)
    /// A fresh id: the prefix plus 12 lowercase hex digits.
    func mintID(prefix: String) -> String
    /// Whether a name is already in use (ignoring case) by something the generator must not repeat. The world answers from its saved
    /// Slack names and its live entities; the sim only ever learns yes or no.
    func nameTaken(_ name: String) -> Bool
}

public final class InMemoryCanonStore: CanonStore {
    private var entities: [String: CanonEntity] = [:]
    private var interpretations: [String: Interpretation] = [:]
    private var plants: [String: Plant] = [:]
    private var beats: [String: StoryBeat] = [:]
    private var currents: CurrentsExport?
    private var sequence: UInt64 = 0
    private let seed: UInt64
    private let taken: (String) -> Bool

    /// `taken` stands in for the names the world knows and the sim must not see (tests pass a set of names).
    public init(seed: UInt64 = 0x434E_4F4E, taken: @escaping (String) -> Bool = { _ in false }) { self.seed = seed; self.taken = taken }

    public func loadEntities() -> [CanonEntity] { entities.values.sorted { ($0.madeAt, $0.id) < ($1.madeAt, $1.id) } }
    @discardableResult public func saveEntity(_ e: CanonEntity) -> Bool { entities[e.id] = e; return true }
    private var sprites: [String: EntitySprite] = [:]
    @discardableResult public func saveEntity(_ e: CanonEntity, sprite: EntitySprite) -> Bool {
        guard sprites[e.id] == nil else { return false }
        sprites[e.id] = sprite
        return saveEntity(e)
    }
    public func loadSprite(entity: String) -> EntitySprite? { sprites[entity] }
    @discardableResult public func setSpriteHidden(entity: String, _ hidden: Bool) -> Bool {
        guard sprites[entity] != nil else { return false }
        sprites[entity]?.hidden = hidden
        return true
    }
    public func loadInterpretations() -> [Interpretation] { interpretations.values.sorted { ($0.at, $0.id) < ($1.at, $1.id) } }
    @discardableResult public func saveInterpretation(_ i: Interpretation) -> Bool { interpretations[i.id] = i; return true }
    public func loadPlants() -> [Plant] { plants.values.sorted { ($0.dueFrom, $0.id) < ($1.dueFrom, $1.id) } }
    @discardableResult public func savePlant(_ p: Plant) -> Bool { plants[p.id] = p; return true }
    @discardableResult public func saveBeat(_ b: StoryBeat) -> Bool { beats[b.id] = b; return true }
    public func loadBeats(day: String) -> [StoryBeat] { beats.values.filter { $0.day == day }.sorted { ($0.at, $0.id) < ($1.at, $1.id) } }
    /// How many beats are held, any day (for tests).
    public var beatCount: Int { beats.count }
    public func loadCurrents() -> CurrentsExport? { currents }
    public func saveCurrents(_ c: CurrentsExport) { currents = c }

    public func mintID(prefix: String) -> String {
        sequence += 1
        return prefix + hex12(Currents.mix(seed &+ sequence &* 0x9E37_79B9_7F4A_7C15))
    }

    public func nameTaken(_ name: String) -> Bool {
        let n = name.lowercased()
        return taken(name) || entities.values.contains { $0.state != .gone && $0.name.lowercased() == n }
    }
}

/// 12 lowercase hex digits of the low 48 bits.
func hex12(_ x: UInt64) -> String {
    let hex = String(x & 0xFFFF_FFFF_FFFF, radix: 16)
    return String(repeating: "0", count: 12 - hex.count) + hex
}

/// What the dev inspector shows. Plants are listed only with spoilers on.
public struct CanonInspection: Equatable {
    public let entities: [CanonEntity]
    public let interpretations: [Interpretation]
    public let plants: [Plant]
    public init(entities: [CanonEntity], interpretations: [Interpretation], plants: [Plant]) {
        self.entities = entities; self.interpretations = interpretations; self.plants = plants
    }
}

/// What a sweep changed, by id.
public struct CanonSweep: Equatable {
    public var entities: [String] = []
    public var sprouted: [String] = []
    public var dropped: [String] = []
    public var isEmpty: Bool { entities.isEmpty && sprouted.isEmpty && dropped.isEmpty }
}

public final class Canon {
    /// Distinct local days seen before an entity is an anchor.
    public static let anchorDays = 2
    /// A non-anchor unseen this many days goes leaving; an anchor goes dormant.
    public static let leaveAfterDays = 3
    /// A leaving entity unseen this many more days is gone.
    public static let goneAfterLeavingDays = 1
    /// A leaver nobody has said farewell to is given up on after leaving this many days.
    public static let maxLeavingDays = 14
    /// How long a gist is kept.
    public static let interpretationLife: TimeInterval = 14 * 86_400
    public static let maxGist = 48
    public static let maxPayloadBytes = 256

    private let store: CanonStore
    /// The switched-off add-ons' ids: their entities are asleep and the story does not use them. Held in memory only.
    public private(set) var off: Set<String> = []
    let seed: UInt64
    let theme: NameTheme
    let calendar: Calendar

    public init(store: CanonStore, seed: UInt64, theme: NameTheme = .appalachian, calendar: Calendar) {
        self.store = store; self.seed = seed; self.theme = theme; self.calendar = calendar
    }

    // MARK: Entities

    public func entities() -> [CanonEntity] { store.loadEntities() }
    public func entity(_ id: String) -> CanonEntity? { store.loadEntities().first { $0.id == id } }

    /// The sprite drawn for an entity, nil when it has none. A hidden one draws the kit.
    public func sprite(of id: String) -> EntitySprite? { store.loadSprite(entity: id) }

    // MARK: Add-ons

    /// Whether the entity's add-on is switched off.
    public func isOff(_ e: CanonEntity) -> Bool { off.contains(e.plugin) }
    /// The entities the story may use: those of a switched-off add-on are left out.
    public func usableEntities() -> [CanonEntity] { entities().filter { !isOff($0) } }

    /// Switches an add-on off: its new, here and leaving entities go dormant (so no farewell is given). Gone stays gone. "core" cannot sleep.
    public func sleep(plugin: String) {
        guard plugin != "core" else { return }
        off.insert(plugin)
        for var e in store.loadEntities() where e.plugin == plugin && (e.state == .new || e.state == .here || e.state == .leaving) {
            e.state = .dormant
            e.goneAt = nil
            store.saveEntity(e)
        }
    }

    /// Switches it on again: its dormant entities are here and seen at `now`. Days seen and anchor stay, so toggling earns nothing.
    public func wake(plugin: String, now: Date) {
        guard off.remove(plugin) != nil else { return }
        for var e in store.loadEntities() where e.plugin == plugin && e.state == .dormant {
            e.state = .here
            e.seenAt = now
            store.saveEntity(e)
        }
    }

    private static func isKind(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard (1...16).contains(u.count), u[0] >= 0x61 && u[0] <= 0x7A else { return false }
        return u.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x20 || $0 == 0x2D }
    }

    /// Makes an entity in state `new` and names it with `Naming`. Nil (nothing saved) when the kind or trait is out of shape or no name is found.
    public func create(role: EntityRole, kind: String, trait: String, look: String, origin: EntityOrigin = .director, now: Date) -> CanonEntity? {
        guard Self.isKind(kind), (1...48).contains(trait.count), !look.isEmpty else { return nil }
        let id = store.mintID(prefix: "e")
        guard let name = Naming.name(seed: seed, theme: theme, role: role, id: id, taken: { [store] in store.nameTaken($0) }) else { return nil }
        let e = CanonEntity(id: id, role: role, name: name, kind: kind, trait: trait, look: look, origin: origin, state: .new, madeAt: now, seenAt: now)
        return store.saveEntity(e) ? e : nil
    }

    /// Makes an entity from a kit a director proposed, or from none: the kit is admitted by the gate's rule 4a (else a kit is derived from
    /// the new id, the kind and the trait) and kept as look grammar 2. Nil (nothing saved) as for `create(role:kind:trait:look:...)`.
    public func create(role: EntityRole, kind: String, trait: String, kit: Kit?, sprite: EntitySprite? = nil, origin: EntityOrigin = .director, plugin: String = "core", now: Date) -> CanonEntity? {
        guard Self.isKind(kind), (1...48).contains(trait.count) else { return nil }
        let id = store.mintID(prefix: "e")
        guard let name = Naming.name(seed: seed, theme: theme, role: role, id: id, taken: { [store] in store.nameTaken($0) }) else { return nil }
        let admitted = StoryGate.admitKit(kit).kit ?? KitDerive.derive(id: id, kind: kind, role: role, trait: trait)
        let e = CanonEntity(id: id, role: role, name: name, kind: kind, trait: trait, look: KitLook.encode(admitted), origin: origin, plugin: plugin, state: .new, madeAt: now, seenAt: now)
        // A checked sprite goes in the same write as its entity.
        let saved = sprite.map { store.saveEntity(e, sprite: $0) } ?? store.saveEntity(e)
        return saved ? e : nil
    }

    /// Rewrites the `on:<ref>` of a just-made entity's kit to the id the ref resolved to (the director maps a reply's refs once every newcomer exists).
    /// Nothing changes when the entity or its kit is missing or the kit does not rest on `ref`.
    func relink(_ id: String, from ref: String, to target: String) {
        guard let e = entity(id) else { return }
        var kit = self.kit(of: e)
        guard case .on(let r) = kit.rests, r == ref else { return }
        kit.rests = .on(target)
        store.saveEntity(CanonEntity(id: e.id, role: e.role, name: e.name, kind: e.kind, trait: e.trait, look: KitLook.encode(kit), origin: e.origin, plugin: e.plugin, state: e.state,
                                     anchor: e.anchor, daysSeen: e.daysSeen, madeAt: e.madeAt, seenAt: e.seenAt, goneAt: e.goneAt))
    }

    /// The kit an entity draws: its stored look read as grammar 2 or 1, or derived when the look holds none the bible admits.
    public func kit(of e: CanonEntity) -> Kit { KitLook.read(e.look, id: e.id, kind: e.kind, role: e.role, trait: e.trait) }

    /// Notes an entity seen at `now`: new becomes here, a leaving or dormant one comes back to here, and the days-seen count goes up once
    /// per distinct local day. Two days make an anchor. A gone entity stays gone. Returns the entity as saved.
    @discardableResult
    public func see(_ id: String, now: Date) -> CanonEntity? {
        guard var e = entity(id), e.state != .gone, !isOff(e) else { return nil }
        let firstSight = e.state == .new
        if firstSight || !calendar.isDate(now, inSameDayAs: e.seenAt) { e.daysSeen += 1 }
        if e.daysSeen >= Self.anchorDays { e.anchor = true }
        e.state = .here
        e.goneAt = nil
        e.seenAt = max(e.seenAt, now)
        return store.saveEntity(e) ? e : nil
    }

    /// The model asked for this entity to leave: step one of the two-step departure. A new, here or dormant entity goes to `leaving`
    /// (a farewell is owed); `sweep` takes it to `gone` once it has been unseen long enough, and the local director gives the farewell
    /// in between. An entity already leaving or gone is left alone. Returns the entity as saved, nil when nothing changed.
    @discardableResult
    public func depart(_ id: String, now: Date) -> CanonEntity? {
        guard var e = entity(id), !isOff(e), e.state == .new || e.state == .here || e.state == .dormant else { return nil }
        e.state = .leaving
        e.goneAt = now
        return store.saveEntity(e) ? e : nil
    }

    // MARK: Sweep

    /// Whether a farewell has been planned for a leaver since it started leaving, shown or not. Beats are filed by day, and a catch-up
    /// files them on the day it shows them, after the day it plans at: those days are read too.
    public func farewelled(_ e: CanonEntity, now: Date) -> Bool {
        guard e.state == .leaving, let since = e.goneAt else { return false }
        let ahead = Int(Limits.catchUpSummaryOver / 86_400)
        return (-ahead...Self.maxLeavingDays).contains { k in
            beats(day: dateKey(of: calendar.date(byAdding: .day, value: -k, to: now) ?? now, calendar: calendar))
                .contains { $0.kind == .farewell && $0.who.contains(e.id) && $0.at >= since }
        }
    }

    /// The daily upkeep at `now`: entities step along their lifecycle (one step each; a leaver goes only once its farewell is planned, or
    /// after `maxLeavingDays`), hidden plants sprout when their time has come
    /// (late ones too) or drop when their target is gone. Returns what changed.
    @discardableResult
    public func sweep(now: Date) -> CanonSweep {
        var out = CanonSweep()
        let day: TimeInterval = 86_400
        let all = store.loadEntities()
        for var e in all where e.state != .gone {
            let unseen = now.timeIntervalSince(e.seenAt)
            let before = e.state, since = e.goneAt
            switch e.state {
            case .new, .here:
                if unseen >= Double(Self.leaveAfterDays) * day {
                    e.state = e.anchor ? .dormant : .leaving
                    if e.state == .leaving { e.goneAt = now }
                }
            case .leaving:
                if e.goneAt == nil { e.goneAt = now }   // a leaver kept from before the start was noted counts from here
                let waited = now.timeIntervalSince(e.goneAt ?? now) >= Double(Self.maxLeavingDays) * day
                if waited || (unseen >= Double(Self.leaveAfterDays + Self.goneAfterLeavingDays) * day && farewelled(e, now: now)) { e.state = .gone; e.goneAt = now }
            case .dormant, .gone: break
            }
            if e.state != before || e.goneAt != since, store.saveEntity(e), e.state != before { out.entities.append(e.id) }
        }
        let goneIDs = Set(store.loadEntities().filter { $0.state == .gone }.map(\.id))
        for var p in store.loadPlants() where p.state == .hidden {
            if let t = p.targetEntity, goneIDs.contains(t) {
                p.state = .dropped
                if store.savePlant(p) { out.dropped.append(p.id) }
            } else if Plants.sproutTime(p, seed: seed) <= now {
                p.state = .sprouted
                if store.savePlant(p) { out.sprouted.append(p.id) }
            }
        }
        return out
    }

    // MARK: Interpretations

    /// Keeps a gist about a current for 14 days. Nil when the gist is empty or over 48 characters.
    @discardableResult
    public func interpret(current: String, entity: String? = nil, gist: String, author: CanonAuthor, now: Date) -> Interpretation? {
        guard (1...Self.maxGist).contains(gist.count) else { return nil }
        let i = Interpretation(id: store.mintID(prefix: "i"), currentID: current, entityID: entity, gist: gist, author: author, at: now, expiresAt: now.addingTimeInterval(Self.interpretationLife))
        return store.saveInterpretation(i) ? i : nil
    }

    /// A current read again: adds the new gist and keeps the old ones until each expires.
    @discardableResult
    public func reinterpret(current: String, entity: String? = nil, gist: String, author: CanonAuthor, now: Date) -> Interpretation? {
        interpret(current: current, entity: entity, gist: gist, author: author, now: now)
    }

    /// The interpretations still live at `now` (one that expires at exactly `now` is not), oldest first.
    public func liveInterpretations(now: Date) -> [Interpretation] { store.loadInterpretations().filter { $0.expiresAt > now } }

    /// Their gists: what the ask lists as "do not repeat" and what `Novelty` compares against.
    public func liveGists(now: Date) -> [String] { liveInterpretations(now: now).map(\.gist) }

    // MARK: Plants

    /// Plants a hidden consequence due between `dueFrom` and `dueTo` (1 to 3 days apart). Nil when the window, kind or payload is out of shape.
    @discardableResult
    public func plant(author: CanonAuthor, kind: String, target: String? = nil, payload: String, dueFrom: Date, dueTo: Date, now: Date) -> Plant? {
        let span = dueTo.timeIntervalSince(dueFrom)
        guard span >= 86_400, span <= 3 * 86_400, payload.utf8.count <= Self.maxPayloadBytes, !payload.isEmpty else { return nil }
        let k = Array(kind.utf8)
        guard (1...24).contains(k.count), k[0] >= 0x61 && k[0] <= 0x7A, k.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F }) else { return nil }
        let p = Plant(id: store.mintID(prefix: "p"), author: author, madeAt: now, dueFrom: dueFrom, dueTo: dueTo, kind: kind, targetEntity: target, payload: payload)
        return store.savePlant(p) ? p : nil
    }

    // MARK: Beats

    /// The beats planned for a local day, by time then id.
    public func beats(day: String) -> [StoryBeat] { store.loadBeats(day: day) }

    /// Keeps a beat (or its new state). False when its text, who or day is out of shape, or the store refuses it.
    @discardableResult
    public func saveBeat(_ b: StoryBeat) -> Bool {
        guard (1...140).contains(b.line.count), (1...48).contains(b.short.count), b.day.count == 10, b.crowd >= 0 else { return false }
        return store.saveBeat(b)
    }

    /// A fresh beat id: "b" and 12 hex digits.
    public func newBeatID() -> String { store.mintID(prefix: "b") }

    // MARK: Inspector

    /// What the dev inspector shows. The plants are listed only when `spoilers` is on.
    public func inspect(spoilers: Bool) -> CanonInspection {
        CanonInspection(entities: store.loadEntities(), interpretations: store.loadInterpretations(), plants: spoilers ? store.loadPlants() : [])
    }
}
