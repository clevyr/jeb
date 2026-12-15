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
    private let currents: Currents
    private let canonStore: CanonStore

    /// The currents' seed when the caller gives none (the app passes the world's seed).
    public static let defaultCurrentsSeed: UInt64 = 0x4A45_4253

    public init(clock: SimClock, config: SimConfig, stateStore: StoryStateStore, textFit: TextFit, registry: SystemRegistry = SystemRegistry(), currentsSeed: UInt64 = Sim.defaultCurrentsSeed,
                canonStore: CanonStore = InMemoryCanonStore()) {
        self.clock = clock
        self.canonStore = canonStore
        currents = Currents(seed: currentsSeed)
        if let saved = canonStore.loadCurrents() { currents.restore(saved) }
        self.registry = registry
        story = StorySystem(clock: clock, config: config, stateStore: stateStore, textFit: textFit)
        story.onChange = { [weak self] in self?.emit(.storyChanged) }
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
