// Chunk 3.11 tests (the catch-up chapter: CatchUp and Sim.catchUpChapter), compiled with jebsim-test.swift by run-jebsim-test.sh.
// main.swift calls runCatchUpTests. An in-memory canon store and a manual clock in America/Chicago: no I/O. CC6 (the app's side:
// the last-seen time, sleep and wake) is in pipeline-test.swift.
import Foundation
import JebSim

private func chicago() -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    return cal
}

private struct Gap {
    let sim: Sim
    let store: InMemoryCanonStore
    let clock: ManualSimClock
    let from: Date
    let to: Date
    let added: Int
    var day: String { dateKey(of: to, calendar: clock.calendar) }
    var beats: [StoryBeat] { store.loadBeats(day: day) }
    func dump() -> String {
        SimPlay.canonDump(store, worldSeed: 0x1234, cal: clock.calendar, days: [dateKey(of: from, calendar: clock.calendar), day], currents: sim.currentsDump())
    }
}

/// The app is last seen at `from` (with or without live currents), then comes back `gap` seconds later and catches up.
private func away(_ gap: TimeInterval, currents: Bool = true, worldSeed: UInt64 = 0x1234, from: Date? = nil, catchUp: Bool = true) -> Gap {
    let cal = chicago()
    let start = from ?? cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 17, minute: 30))!   // a Friday
    let clock = ManualSimClock(now: start, calendar: cal)
    let store = InMemoryCanonStore(seed: 0x71)
    let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), currentsSeed: worldSeed, canonStore: store)
    if currents {
        for (k, s, n) in [(SignalKind.lateNight, SourceKind.sessions, 3), (.longAbsence, .sessions, 2), (.projectShift, .workday, 2), (.together, .sessions, 3)] {
            sim.ingest(.signal(Signal(kind: k, source: s, count: n, at: start)))
        }
    }
    let to = start.addingTimeInterval(gap)
    clock.advance(to: to)
    let added = catchUp ? sim.catchUpChapter(from: start, to: to) : 0
    return Gap(sim: sim, store: store, clock: clock, from: start, to: to, added: added)
}

