// The sim facade: one object that takes the player stream and hands out snapshots and events. The app (and the tests, and
// the scripted day) feed it what the player's side did (`ingest`), pull what is true now (`snapshot`), and subscribe to
// what moved on its own (`onEvent`). It owns the story system and the registry run that fills the farm-meaning half;
// nothing outside it needs either. Frame-clock fields (the stitch's clock, the star's clock, the acted-out record's
// events and trucks) stay in the scene: they depend on a scene's own frame clock, not on the sim.

import Foundation

/// What the player's side did, in the order it happened.
public enum PlayerEvent {
    case live([String: LiveRecord])   // the sessions' records, replacing the live set
    case areas(Areas)                 // the areas read from the store
    case farm(Farm)                   // the farm read from the store
    case minute                       // the minute's look again, on the records already taken in (the story's decisions on the clock)
    case signal(Signal)               // an anonymous fact from outside the sessions (the world's connector counts, the workday); pooled into the currents
}

/// What moved on its own.
public enum SimEvent {
    case storyChanged                 // what the story shows changed at a deadline
    case storyTrigger(Date)           // a return, people together or a project shift just happened: a reason to ask the model (the cadence debounces it)
}

/// What is true now: the story's view, the farm's snapshot (meaning half and the registered systems, holidays included),
/// and what a scene needs to look a camp up. `debug` is the story's measuring string, byte for byte.
public struct SimSnapshot {
    public let now: Date
    public let story: StoryView
    public let farm: FarmSnapshot
    public let areas: Areas
    public let records: [String: LiveRecord]   // each session's record: live, else its last
    public let debug: String
    public var holidays: [String] { farm.holidays }
    /// The session's record: live, else its last.
    public func record(of token: String) -> LiveRecord? { records[token] }
}

public final class Sim {
    public let registry: SystemRegistry
    private let clock: SimClock
    private let story: StorySystem
    private var farm = Farm()
    private var handlers: [(SimEvent) -> Void] = []
    private var currents: Currents
    private var canonStore: CanonStore
    private var currentsSeed: UInt64
    private let textFit: TextFit
    private var beatSource: LocalBeatSource?

    /// The currents' seed when the caller gives none (the app passes the world's seed).
    public static let defaultCurrentsSeed: UInt64 = 0x4A45_4253

    public init(clock: SimClock, config: SimConfig, stateStore: StoryStateStore, textFit: TextFit, registry: SystemRegistry = SystemRegistry(), currentsSeed: UInt64 = Sim.defaultCurrentsSeed,
                canonStore: CanonStore = InMemoryCanonStore()) {
        self.clock = clock
        self.canonStore = canonStore
        self.currentsSeed = currentsSeed
        self.textFit = textFit
        currents = Currents(seed: currentsSeed)
        if let saved = canonStore.loadCurrents() { currents.restore(saved) }
        self.registry = registry
        story = StorySystem(clock: clock, config: config, stateStore: stateStore, textFit: textFit)
        story.eggSeed = currentsSeed
        story.onChange = { [weak self] in self?.emit(.storyChanged) }
        let source = LocalBeatSource { [weak self] cue, at in self?.takeBeat(cue: cue, at: at) }
        beatSource = source
        story.beatSource = source
    }

    /// The canon over the store, on the clock's calendar now (the canon keeps no state of its own).
    private var canon: Canon { Canon(store: canonStore, seed: currentsSeed, theme: .appalachian, calendar: clock.calendar) }

    /// Takes the due beat and resolves what it draws (nil cast when it draws nothing): its live figures as people, things, its place and a
    /// crowd of seeded onlookers, each with its kit (no per-beat counts; the Stage draws what fits). The caller shows it for the beat's
    /// cue slot (road, arrive or stay).
    private func takeBeat(cue: Cue, at: Date) -> TakenBeat? {
        let c = canon
        guard let b = StoryLocal.take(canon: c, cue: cue, at: at) else { return nil }
        return TakenBeat(id: b.id, short: b.short, kind: b.kind, duration: b.duration, cast: Self.cast(of: b, canon: c))
    }

