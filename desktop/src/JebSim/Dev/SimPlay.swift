// The synthetic player (measuring and tests only): `jebsim play --days N --seed S`. A fixed Monday start, a SplitMix64-driven player
// (sessions that come and go over the day, a few signals) and the app's director loop (Director.step every sim minute on a manual
// clock, the local director taking each slot). With `creative` on, asks are made but never answered: they pass their 15 minutes, the
// slot goes local and the outage count rises. All output goes to a sink as deterministic text lines: a line per day, then the canon.
// Pure of the machine: the calendar (and so the zone) comes from the caller, nothing reads the clock or the disk.
//
// Foundation only.

import Foundation

public enum SimPlay {
    /// The first day played, a Monday, at local midnight.
    public static let startDay = DateComponents(year: 2026, month: 12, day: 14)

    /// The world seed the played canon and currents are built on.
    public static let worldSeed = Sim.defaultCurrentsSeed

    private struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &+ 0x9E37_79B9_7F4A_7C15; return Currents.mix(state) }
        /// 0..<n
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
        mutating func chance(_ n: Int) -> Bool { int(n) == 0 }
    }

    private struct PlaySession { let token: String; let area: String; let from: Int; let to: Int; let busyFrom: Int }
    private struct PlaySignal { let minute: Int; let signal: (kind: SignalKind, source: SourceKind, count: Int) }
    private struct AskRow { var id: String; var slot: String; var at: Date; var tries: Int; var state: AskState }

    private struct PlayFit: TextFit { func lines(_ s: String) -> [String] { bubbleLines(s, chars: 30) } }

    private static let tokens = ["aa11", "bb22", "cc33"]
    private static let areas = ["a1b2c3d4", "0f1e2d3c", "55aa66bb"]

    /// A day of the player, drawn in a fixed order from the seed: a workday has one to three sessions (one in six runs late), connector counts at
    /// two hours and now and then a project shift; a weekend day has a short session now and then.
    private static func plan(working: Bool, rng: inout Rng) -> (sessions: [PlaySession], signals: [PlaySignal]) {
        var sessions: [PlaySession] = []
        var signals: [PlaySignal] = []
        if working {
            for i in 0..<(1 + rng.int(3)) {
                let from = 450 + rng.int(180)
                let to = from + 60 + rng.int(240)
                sessions.append(PlaySession(token: tokens[i], area: areas[rng.int(areas.count)], from: from, to: to, busyFrom: rng.chance(2) ? from + 30 : -1))
            }
            if rng.chance(6) {
                let from = 1260 + rng.int(90)
                sessions.append(PlaySession(token: tokens[0], area: areas[0], from: from, to: from + 60 + rng.int(60), busyFrom: -1))
            }
            for hour in [10, 15] where rng.chance(2) {
                signals.append(PlaySignal(minute: hour * 60 + rng.int(60), signal: (.connector, .slack, 1 + rng.int(4))))
            }
            if rng.chance(5) { signals.append(PlaySignal(minute: 600 + rng.int(300), signal: (.projectShift, .workday, 1))) }
        } else if rng.chance(4) {
            let from = 600 + rng.int(300)
            sessions.append(PlaySession(token: tokens[0], area: areas[1], from: from, to: from + 30 + rng.int(90), busyFrom: -1))
        }
        signals.sort { $0.minute < $1.minute }
        return (sessions, signals)
    }

    /// Plays `days` days from `startDay` in `calendar` and writes the output lines to `out`.
    public static func run(days: Int, seed: UInt64, creative: Bool, calendar: Calendar, out: (String) -> Void) {
        guard let first = calendar.date(from: startDay) else { return }
        let hours = Limits.defaultHours
        let clock = ManualSimClock(now: first, calendar: calendar)
        let store = InMemoryCanonStore(seed: 0x57)
        let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: PlayFit(), currentsSeed: worldSeed, canonStore: store)
        var rng = Rng(state: seed)
        var triggers: [Date] = []
        sim.onEvent { e in if case .storyTrigger(let at) = e { triggers.append(at) } }
        var rows: [String: [AskRow]] = [:]
        var firstActivity: Date?, lastActivity: Date?
        var outage = OutageState()
        var nextAsk = 0

        out("play days=\(days) seed=\(seed) creative=\(creative ? "on" : "off") start=\(dateKey(of: first, calendar: calendar)) zone=\(calendar.timeZone.identifier) hours=\(hours.start)-\(hours.end)")
        var dayKeys: [String] = []
        for d in 0..<max(0, days) {
            guard let dayStart = calendar.date(byAdding: .day, value: d, to: first), let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { break }
            let key = dateKey(of: dayStart, calendar: calendar)
            dayKeys.append(key)
            let working = StoryLocal.isWorkingDay(dayStart, calendar: calendar)
            let today = plan(working: working, rng: &rng)
            firstActivity = nil; lastActivity = nil
            var minutes = 0, signalIndex = 0
            var t = dayStart
            while t < dayEnd {
                let minute = Int(t.timeIntervalSince(dayStart)) / 60
                clock.advance(to: t)
                var live: [String: LiveRecord] = [:]
                for s in today.sessions where minute >= s.from && minute < s.to {
                    var rec: [String: Any] = ["v": 1, "at": t.timeIntervalSince1970 * 1000, "frame": 0, "area": s.area]
                    if s.busyFrom >= 0, minute >= s.busyFrom, minute < s.busyFrom + 30 { rec["busy"] = true }
                    if let r = LiveRecord(rec) { live[s.token] = r }
                }
                sim.ingest(.live(live))
                if !live.isEmpty { minutes += 1; if firstActivity == nil { firstActivity = t }; lastActivity = t }
                while signalIndex < today.signals.count, today.signals[signalIndex].minute <= minute {
                    let s = today.signals[signalIndex].signal
                    sim.ingest(.signal(Signal(kind: s.kind, source: s.source, count: s.count, at: t)))
                    signalIndex += 1
                }
                sim.ingest(.minute)

                // The app's tick: a few slots can be due at once; never loop on one.
                for _ in 0..<4 {
                    let asks = (rows[key] ?? []).map { AskRecord(slot: $0.slot, at: $0.at, tries: $0.tries, state: $0.state, id: $0.id) }
                    let input = CadenceInput(now: t, calendar: calendar, hours: hours, firstActivity: firstActivity, lastActivity: lastActivity, asks: asks, triggers: triggers, creative: creative)
                    guard let action = Director.step(input).first else { break }
                    if case .wait = action { break }
                    switch action {
                    case .writeAsk(let slot):
                        nextAsk += 1
                        rows[key, default: []].append(AskRow(id: "ask\(nextAsk)", slot: slot, at: t, tries: 1, state: .written))
                        if slot == "event" { triggers.removeAll() }
                    case .planLocal(let slot, let markID):
                        sim.planLocal(slot: slot)
                        if let markID, let i = rows[key]?.firstIndex(where: { $0.id == markID }) { rows[key]![i].state = .local }
                        else { rows[key, default: []].append(AskRow(id: "local\(rows[key]?.count ?? 0)", slot: slot, at: t, tries: 0, state: .local)) }
                        if slot == "event" { triggers.removeAll() }
                    case .wait: break
                    }
                }
                t = t.addingTimeInterval(60)
            }
            outage = Outage.settle(outage, day: dayStart, asks: asksOf(rows[key]), calendar: calendar)
            let beats = store.loadBeats(day: key)
            let weekday = calendar.shortWeekdaySymbols[calendar.component(.weekday, from: dayStart) - 1]
            let day = rows[key] ?? []
            out("\(key) \(weekday) sessions=\(today.sessions.count) live_minutes=\(minutes) asks=\(day.filter { $0.tries > 0 }.count) local=\(day.filter { $0.state == .local }.count) expired=\(day.filter { $0.state == .written }.count) beats=\(beats.count) shown=\(beats.filter { $0.state == .shown }.count) outage=\(outage.days)")
        }
        out("outage days=\(outage.days) flag=\(outage.flag ? "yes" : "no")")
        for line in canonDump(store, worldSeed: worldSeed, cal: calendar, days: dayKeys, currents: sim.currentsDump()).split(separator: "\n", omittingEmptySubsequences: false).dropLast() { out(String(line)) }
    }

    private static func asksOf(_ rows: [AskRow]?) -> [AskRecord] {
        (rows ?? []).map { AskRecord(slot: $0.slot, at: $0.at, tries: $0.tries, state: $0.state, id: $0.id) }
    }

    private static func stamp(_ d: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.month, .day, .hour, .minute], from: d)
        return String(format: "%02d-%02d %02d:%02d", c.month!, c.day!, c.hour!, c.minute!)
    }

    /// The canon as text: entities, gists, plants (spoilers on), the beats of each day, then the currents.
    public static func canonDump(_ store: InMemoryCanonStore, worldSeed: UInt64, cal: Calendar, days: [String], currents: String) -> String {
        let canon = Canon(store: store, seed: worldSeed, theme: .appalachian, calendar: cal)
        let inspection = canon.inspect(spoilers: true)
        var out = "== entities\n"
        for e in inspection.entities {
            out += "\(e.id) \(e.role.rawValue) \(e.kind) '\(e.name)' \(e.state.rawValue) anchor=\(e.anchor ? 1 : 0) days=\(e.daysSeen) origin=\(e.origin.rawValue) look=\(e.look) seen=\(stamp(e.seenAt, cal)) trait=\(e.trait)\n"
        }
        out += "== gists\n"
        for i in inspection.interpretations { out += "\(i.id) \(i.currentID) \(i.entityID ?? "-") \(i.author.rawValue) at=\(stamp(i.at, cal)) [\(i.gist)]\n" }
        out += "== plants\n"
        for p in inspection.plants { out += "\(p.id) \(p.author.rawValue) \(p.kind) \(p.state.rawValue) target=\(p.targetEntity ?? "-") due=\(stamp(p.dueFrom, cal))..\(stamp(p.dueTo, cal)) \(p.payload)\n" }
        out += "== beats\n"
        for d in days {
            for b in store.loadBeats(day: d) {
                out += "\(d) \(stamp(b.at, cal)) +\(Int(b.duration))s \(b.kind.rawValue) \(b.cue.text) who=\(b.who.joined(separator: ",")) \(b.state.rawValue) \(b.author.rawValue) | \(b.line) | \(b.short)\n"
            }
        }
        out += "== currents\n" + currents
        return out
    }
}
