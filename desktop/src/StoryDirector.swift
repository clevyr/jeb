// The app's story driver (docs/design/story-engine.md 2.9 to 2.11, chunk 3.9). It runs on the main thread and ties the pure parts together:
// the cadence says what is due (Director.step), the driver writes the ask or hands the slot to the local director, takes the model's
// replies in from the store's `story` key, feeds the connector counts to the sim once an hour, and counts the failing days.
//
// It re-asks nothing: an ask that is not answered in 15 minutes is marked `local` and the slot is planned locally. Nothing here shows the
// user a message about a failing model; the outage flag is kept for the later inspector only.

import Foundation
import JebSim

final class StoryDirector {
    private let world: World
    private let sim: Sim
    private let settings: UserDefaults
    private var calendar: Calendar { Calendar.current }
    /// Event triggers (a return, people together, a project shift) not yet handled.
    private var triggers: [Date] = []
    /// The first and last time a live record was seen today (memory only; the cadence stretches the working window by them).
    private var activityDay = ""
    private var firstActivity: Date?
    private var lastActivity: Date?
    private var lastSignals: Date?
    private var timer: Timer?

    init(world: World, sim: Sim, settings: UserDefaults) {
        self.world = world; self.sim = sim; self.settings = settings
    }

    /// Whether three failing working days in a row were counted (read by the later inspector; no user-facing surface).
    var outageFlag: Bool { outage().flag }

    func start() {
        sim.onEvent { [weak self] e in if case .storyTrigger(let at) = e { self?.triggers.append(at); self?.tick() } }
        tick()
    }

    /// A store read saw live records: that is the day's activity.
    func noteActivity(live: [String: LiveRecord], now: Date = Date()) {
        guard !live.isEmpty else { return }
        let day = dateKey(of: now, calendar: calendar)
        if day != activityDay { activityDay = day; firstActivity = now }
        lastActivity = now
    }

    /// The `story` key changed: take the replies in. Returns how many entries were acted on.
    @discardableResult
    func takeReplies(_ data: Data, now: Date = Date()) -> Int {
        let n = world.takeStoryReplies(data, now: now, calendar: calendar, apply: { [sim] reply, hit in sim.applyReply(reply, slackHit: hit) })
        if n > 0 { tick(now: now) }
        return n
    }

    /// The minute tick, a story change or the wait's own time.
    func tick(now: Date = Date()) {
        settleOutage(now: now)
        feedSignals(now: now)
        var next: Date?
        for _ in 0..<4 {   // a few slots can be due at once (a late start); never loop on one
            let actions = Director.step(input(now: now))
            guard let action = actions.first else { break }
            switch action {
            case .writeAsk(let slot):
                if world.writeStoryAsk(slot: slot, now: now) == nil { log("story: ask for \(slot) not written"); schedule(next, now: now); return }
                if slot == "event" { triggers.removeAll() }
            case .planLocal(let slot, let markID):
                sim.planLocal(slot: slot)
                let day = dateKey(of: now, calendar: calendar)
                // A slot taken locally with no ask is a `local` row with 0 tries, events included: the cadence counts only sent event asks.
                if let markID { try? world.withStory { try $0.setAskState(markID, "local") } }
                else { try? world.withStory { try $0.insertLocalAsk(day: day, slot: slot, at: now) } }
                if slot == "event" { triggers.removeAll() }
            case .wait(let t):
                next = t
            }
            if case .wait = action { break }
        }
        schedule(next, now: now)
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

    /// Wakes at the time the cadence asked for (the minute tick is the fallback).
    private func schedule(_ at: Date?, now: Date) {
        timer?.invalidate(); timer = nil
        guard let at, at > now else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(1, at.timeIntervalSince(now)), repeats: false) { [weak self] _ in self?.tick() }
    }

    /// Once an hour the connectors' anonymous counts (raw_day) go into the sim as signals.
    private func feedSignals(now: Date) {
        if let last = lastSignals, now.timeIntervalSince(last) < 3600 { return }
        lastSignals = now
        let day = dateKey(of: now, calendar: calendar)
        let signals = world.withStory { StorySignals.connectorSignals($0, sinceDay: day, now: now) }
        for s in signals { sim.ingest(.signal(s)) }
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
    }
}
