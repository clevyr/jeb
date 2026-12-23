// The app's story driver (docs/design/story-engine.md 2.9 to 2.11, chunk 3.9). It runs on the main thread and ties the pure parts together:
// the cadence says what is due (Director.step), the driver writes the ask or hands the slot to the local director, takes the model's
// replies in from the store's `story` key, feeds the connector counts to the sim once an hour, and counts the failing days. It also keeps
// when the app was last seen, so a launch or a wake after a long gap gets a catch-up chapter (chunk 3.11).
//
// It re-asks nothing: an ask that is not answered in 15 minutes is marked `local` and the slot is planned locally. Nothing here shows the
// user a message about a failing model; the outage flag is kept for the later inspector only.

import Foundation
import JebSim

final class StoryDirector {
    private let world: World
    private let sim: Sim
    private let settings: UserDefaults
    /// What a reply's drawn sprites are checked against; the app sets it again when the art is reloaded.
    var sprites: SpriteCheck.References
    private var calendar: Calendar { Calendar.current }
    /// Event triggers (a return, people together, a project shift) not yet handled.
    private var triggers: [Date] = []
    /// The first and last time a live record was seen today (memory only; the cadence stretches the working window by them).
    private var activityDay = ""
    private var firstActivity: Date?
    private var lastActivity: Date?
    private var lastSignals: Date?
    /// False under a fixed clock: no chapter, and the last-seen time is left alone.
    private let catchesUp: Bool
    /// Between willSleep and didWake the last-seen time stays put, so the minute ticks of a dark wake do not split the gap.
    private var asleep = false
    private var lastSeenSaved: Date?
    private static let lastSeenKey = "last_seen"
    private static let lastSeenEvery: TimeInterval = 600

    init(world: World, sim: Sim, settings: UserDefaults, sprites: SpriteCheck.References, catchesUp: Bool = true) {
        self.world = world; self.sim = sim; self.settings = settings; self.sprites = sprites; self.catchesUp = catchesUp
    }

    /// Whether three failing working days in a row were counted (read by the later inspector; no user-facing surface).
    var outageFlag: Bool { outage().flag }

    func start() {
        sim.onEvent { [weak self] e in if case .storyTrigger(let at) = e { self?.triggers.append(at); self?.tick() } }
        tick()
    }

    /// The menu's New world: event triggers from the old story are dropped, and the connector counts go into the new one at the next tick.
    func newWorld() {
        triggers.removeAll()
        lastSignals = nil
    }

    // MARK: Catch-up