func runCatchUpTests(_ check: (String, Bool) -> Void) {
    let cal = chicago()
    let hour: TimeInterval = 3600, day: TimeInterval = 86_400
    let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8))!

    // CC1: under 4 hours nothing happens
    do {
        let short = away(4 * hour - 60)
        let untouched = away(4 * hour - 60, catchUp: false)
        check("CC1 a 3h59 gap gives no beats and leaves the canon and the saved currents as they were",
              short.added == 0 && short.store.beatCount == 0 && short.store.loadEntities().isEmpty && short.store.loadInterpretations().isEmpty
              && short.store.loadCurrents() == untouched.store.loadCurrents() && short.dump() == untouched.dump())
        check("CC1 a negative or zero gap is nothing", CatchUp.decide(from: t0, to: t0.addingTimeInterval(-10 * hour)) == .nothing && CatchUp.decide(from: t0, to: t0) == .nothing)
        check("CC1 from exactly 4 hours the gap is a chapter at 3 points spread across it",
              CatchUp.decide(from: t0, to: t0.addingTimeInterval(4 * hour - 1)) == .nothing
              && CatchUp.decide(from: t0, to: t0.addingTimeInterval(4 * hour)) == .chapter([1.0, 2.0, 3.0].map { t0.addingTimeInterval($0 * hour) }))
    }

    // CC2: 4 hours or more gives 1 to 3 beats, all before now
    do {
        var bad: [String] = []
        var multi = 0
        for gap in [4 * hour, 9 * hour, 14.5 * hour, 63 * hour, 7 * day] {
            for seed in UInt64(1)...6 {
                let g = away(gap, worldSeed: seed)
                let beats = g.beats
                let ok = (1...3).contains(beats.count) && g.added == beats.count && g.store.beatCount == beats.count
                    && beats.allSatisfy { $0.at > g.from && $0.at < g.to && $0.state == .planned && $0.author == .local }
                let named = Set(beats.flatMap(\.who))
                if !ok || !g.store.loadEntities().allSatisfy({ named.contains($0.id) }) { bad.append("gap \(Int(gap / hour))h seed \(seed): \(beats.count) beats, \(g.store.loadEntities().count) entities") }
                if beats.count > 1 { multi += 1 }
            }
        }
        for b in bad.prefix(4) { print("  CC2 \(b)") }
        check("CC2 gaps of 4 hours to 7 days give 1 to 3 planned beats on the return day, all inside the gap, and no newcomer without a beat", bad.isEmpty && multi > 0)
        let g = away(12 * hour)
        check("CC2 the beats are spread across the gap, the first a quarter of the way in",
              g.beats.count > 1 && g.beats.first?.at == g.from.addingTimeInterval(3 * hour) && Set(g.beats.map(\.at)).count == g.beats.count && g.beats.last!.at >= g.from.addingTimeInterval(6 * hour))
        let none = away(4 * hour, currents: false)
        let shorts = Set(StoryLocalPool.quietLines.map(\.short))
        check("CC2 with no live currents a 4-hour gap gives one quiet beat with no cast, before now",
              none.added == 1 && none.beats.count == 1 && none.beats[0].who.isEmpty && shorts.contains(none.beats[0].short) && none.beats[0].at < none.to && none.store.loadEntities().isEmpty)
    }

    // CC3: over 7 days gives one summary beat
    do {
        let week = away(7 * day)
        let over = away(8 * day)
        let summaries = Set(StoryLocalPool.summaryLines.map(\.short))
        check("CC3 exactly 7 days is still a chapter", CatchUp.decide(from: t0, to: t0.addingTimeInterval(7 * day)) != .summary
              && week.added >= 1 && !week.beats.contains { summaries.contains($0.short) })
        check("CC3 over 7 days is a summary", CatchUp.decide(from: t0, to: t0.addingTimeInterval(7 * day + 1)) == .summary)
        check("CC3 an 8-day gap gives exactly one beat, a summary with no cast, dated before now",
              over.added == 1 && over.store.beatCount == 1 && over.beats.count == 1 && over.beats[0].who.isEmpty && summaries.contains(over.beats[0].short)
              && over.beats[0].at < over.to && over.beats[0].state == .planned && over.store.loadEntities().isEmpty)
    }

    // CC4: the same seed gives the same bytes
    do {
        for (name, gap, currents) in [("chapter", 20 * hour, true), ("quiet", 5 * hour, false), ("summary", 9 * day, true)] {
            let a = away(gap, currents: currents), b = away(gap, currents: currents)
            check("CC4 the same seed gives the same canon dump bytes (\(name))", a.added > 0 && a.dump() == b.dump() && a.dump().contains(a.beats[0].short))
        }
    }

    // CC5: a trip after the return shows a chapter beat; none remain the next day
    do {
        func trip(_ g: Gap) -> [String] {
            var lines: [String] = []
            g.sim.ingest(.live(["aa11": LiveRecord(["v": 1, "at": g.clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm", "dur": 60, "t": 10, "v": 1]])!]))
            let start = g.clock.now
            for s in stride(from: 0.0, through: 600, by: 5) {
                g.clock.advance(to: start.addingTimeInterval(s))
                if let line = g.sim.snapshot().story.line { lines.append(line) }
            }
            return lines
        }
        let back = away(14.5 * hour)
        let shorts = Set(back.beats.map(\.short))
        let lines = trip(back)
        check("CC5 a trip after the return shows a chapter beat", !shorts.isEmpty && lines.contains { shorts.contains($0) } && back.beats.contains { $0.state == .shown })
        let later = away(14.5 * hour)
        later.clock.advance(to: later.to.addingTimeInterval(day))
        let nextDay = trip(later)
        check("CC5 the next day a trip shows none of them", !later.beats.isEmpty && !nextDay.contains { shorts.contains($0) } && later.beats.allSatisfy { $0.state == .planned })
        later.sim.planLocal(slot: "am")
        check("CC5 and the next plan drops them all, none remains", later.beats.allSatisfy { $0.state == .dropped })
    }

    // The planner's parameters the chapter uses: a beat limit, and the day the beats are shown on
    do {
        let canon = Canon(store: InMemoryCanonStore(seed: 9), seed: 9, theme: .appalachian, calendar: cal)
        let at = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 11))!
        let cur = Currents(seed: 9)
        for (k, s, n) in [(SignalKind.busyStretch, SourceKind.sessions, 3), (.connector, .slack, 3), (.lateNight, .sessions, 2), (.quiet, .sessions, 2)] {
            cur.feed(Signal(kind: k, source: s, count: n, at: at.addingTimeInterval(-3600)))
        }
        let run = StoryLocal.plan(slot: "catchup1", now: at, currents: cur, canon: canon, fit: Fit30(), limit: 1)
        check("CC2 a limit of 1 gives one beat and makes no newcomer for a cut one", run.beats.count == 1 && canon.entities().count == 1)

        let c2 = Canon(store: InMemoryCanonStore(seed: 10), seed: 10, theme: .appalachian, calendar: cal)
        let back = at.addingTimeInterval(day)
        let e = c2.create(role: .figure, kind: "drover", trait: "walks the long road home", kit: nil, origin: .local, now: at)!
        c2.depart(e.id, now: at)
        let first = StoryLocal.plan(slot: "catchup1", now: at, currents: Currents(seed: 1), canon: c2, fit: Fit30(), showOn: back)
        let second = StoryLocal.plan(slot: "catchup2", now: at.addingTimeInterval(2 * hour), currents: Currents(seed: 1), canon: c2, fit: Fit30(), showOn: back)
        let filed = c2.beats(day: dateKey(of: back, calendar: cal))
        check("CC2 beats planned in the past are filed on the show-on day with their past time, and a second point neither drops them nor repeats a farewell",
              first.beats.map(\.kind) == [.farewell] && first.beats[0].at == at && second.dropped == 0 && !second.beats.contains { $0.kind == .farewell }
              && filed.filter { $0.state == .planned && $0.kind == .farewell }.count == 1)
    }
}