    static func cast(of b: StoryBeat, canon c: Canon) -> StageCast? {
        let entities = c.entities()
        func live(_ id: String) -> CanonEntity? { entities.first { $0.id == id && $0.state != .gone } }
        let named = b.who.compactMap(live)
        let people = named.filter { $0.role == .figure }
        let things = named.filter { $0.role == .thing }
        let placeEntity = (b.place.flatMap(live).flatMap { $0.role == .place ? $0 : nil }) ?? named.first { $0.role == .place }
        let crowdCount = max(0, b.crowd)
        var kits: [String: Kit] = [:]
        for e in people + things + (placeEntity.map { [$0] } ?? []) { kits[e.id] = c.kit(of: e) }
        let grounded = StoryGate.ground(kits, members: Set(kits.keys)).kits
        // The sprite is read here, once per cast, as the kit is; a hidden one is left out.
        func stage(_ e: CanonEntity) -> StageKit {
            let k = grounded[e.id]!
            return StageKit(id: e.id, kit: k.json, rests: k.rests.text, sprite: c.sprite(of: e.id).flatMap { $0.hidden ? nil : $0 })
        }
        let crowd = (0..<crowdCount).map { i -> StageKit in
            let k = KitDerive.crowd(beat: b.id, index: i)
            return StageKit(id: "\(b.id)#\(i)", kit: k.json, rests: k.rests.text)
        }
        guard !people.isEmpty || !things.isEmpty || !crowd.isEmpty || placeEntity != nil else { return nil }
        return StageCast(beat: b.id, people: people.map(stage), things: things.map(stage), crowd: crowd, place: placeEntity.map(stage), order: b.who.filter { id in (people + things).contains { $0.id == id } })
    }

    /// The sprite drawn for an entity, nil when it has none.
    public func sprite(of entity: String) -> EntitySprite? { canonStore.loadSprite(entity: entity) }

    /// Hides or shows an entity's sprite; a cast already on stage keeps what it was built with. False when it has none.
    @discardableResult
    public func setSpriteHidden(entity: String, _ hidden: Bool) -> Bool { canonStore.setSpriteHidden(entity: entity, hidden) }

    /// Moves the sim onto the world's canon store (the app starts with the in-memory one, before the world is open): the currents are
    /// rebuilt on `seed` and restored from what the store saved. Call it before any signal comes in that should be kept.
    public func attachCanon(_ store: CanonStore, seed: UInt64) {
        canonStore = store
        currentsSeed = seed
        story.eggSeed = seed
        currents = Currents(seed: seed)
        if let saved = store.loadCurrents() { currents.restore(saved) }
    }

    /// Takes a parsed model reply in at the clock's now (`Director.apply`) and saves the currents. `slackHit` says whether a text holds a
    /// stored Slack name; the sim never sees the names.
    @discardableResult
    public func applyReply(_ reply: DirectorReply, sprites: SpriteCheck.References? = nil, slackHit: (String) -> Bool) -> ApplyResult {
        let r = Director.apply(reply, canon: canon, currents: currents, fit: textFit, sprites: sprites, slackHit: slackHit, now: clock.now)
        canonStore.saveCurrents(currents.export())
        return r
    }

    /// Plans the local director's beats for a slot ("am", "pm", or "event" for an event slot) at the clock's now, and saves the currents.
    /// The app's story driver calls it when the cadence says the slot goes to the local director.
    public func planLocal(slot: String) { plan(slot: slot, at: clock.now) }

    /// Replays the slots of the working days in (`from`, `to`], 11:00 "am" and 14:00 "pm" local, through the same code as `planLocal`.
    /// Returns how many slots it planned.
    @discardableResult
    public func catchUp(from: Date, to: Date) -> Int {
        let times = StoryLocal.slotTimes(from: from, to: to, calendar: clock.calendar)
        for t in times { plan(slot: t.slot, at: t.at) }
        return times.count
    }