    /// At launch and on wake: the time since the app was last seen becomes a catch-up chapter. Returns the beats added.
    @discardableResult
    func catchUp(now: Date = nowDate()) -> Int {
        guard catchesUp else { return 0 }
        let last = world.withStory { $0.meta(Self.lastSeenKey) }.flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) }
        saveLastSeen(now: now)   // before the chapter, so a run cut short cannot add it twice
        guard let last else { return 0 }
        let n = sim.catchUpChapter(from: last, to: now)
        if n > 0 {
            log("story: catch-up added \(n) beat(s)")
            trace("catchup", "{\"beats\":\(n),\"gap\":\(Int(now.timeIntervalSince(last)))}", at: now)
        }
        return n
    }

    /// Saves when the app was last seen: every 10 minutes from the tick, at sleep and at shutdown.
    func saveLastSeen(now: Date = nowDate()) {
        guard catchesUp, !asleep else { return }
        lastSeenSaved = now
        try? world.withStory { try $0.setMeta(Self.lastSeenKey, String(Int64(now.timeIntervalSince1970))) }
    }

    func willSleep(now: Date = nowDate()) {
        saveLastSeen(now: now)
        asleep = true
    }

    @discardableResult
    func didWake(now: Date = nowDate()) -> Int {
        asleep = false
        return catchUp(now: now)
    }

    /// A store read saw live records: that is the day's activity.
    func noteActivity(live: [String: LiveRecord], now: Date = nowDate()) {
        guard !live.isEmpty else { return }
        let day = dateKey(of: now, calendar: calendar)
        if day != activityDay { activityDay = day; firstActivity = now }
        lastActivity = now
    }

    /// The `story` key changed: take the replies in. Returns how many entries were acted on.
    @discardableResult
    func takeReplies(_ data: Data, now: Date = nowDate()) -> Int {
        #if JEB_DEV_BUILD
        let note: ((String) -> Void)? = { log($0) }
        #else
        let note: ((String) -> Void)? = nil
        #endif
        trace("ring", "{\"bytes\":\(data.count)}", at: now)
        var empty: [(askID: String, slot: String)] = []   // replies that put no beat on stage, planned once the ring is in
        let n = world.takeStoryReplies(data, now: now, calendar: calendar, note: note, apply: { reply, hit in
            #if JEB_DEV_BUILD
            DevRecord.shared?.reply(reply, at: now)
            #endif
            let r = sim.applyReply(reply, sprites: sprites, slackHit: hit)
            trace("apply", askID: reply.id, "{\"admitted\":\(r.admitted.count),\"rejected\":\(r.rejected.count),\"dropped\":\(r.droppedBeats),\"created\":\(r.created.count),\"departed\":\(r.departed.count),\"interpretations\":\(r.interpretations),\"plants\":\(r.plants)}", at: now)
            if let slot = world.withStory({ $0.ask(reply.id)?.slot }) {
                for case .planLocal(let owed, _) in Director.step(after: r, slot: slot) { empty.append((reply.id, owed)) }
            }
            return r
        })
        for e in empty { planInSim(slot: e.slot, askID: e.askID, "{\"empty\":true}", now: now) }
        trace("take", "{\"acted\":\(n)}", at: now)
        if n > 0 { tick(now: now) }
        return n
    }

    /// The minute tick, a story change or the wait's own time. `localOnly` (a middle stop of a dev time skip) plans a due slot locally
    /// instead of writing an ask, so a long skip never asks the model for slots it skips past; only the skip's last stop may ask.
    func tick(now: Date = nowDate(), localOnly: Bool = false) {
        if lastSeenSaved.map({ abs(now.timeIntervalSince($0)) >= Self.lastSeenEvery }) ?? true { saveLastSeen(now: now) }
        settleOutage(now: now)
        feedSignals(now: now)
        var next: Date?
        for _ in 0..<4 {   // a few slots can be due at once (a late start); never loop on one
            let actions = Director.step(input(now: now))
            guard let action = actions.first else { break }
            switch action {
            case .writeAsk(let slot) where localOnly:
                planLocal(slot: slot, markID: nil, now: now)
            case .writeAsk(let slot):
                guard let askID = world.writeStoryAsk(slot: slot, now: now, stamp: wallDate(now)) else {
                    log("story: ask for \(slot) not written")
                    trace("ask-failed", slot: slot, at: now)
                    schedule(next, now: now); return
                }
                trace("ask", askID: askID, slot: slot, at: now)
                #if JEB_DEV_BUILD
                log("story: ask \(slot) written")
                #endif
                if slot == "event" { triggers.removeAll() }
            case .planLocal(let slot, let markID):
                planLocal(slot: slot, markID: markID, now: now)
            case .wait(let t):
                next = t
            }
            if case .wait = action { break }
        }
        schedule(next, now: now)
    }

    /// Has the local director plan a slot, leaving the ask rows alone.
    private func planInSim(slot: String, askID: String?, _ json: String, now: Date) {
        #if JEB_DEV_BUILD
        DevRecord.shared?.plan(slot: slot, at: now)
        #endif
        sim.planLocal(slot: slot)
        #if JEB_DEV_BUILD
        log("story: slot \(slot) planned locally")
        #endif
        trace("local", askID: askID, slot: slot, json, at: now)
    }

    private func planLocal(slot: String, markID: String?, now: Date) {
        planInSim(slot: slot, askID: markID, "{\"marked\":\(markID != nil)}", now: now)
        let day = dateKey(of: now, calendar: calendar)
        // A slot taken locally with no ask is a `local` row with 0 tries, events included: the cadence counts only sent event asks.
        if let markID { try? world.withStory { try $0.setAskState(markID, "local") } }
        else { try? world.withStory { try $0.insertLocalAsk(day: day, slot: slot, at: now) } }
        if slot == "event" { triggers.removeAll() }
    }

    private func input(now: Date) -> CadenceInput {
        let day = dateKey(of: now, calendar: calendar)
        let rows = world.withStory { $0.asks(day: day) }
        let asks = rows.compactMap { r in
            AskState(rawValue: r.state).map { AskRecord(slot: r.slot, at: Date(timeIntervalSince1970: Double(r.madeAt)), tries: r.tries, state: $0, id: r.id) }
        }
        return CadenceInput(now: now, calendar: calendar, hours: storyHours(settings: settings, env: env),
                            firstActivity: activityDay == day ? firstActivity : nil, lastActivity: activityDay == day ? lastActivity : nil,
                            asks: asks, triggers: triggers, creative: AppFlagsFile.load().creativeDrops)
    }

    /// Wakes at the time the cadence asked for (the minute tick is the fallback). A sim-lane wake, so a dev time skip brings it forward.
    private func schedule(_ at: Date?, now: Date) {
        guard let at, at > now else { simClock.cancel(key: Self.wakeKey, lane: .sim); return }
        simClock.schedule(at: max(at, now.addingTimeInterval(1)), lane: .sim, key: Self.wakeKey) { [weak self] in self?.tick() }
    }

    private static let wakeKey = "story-director"

    /// Once an hour the connectors' anonymous counts (raw_day) go into the sim as signals.
    private func feedSignals(now: Date) {
        if let last = lastSignals, now.timeIntervalSince(last) < 3600 { return }
        lastSignals = now
        let day = dateKey(of: now, calendar: calendar)
        let signals = world.withStory { StorySignals.connectorSignals($0, sinceDay: day, now: now) }
        for s in signals {
            #if JEB_DEV_BUILD
            DevRecord.shared?.signal(s, at: now)
            #endif
            sim.ingest(.signal(s))
        }
    }

    // MARK: Outage

    private func outage() -> OutageState {
        world.withStory { s in OutageState(days: s.meta("outage_days").flatMap { Int($0) } ?? 0, lastDay: s.meta("outage_last")) }
    }

    /// Counts each finished day since the last one counted (at most a week back; yesterday only on the first run).
    private func settleOutage(now: Date) {
        var state = outage()
        let today = dateKey(of: now, calendar: calendar)
        var days: [Date] = []
        for back in 1...7 {
            guard let d = calendar.date(byAdding: .day, value: -back, to: now) else { break }
            let key = dateKey(of: d, calendar: calendar)
            if let last = state.lastDay, key <= last { break }
            days.append(d)
            if state.lastDay == nil { break }
        }
        guard !days.isEmpty, today != state.lastDay else { return }
        for d in days.reversed() {
            let key = dateKey(of: d, calendar: calendar)
            let rows = world.withStory { $0.asks(day: key) }
            let asks = rows.compactMap { r in
                AskState(rawValue: r.state).map { AskRecord(slot: r.slot, at: Date(timeIntervalSince1970: Double(r.madeAt)), tries: r.tries, state: $0, id: r.id) }
            }
            state = Outage.settle(state, day: d, asks: asks, calendar: calendar)
        }
        try? world.withStory { s in
            try s.setMeta("outage_days", String(state.days))
            if let last = state.lastDay { try s.setMeta("outage_last", last) }
        }
        trace("outage", "{\"days\":\(state.days),\"flag\":\(state.flag)}", at: now)
    }

    #if JEB_DEV_BUILD
    /// What the dev inspector shows now (StoryInspector.swift); plants only with `spoilers` on.
    func inspectorInput(spoilers: Bool, skew: TimeInterval, home: String, now: Date = nowDate()) -> InspectorInput {
        let day = dateKey(of: now, calendar: calendar)
        let asks = world.withStory { $0.asks(day: day) }.map {
            InspectorAsk(id: $0.id, slot: $0.slot, state: $0.state, tries: $0.tries, madeAt: Date(timeIntervalSince1970: Double($0.madeAt)))
        }
        let hours = storyHours(settings: settings, env: env)
        let first = activityDay == day ? firstActivity : nil, last = activityDay == day ? lastActivity : nil
        func size(_ path: String) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.int64Value ?? 0 }
        let state = outage()
        let canon = sim.inspect(spoilers: spoilers)
        let sprites = canon.entities.compactMap { e in
            sim.sprite(of: e.id).map { InspectorSprite(id: e.id, name: e.name, w: $0.w, h: $0.h, frames: $0.frames, hidden: $0.hidden) }
        }
        return InspectorInput(now: now, skew: skew, canon: canon, currents: sim.currentsDump(), asks: asks,
                              outageDays: state.days, outageFlag: state.flag, dbBytes: size(home + "/world.db"), walBytes: size(home + "/world.db-wal"),
                              todaySlots: Cadence.slots(on: now, calendar: calendar, hours: hours, first: first, last: last),
                              nextSlot: TimeSkip.target(.nextSlot, now: now, calendar: calendar, hours: hours, first: first, last: last),
                              sprites: sprites, visit: spoilers ? sim.nextVisit() : nil)
    }
    /// The inspector's hide switch.
    func setSpriteHidden(entity: String, _ hidden: Bool) { sim.setSpriteHidden(entity: entity, hidden) }
    #endif

    /// One row in the dev build's trace (DevTrace.swift); nothing in any other build.
    private func trace(_ kind: String, askID: String? = nil, slot: String? = nil, _ json: @autoclosure () -> String = "{}", at: Date) {
        #if JEB_DEV_BUILD
        DevTrace.shared?.record(kind, askID: askID, slot: slot, json: json(), at: at)
        #endif
    }
}