    /// The catch-up chapter for the time from `from` (last seen) to `to` (now), chunk 3.11: the local director plans at past points in
    /// the gap, or makes one summary beat for a long one, all filed on `to`'s day. Returns the beats added.
    @discardableResult
    public func catchUpChapter(from: Date, to: Date) -> Int {
        switch CatchUp.decide(from: from, to: to) {
        case .nothing:
            return 0
        case .summary:
            let beat = StoryLocal.remark(StoryLocalPool.summaryLines, slot: "catchup", at: to.addingTimeInterval(-StoryLocal.beatSpacing), showOn: to, canon: canon, fit: textFit)
            return beat == nil ? 0 : 1
        case .chapter(let points):
            var added = 0
            for (i, at) in points.enumerated() {
                // one beat a point; a point with nothing to say leaves its share to a later one
                let limit = Limits.catchUpBeats - added - (points.count - 1 - i)
                added += StoryLocal.plan(slot: "catchup\(i + 1)", now: at, currents: currents, canon: canon, fit: textFit, limit: limit, showOn: to).beats.count
            }
            canonStore.saveCurrents(currents.export())
            if added == 0, let last = points.last,
               StoryLocal.remark(StoryLocalPool.quietLines, slot: "catchup", at: last, showOn: to, canon: canon, fit: textFit) != nil { added = 1 }
            return added
        }
    }

    private func plan(slot: String, at: Date) {
        StoryLocal.plan(slot: slot, now: at, currents: currents, canon: canon, fit: textFit)
        canonStore.saveCurrents(currents.export())
    }

    /// Takes one thing the player's side did in; the story decides. Events fire to the subscribers, in the order they subscribed.
    public func ingest(_ e: PlayerEvent) {
        switch e {
        case .live(let records):
            let before = story.liveRecords
            story.ingest(live: records)
            let signals = SessionSignals.derive(prev: before, next: records, now: clock.now, calendar: clock.calendar)
            for sig in signals { currents.feed(sig) }
            if !signals.isEmpty { canonStore.saveCurrents(currents.export()) }
            if signals.contains(where: { [.returned, .together, .projectShift].contains($0.kind) }) { emit(.storyTrigger(clock.now)) }
        case .signal(let sig):
            currents.feed(sig)
            canonStore.saveCurrents(currents.export())
        case .areas(let areas): story.noteAreas(areas)
        case .farm(let f): farm = f
        case .minute: story.ingest(live: story.liveRecords)
        }
    }

    /// The currents as canonical bytes at the clock's now (see `Currents.dump`). For tests and the dev inspector.
    public func currentsDump() -> String { currents.dump(now: clock.now) }

    /// The canon for the dev inspector; plants only with `spoilers` on.
    public func inspect(spoilers: Bool) -> CanonInspection { canon.inspect(spoilers: spoilers) }

    /// The easter egg visit in progress or the next one (a spoiler: only the dev inspector asks). Nil when none falls within a year.
    public func nextVisit() -> EggVisit? { EasterEggs.next(after: clock.now, seed: currentsSeed, calendar: clock.calendar) }

    /// Decide again now (the scenes ran while the story stood still, or a deadline is due); `storyChanged` fires if what it shows changed.
    public func tick() { story.tick() }

    /// What is true now. `isNight` is the night flag the caller drew its scene with, when that is not the clock's (a scene is
    /// rebuilt at the minute night begins, so it can lag the clock by up to one).
    public func snapshot(isNight: Bool? = nil) -> SimSnapshot {
        let now = clock.now
        let view = story.view(now: now)
        let shown = story.liveRecords.filter { $0.value.isCurrent(now: now) && !$0.value.hidden }
        let meaning = FarmSnapshot.meaning(view: view, shown: shown, isNight: isNight ?? story.isNight)
        let filled = registry.run(farm: farm, now: now, calendar: clock.calendar, meaning: meaning)
        return SimSnapshot(now: now, story: view, farm: filled, areas: story.areas, records: story.records, debug: story.debug)
    }

    /// Calls `handler` for every event from now on; any number of subscribers.
    public func onEvent(_ handler: @escaping (SimEvent) -> Void) { handlers.append(handler) }

    private func emit(_ e: SimEvent) { for h in handlers { h(e) } }
}

/// The story's beat source: asks the sim for a due beat and keeps nothing itself.
private final class LocalBeatSource: StoryBeatSource {
    private let take: (Cue, Date) -> TakenBeat?
    init(_ take: @escaping (Cue, Date) -> TakenBeat?) { self.take = take }
    func takeBeat(cue: Cue, at: Date) -> TakenBeat? { take(cue, at) }
}
