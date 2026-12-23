// Chunk 3.6 tests (the local director: StoryLocal, its pool, the beat store seam and the trip's beat source), compiled with
// jebsim-test.swift by run-jebsim-test.sh. main.swift calls runLocalTests. Everything runs on an in-memory canon store and a manual
// clock in America/Chicago: no I/O except the golden (story-golden.txt, read here; written when JEBSIM_UPDATE_STORY=1, which the
// runner's --update sets).
import Foundation
import JebSim

private func chicago() -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    return cal
}

private func stamp(_ d: Date, _ cal: Calendar, seconds: Bool = false) -> String {
    let c = cal.dateComponents([.month, .day, .hour, .minute, .second], from: d)
    return String(format: seconds ? "%02d-%02d %02d:%02d:%02d" : "%02d-%02d %02d:%02d", c.month!, c.day!, c.hour!, c.minute!, c.second!)
}

private struct StoryRun {
    var dump: String
    var store: InMemoryCanonStore
    var days: [String]
    var workDays: [String]
    var tripLines: [String: [String]]
}

/// The scripted player: Wednesday 2026-12-09 to Tuesday 2026-12-15. Work on the 9th, 10th, 11th, 14th and 15th (a weekend with no
/// work between). A day: sessions from 09:00, signals, the "am" plan at 11:00 and the "pm" plan at 14:00, and three happenings after
/// each plan that send him on trips (the clock stepped by 30 seconds, the story's view noted at every change).
private func storyRun(worldSeed: UInt64) -> StoryRun {
    let cal = chicago()
    func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 9 + day, hour: h, minute: m))! }
    let clock = ManualSimClock(now: at(0, 8, 30), calendar: cal)
    let store = InMemoryCanonStore(seed: 0x57)
    let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), currentsSeed: worldSeed, canonStore: store)
    var trips: [String: [String]] = [:]
    var tripDump = "== trips\n"
    var lastSig = ""
    func note() {
        let v = sim.snapshot().story
        guard let line = v.line else { lastSig = ""; return }
        let sig = "\(v.phase)|\(line)"
        guard sig != lastSig else { return }
        lastSig = sig
        let day = dateKey(of: clock.now, calendar: cal)
        trips[day, default: []].append(line)
        tripDump += "\(stamp(clock.now, cal, seconds: true)) \(v.phase) \(line)\n"
    }
    sim.onEvent { _ in note() }
    func rec(_ event: Bool) -> LiveRecord {
        var d: [String: Any] = ["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0]
        if event { d["event"] = ["id": "storm", "dur": 60, "t": 10, "v": 1] }
        return LiveRecord(d)!
    }
    func run(until t: Date, tokens: [String], event: Bool = false) {
        while clock.now < t {
            clock.advance(to: min(t, clock.now.addingTimeInterval(30)))
            var live: [String: LiveRecord] = [:]
            for (i, tok) in tokens.enumerated() { live[tok] = rec(event && i == 0) }
            sim.ingest(.live(live))
            note()
        }
    }
    func signal(_ kind: SignalKind, _ source: SourceKind, _ count: Int) { sim.ingest(.signal(Signal(kind: kind, source: source, count: count, at: clock.now))) }

    let days = (0..<7).map { dateKey(of: at($0, 12), calendar: cal) }
    var work: [String] = []
    for d in [0, 1, 2, 5, 6] {
        work.append(days[d])
        let tokens = (d == 1 || d == 5) ? ["aa11", "bb22"] : ["aa11"]
        clock.advance(to: at(d, 9))
        run(until: at(d, 9, 30), tokens: tokens)
        signal(.busyStretch, .sessions, 2)
        run(until: at(d, 10), tokens: tokens)
        signal(.connector, .slack, 3)
        if d == 2 { signal(.quiet, .sessions, 1) }
        if d == 6 { signal(.lateNight, .sessions, 1); signal(.projectShift, .workday, 1) }
        run(until: at(d, 11), tokens: tokens)
        sim.planLocal(slot: "am")
        for (base, slotName) in [(11, "am"), (14, "pm")] {
            if slotName == "pm" { run(until: at(d, 14), tokens: tokens); sim.planLocal(slot: "pm") }
            for minute in [2, 25, 45] {
                run(until: at(d, base, minute), tokens: tokens)
                run(until: at(d, base, minute + 4), tokens: tokens, event: true)
            }
        }
        run(until: at(d, 15, 30), tokens: tokens)
    }
    let dump = SimPlay.canonDump(store, worldSeed: worldSeed, cal: cal, days: days, currents: sim.currentsDump()) + tripDump
    return StoryRun(dump: dump, store: store, days: days, workDays: work, tripLines: trips)
}

/// Three working days after a day of long-lived signals: either replayed by catchUp or planned slot by slot with the clock moved.
private func threeDays(catchUp: Bool, worldSeed: UInt64) -> String {
    let cal = chicago()
    func at(_ day: Int, _ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 14 + day, hour: h))! }
    let clock = ManualSimClock(now: at(0, 10), calendar: cal)
    let store = InMemoryCanonStore(seed: 0x71)
    let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), currentsSeed: worldSeed, canonStore: store)
    sim.ingest(.signal(Signal(kind: .lateNight, source: .sessions, count: 3, at: clock.now)))
    sim.ingest(.signal(Signal(kind: .longAbsence, source: .sessions, count: 2, at: clock.now)))
    sim.ingest(.signal(Signal(kind: .projectShift, source: .workday, count: 2, at: clock.now)))
    let from = clock.now
    let to = at(2, 15)
    if catchUp {
        clock.advance(to: to)
        _ = sim.catchUp(from: from, to: to)
    } else {
        for d in 0..<3 {
            clock.advance(to: at(d, 11)); sim.planLocal(slot: "am")
            clock.advance(to: at(d, 14)); sim.planLocal(slot: "pm")
        }
        clock.advance(to: to)
    }
    return SimPlay.canonDump(store, worldSeed: worldSeed, cal: cal, days: (0..<3).map { dateKey(of: at($0, 12), calendar: cal) }, currents: sim.currentsDump())
}

private final class StubBeats: StoryBeatSource {
    var beats: [Cue: TakenBeat] = [:]
    var taken: [String] = []
    func takeBeat(cue: Cue, at: Date) -> TakenBeat? {
        guard let b = beats[cue] else { return nil }
        beats[cue] = nil
        taken.append(b.id)
        return b
    }
}

func runLocalTests(_ check: (String, Bool) -> Void) {
    let cal = chicago()
    let env = ProcessInfo.processInfo.environment
    let longName = "Ophelia Featherstonehaug"   // 24 characters

    // L1: the scripted 7-day player equals story-golden.txt
    let run = storyRun(worldSeed: 0x4A45_4253)
    if env["JEBSIM_UPDATE_STORY"] == "1", let repo = env["JEBSIM_REPO"] {
        try? run.dump.write(toFile: repo + "/desktop/tests/story-golden.txt", atomically: true, encoding: .utf8)
        print("NOTE  L1 story-golden.txt written")
    }
    let golden = env["JEBSIM_REPO"].flatMap { try? String(contentsOfFile: $0 + "/desktop/tests/story-golden.txt", encoding: .utf8) }
    let same = golden == run.dump
    check("L1 a 7-day scripted player (canon, beats, trip lines, currents) equals story-golden.txt", same)
    if !same, let golden {
        let a = run.dump.split(separator: "\n", omittingEmptySubsequences: false), b = golden.split(separator: "\n", omittingEmptySubsequences: false)
        for i in 0..<min(a.count, b.count) where a[i] != b[i] { print("  first difference at line \(i + 1)\n  got:  \(a[i])\n  want: \(b[i])"); break }
    }

    // L2: with no Haiku, every working day has beats in the store and a trip line that is one of them
    for day in run.workDays {
        let beats = run.store.loadBeats(day: day)
        let shown = beats.filter { $0.state == .shown }
        let lines = run.tripLines[day] ?? []
        check("L2 \(day): at least one admitted beat, and a trip line equal to a beat's short line",
              !beats.isEmpty && beats.allSatisfy { $0.author == .local } && !shown.isEmpty && shown.contains { lines.contains($0.short) })
    }
    check("L2 the weekend has no beats (nothing was planned)", run.store.loadBeats(day: run.days[3]).isEmpty && run.store.loadBeats(day: run.days[4]).isEmpty)
    check("L2 a beat from an earlier day that was never shown is dropped, none is left planned", run.days.dropLast().allSatisfy { d in run.store.loadBeats(day: d).allSatisfy { $0.state != .planned } })

    // L3: three days of identical currents repeat no gist
    do {
        let store = InMemoryCanonStore(seed: 3)
        let canon = Canon(store: store, seed: 3, theme: .appalachian, calendar: cal)
        var last = Date()
        for d in 0..<3 {
            let t = cal.date(from: DateComponents(year: 2026, month: 12, day: 14 + d, hour: 11))!
            last = t
            let cur = Currents(seed: UInt64(100 + d))
            for (k, s, n) in [(SignalKind.busyStretch, SourceKind.sessions, 3), (.connector, .slack, 3), (.lateNight, .sessions, 2), (.quiet, .sessions, 2), (.together, .sessions, 2), (.projectShift, .workday, 2), (.longAbsence, .sessions, 1)] {
                cur.feed(Signal(kind: k, source: s, count: n, at: t.addingTimeInterval(-3600)))
            }
            StoryLocal.plan(slot: "am", now: t, currents: cur, canon: canon, fit: Fit30())
        }
        let gists = canon.liveGists(now: last).map(Novelty.normalize)
        check("L3 three days of the same currents: no two live gists are equal after normalizing", gists.count >= 12 && Set(gists).count == gists.count)
        check("L3 and none comes within the repeat limit of another", canon.liveGists(now: last).enumerated().allSatisfy { i, g in
            canon.liveGists(now: last).enumerated().allSatisfy { j, o in i == j || Novelty.penalty(g, against: [o]) < StoryLocal.repeatedFrom }
        })
    }

    // L4: every pool template passes the gate with a 24-character name; the pool's shape
    do {
        let id = "e00000000a001"
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        var failures: [String] = []
        var tried = 0
        func gate(_ kind: BeatKind, _ l: LocalLine, who: [String], leaving: Bool, label: String) {
            tried += 1
            let p = BeatProposal(id: "b00000000a001", kind: kind, who: who, cue: .road, at: t0, duration: 90, line: l.line, short: l.short, crowd: 0, origin: .local)
            let r = StoryGate.admit([p], GateContext(now: t0, live: [id: longName], leaving: leaving ? [id] : [], fit: Fit30(), booked: []))
            if r.admitted != [p.id] { failures.append("\(label): \(l.short) -> \(r.rejected.map { "\($0.why)" })") }
        }
        var kinds = Set<String>()
        for k in CurrentKind.allCases { for row in StoryLocalPool.cast(k) { kinds.insert(row.kind) } }
        var counts: [Int] = []
        for beat in [BeatKind.meet, .moment, .farewell, .return] {
            for role in EntityRole.allCases {
                let list = StoryLocalPool.lines(beat, role: role)
                counts.append(list.count)
                for t in list { for kind in kinds.sorted() { gate(beat, t.filled(name: longName, kind: kind), who: [id], leaving: beat == .farewell, label: "\(beat.rawValue) \(role.rawValue) \(kind)") } }
            }
        }
        for k in StoryLocalPool.plantKinds {
            for role in EntityRole.allCases.map(Optional.some) + [nil] {
                let list = StoryLocalPool.sprout(kind: k, role: role)
                counts.append(list.count)
                for t in list { gate(.moment, t.filled(name: longName, kind: "drover"), who: role != nil ? [id] : [], leaving: false, label: "sprout \(k) \(role?.rawValue ?? "none")") }
            }
        }
        // the catch-up chapter's cast-less lines (3.11)
        for l in StoryLocalPool.quietLines { gate(.moment, l, who: [], leaving: false, label: "quiet") }
        for l in StoryLocalPool.summaryLines { gate(.moment, l, who: [], leaving: false, label: "summary") }
        check("L4 two or more quiet lines and summary lines for a catch-up", StoryLocalPool.quietLines.count >= 2 && StoryLocalPool.summaryLines.count >= 2)
        for f in failures { print("  L4 fail: \(f)") }
        check("L4 every pool template (\(tried) filled ones) passes the gate with a 24-character name", failures.isEmpty && tried > 200 && counts.allSatisfy { $0 >= 2 })
        check("L4 each beat kind has three or more lines for each role", [BeatKind.meet, .moment, .farewell, .return].allSatisfy { b in EntityRole.allCases.allSatisfy { StoryLocalPool.lines(b, role: $0).count >= 3 } })
        let allGists = CurrentKind.allCases.flatMap { StoryLocalPool.gists($0) }
        check("L4 six or more gists per kind, each 1 to 48 characters", CurrentKind.allCases.allSatisfy { StoryLocalPool.gists($0).count >= 6 } && allGists.allSatisfy { (1...48).contains($0.count) })
        check("L4 no two pool gists come within the repeat limit", allGists.enumerated().allSatisfy { i, g in allGists.enumerated().allSatisfy { j, o in i == j || Novelty.penalty(g, against: [o]) < StoryLocal.repeatedFrom } })
        let probe = Canon(store: InMemoryCanonStore(seed: 5), seed: 5, theme: .appalachian, calendar: cal)
        check("L4 every cast row can be made (role, kind, trait) with a derived kit the bible admits; two or more per kind",
              CurrentKind.allCases.allSatisfy { k in StoryLocalPool.cast(k).count >= 2 && StoryLocalPool.cast(k).allSatisfy { r in probe.create(role: r.role, kind: r.kind, trait: r.trait, kit: nil, origin: .local, now: t0).map { probe.kit(of: $0).isAdmitted && $0.look.hasPrefix("{\"b\":2,\"g\":2") } ?? false } })
        check("L4 the plant kinds are tokens", StoryLocalPool.plantKinds.allSatisfy { $0.range(of: "^[a-z][a-z_]{0,23}$", options: .regularExpression) != nil })

        // Informational: the old filler lines that would not pass StoryText.check (the filler is left as it is).
        var old: [String] = []
        let reasons = REASONS.values.flatMap { $0 }
        for thread in THREADS {
            let slots = Slots(place: "Laurel Holler", from: "Pine Ridge", carry: thread.carry, tod: "this afternoon", season: "fall", weather: "damp", dog: "Blue", reason: reasons[0])
            for s in [thread.open] + thread.mid + [thread.close] { for l in [s.leave, s.road, s.arrive] { old.append(expand(l, slots)) } }
        }
        let slots = Slots(place: "Laurel Holler", from: "Pine Ridge", carry: "a plow point", tod: "this afternoon", season: "fall", weather: "damp", dog: "Blue", reason: reasons[0])
        for s in CODA { for l in [s.leave, s.road, s.arrive] { old.append(expand(l, slots)) } }
        for w in WAYSIDES { for l in w.lines { old.append(expand(l, slots)) } }
        for g in GOODBYES { old.append(expand(g, slots)) }
        for r in reasons { old.append(r) }
        var seen = Set<String>()
        let failing = old.filter { seen.insert($0).inserted }.compactMap { l in StoryText.check(l, max: 140).map { (l, $0) } }
        print("INFO L4 \(failing.count) of \(seen.count) old StoryFiller lines (threads, coda, waysides, goodbyes, reasons) fail StoryText.check")
        for (l, f) in failing { print("INFO L4   \(f): \(l)") }
    }

    // L5: nothing is planned or made unless planLocal runs (the S1 sim-day check itself is in jebsim-test.swift)
    do {
        let store = InMemoryCanonStore(seed: 11)
        let clock = ManualSimClock(now: Date(timeIntervalSince1970: 1_780_000_000), calendar: cal)
        let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), canonStore: store)
        sim.ingest(.signal(Signal(kind: .busyStretch, source: .sessions, count: 3, at: clock.now)))
        sim.ingest(.live(["aa11": LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm", "dur": 60, "t": 10, "v": 1]])!]))
        clock.advance(to: clock.now.addingTimeInterval(600))
        check("L5 signals, live records and trips alone make no entity and no beat", store.loadEntities().isEmpty && store.beatCount == 0 && store.loadInterpretations().isEmpty && store.loadPlants().isEmpty)
    }

    // L6: seed stability
    do {
        let again = storyRun(worldSeed: 0x4A45_4253)
        let other = storyRun(worldSeed: 0x4A45_4254)
        check("L6 the same world seed twice gives the same bytes", again.dump == run.dump)
        check("L6 a different world seed gives different bytes", other.dump != run.dump)
    }

    // L7: catch-up goes through the same code as planLocal
    do {
        let direct = threeDays(catchUp: false, worldSeed: 0x1234)
        let caught = threeDays(catchUp: true, worldSeed: 0x1234)
        check("L7 three days by catchUp equal three days of planLocal at the same slot times", direct == caught && direct.contains("meet") && direct.split(separator: "\n").filter { $0.contains(" | ") }.count >= 3)
        let c = chicago()
        let sat = c.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 8))!
        let times = StoryLocal.slotTimes(from: sat, to: sat.addingTimeInterval(3 * 86_400), calendar: c)
        check("L7 the slots are 11:00 am and 14:00 pm on working days only", times.map { "\($0.slot)@\(stamp($0.at, c))" } == ["am@12-14 11:00", "pm@12-14 14:00"])
    }

    // L9 (3.7, R4): one run makes at most Limits.newcomersPerRun newcomers, however many strong currents want one; the rest still get their gist
    do {
        let canon = Canon(store: InMemoryCanonStore(seed: 9), seed: 9, theme: .appalachian, calendar: cal)
        let t = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 11))!
        let cur = Currents(seed: 9)
        for (k, s, n) in [(SignalKind.busyStretch, SourceKind.sessions, 3), (.connector, .slack, 3), (.lateNight, .sessions, 2), (.quiet, .sessions, 2), (.together, .sessions, 2), (.projectShift, .workday, 2), (.longAbsence, .sessions, 1)] {
            cur.feed(Signal(kind: k, source: s, count: n, at: t.addingTimeInterval(-3600)))
        }
        let run = StoryLocal.plan(slot: "am", now: t, currents: cur, canon: canon, fit: Fit30())
        check("L9 seven strong currents make 2 newcomers in one run (the cap), and every one still gets a gist",
              Limits.newcomersPerRun == 2 && canon.entities().count == 2 && run.interpretations.count >= 6)
    }
    // L8: farewell once, a sprout becomes a moment, a dormant figure returns
    do {
        let store = InMemoryCanonStore(seed: 21)
        let canon = Canon(store: store, seed: 21, theme: .appalachian, calendar: cal)
        let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 11))!
        let cur = Currents(seed: 6)
        cur.feed(Signal(kind: .longAbsence, source: .sessions, count: 1, at: t0.addingTimeInterval(-3600)))   // the away current alone, 600
        let first = StoryLocal.plan(slot: "am", now: t0, currents: cur, canon: canon, fit: Fit30())
        check("L8 a strong current gets a gist, a new linked figure with a meet beat, and (read for the first time) a hidden plant",
              first.interpretations.count == 1 && first.beats.map(\.kind) == [.meet] && first.plants.count == 1 && canon.entities().count == 1 && cur.entities(of: cur.live(now: t0)[0].id).count == 1)
        let e1 = canon.entities()[0]
        let t3 = t0.addingTimeInterval(3 * 86_400)
        let second = StoryLocal.plan(slot: "am", now: t3, currents: cur, canon: canon, fit: Fit30())
        let kinds = second.beats.map(\.kind)
        check("L8 three days on: the unseen figure is leaving, gets one farewell, and the sprouted plant gives a moment",
              canon.entity(e1.id)?.state == .leaving && kinds.contains(.farewell) && kinds.contains(.moment) && canon.inspect(spoilers: true).plants.allSatisfy { $0.state == .sprouted })
        let third = StoryLocal.plan(slot: "pm", now: t3.addingTimeInterval(3 * 3600), currents: cur, canon: canon, fit: Fit30())
        check("L8 the farewell is not given a second time", !third.beats.contains { $0.kind == .farewell } && canon.beats(day: dateKey(of: t3, calendar: cal)).filter { $0.kind == .farewell }.count == 1)
        check("L8 the beats of the first day that were never shown are dropped", canon.beats(day: dateKey(of: t0, calendar: cal)).allSatisfy { $0.state == .dropped })

        // return: an anchor that went dormant, tied to a live current
        let s2 = InMemoryCanonStore(seed: 22)
        let c2 = Canon(store: s2, seed: 22, theme: .appalachian, calendar: cal)
        let cur2 = Currents(seed: 8)
        let d0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 11))!
        func feed(_ t: Date) { cur2.feed(Signal(kind: .longAbsence, source: .sessions, count: 3, at: t.addingTimeInterval(-1800))) }
        feed(d0); StoryLocal.plan(slot: "am", now: d0, currents: cur2, canon: c2, fit: Fit30())
        let d1 = d0.addingTimeInterval(86_400)
        feed(d1); StoryLocal.plan(slot: "am", now: d1, currents: cur2, canon: c2, fit: Fit30())
        let figure = c2.entities().first { $0.anchor }
        let d4 = d1.addingTimeInterval(3 * 86_400)
        feed(d4)
        let back = StoryLocal.plan(slot: "am", now: d4, currents: cur2, canon: c2, fit: Fit30())
        check("L8 an anchor unseen three days goes dormant, and a return beat brings it back to here",
              figure != nil && back.beats.contains { $0.kind == .return && $0.who == [figure!.id] } && c2.entity(figure!.id)?.state == .here)
    }

    // L11: six leavers after five days away, a run that plans only two beats: each goes only once its farewell is planned
    do {
        let canon = Canon(store: InMemoryCanonStore(seed: 41), seed: 41, theme: .appalachian, calendar: cal)
        let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 11))!
        let six = (0..<6).map { _ in canon.create(role: .figure, kind: "drover", trait: "walks the long road home", kit: nil, origin: .local, now: t0)!.id }
        for id in six { canon.see(id, now: t0) }
        var said: [String] = [], early: [String] = []
        let back = t0.addingTimeInterval(5 * 86_400)
        for run in 0..<5 {
            let plan = StoryLocal.plan(slot: "catchup\(run)", now: back.addingTimeInterval(Double(run) * 3 * 3600), currents: Currents(seed: 1), canon: canon, fit: Fit30(), limit: 2)
            said += plan.beats.filter { $0.kind == .farewell }.flatMap(\.who)
            early += six.filter { canon.entity($0)?.state == .gone && !said.contains($0) }
        }
        check("L11 none of six leavers is gone without a farewell planned", early.isEmpty)
        check("L11 each of the six gets one farewell and all are gone", said.sorted() == six.sorted() && six.allSatisfy { canon.entity($0)?.state == .gone })
    }

    // L10: a sprouted plant about a place or a thing never gets a line written for a person
    do {
        let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 11))!
        let deeds = [" came calling", " stopped by", " turned a face", " left a", " set a jar", " was in fine spirits", " whistled"]
        for (role, kind, trait) in [(EntityRole.place, "crossroads", "where the folks all pass through"), (.thing, "lantern", "burns low and steady")] {
            var moments = 0
            var wrong: [String] = []
            for plantKind in StoryLocalPool.plantKinds {
                for seed in UInt64(1)...8 {
                    let canon = Canon(store: InMemoryCanonStore(seed: seed), seed: seed, theme: .appalachian, calendar: cal)
                    guard let e = canon.create(role: role, kind: kind, trait: trait, kit: nil, origin: .local, now: t0) else { continue }
                    _ = canon.plant(author: .local, kind: plantKind, target: e.id, payload: "{}", dueFrom: t0.addingTimeInterval(86_400), dueTo: t0.addingTimeInterval(2 * 86_400), now: t0)
                    let plan = StoryLocal.plan(slot: "am", now: t0.addingTimeInterval(2 * 86_400), currents: Currents(seed: seed), canon: canon, fit: Fit30())
                    for b in plan.beats where b.kind == .moment && b.who == [e.id] {
                        moments += 1
                        if deeds.contains(where: { b.line.contains(e.name + $0) }) { wrong.append(b.line) }
                    }
                }
            }
            for w in Set(wrong).sorted().prefix(4) { print("  L10 \(role.rawValue): \(w)") }
            check("L10 a sprout about a \(role.rawValue) gives a moment each time, never one written for a person", moments == StoryLocalPool.plantKinds.count * 8 && wrong.isEmpty)
        }
    }

    // TS1: a trip takes a due beat for its road and its arrival; with none due the filler runs unchanged
    do {
        let t1 = Date(timeIntervalSince1970: 1_780_000_000)
        func drive(_ source: StoryBeatSource?) -> (story: StorySystem, clock: ManualSimClock) {
            let clock = ManualSimClock(now: t1, calendar: cal)
            let story = StorySystem(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30())
            story.beatSource = source
            story.ingest(live: ["aa11": LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm", "dur": 60, "t": 10, "v": 1]])!])
            clock.advance(to: t1.addingTimeInterval(300))   // the call's home spell is up: the trip begins
            return (story, clock)
        }
        func line(_ s: StorySystem) -> String { s.debug.components(separatedBy: " line=").last ?? "" }
        let stub = StubBeats()
        stub.beats[.road] = TakenBeat(id: "b0000000000r1", short: "Orrin hums a tune.", kind: .moment)
        stub.beats[.arrive] = TakenBeat(id: "b0000000000a1", short: "Orrin tips a hat.", kind: .moment)
        let (a, clockA) = drive(stub)
        check("TS1 the trip took its road and its arrival beat at once, and no wayside is met", stub.taken == ["b0000000000r1", "b0000000000a1"] && a.view(now: clockA.now).trip?.wayside == nil)
        clockA.advance(to: t1.addingTimeInterval(311))
        check("TS1 a due road beat is the line in debug during the road line window", a.debug.contains("phase=road") && line(a) == "Orrin hums a tune.")
        clockA.advance(to: t1.addingTimeInterval(320))
        check("TS1 and the arrival beat is the arrival line", a.debug.contains("phase=arrive") && line(a) == "Orrin tips a hat.")
        let empty = StubBeats()
        let (b, clockB) = drive(empty)
        let (plain, clockP) = drive(nil)
        clockB.advance(to: t1.addingTimeInterval(311)); clockP.advance(to: t1.addingTimeInterval(311))
        let roadSame = b.debug == plain.debug && line(b) == line(plain) && line(b) != "-"
        clockB.advance(to: t1.addingTimeInterval(320)); clockP.advance(to: t1.addingTimeInterval(320))
        check("TS1 with no due beat the road and arrival filler lines appear, byte for byte as with no source", roadSame && b.debug == plain.debug && line(b) != "-" && empty.taken.isEmpty)
    }

    // TS8: the stay beat waits for the arrival to finish, shows its line with or without a cast, and the view changes on time
    do {
        let t1 = Date(timeIntervalSince1970: 1_780_000_000)
        let cast = StageCast(beat: "b0000000000a1", people: [], things: [], crowd: [], place: nil)
        func drive(_ stub: StubBeats, liveFor seconds: Double) -> (story: StorySystem, clock: ManualSimClock) {
            let clock = ManualSimClock(now: t1, calendar: cal)
            let story = StorySystem(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30())
            story.beatSource = stub
            story.ingest(live: ["aa11": LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm", "dur": 60, "t": 10, "v": 1]])!])
            clock.advance(to: t1.addingTimeInterval(seconds))
            return (story, clock)
        }
        // At home from the start: no trip yet, so the home beat is taken on the first look.
        let stub = StubBeats()
        stub.beats[.home] = TakenBeat(id: "b0000000000h2", short: "A quiet spell.", kind: .moment, duration: 120)
        let clock = ManualSimClock(now: t1, calendar: cal)
        let story = StorySystem(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30())
        story.beatSource = stub
        var changes: [TimeInterval] = []
        story.onChange = { changes.append(clock.now.timeIntervalSince(t1)) }
        story.ingest(live: [:])
        check("TS8 a stay beat with no cast shows its line", story.view(now: clock.now).line == "A quiet spell." && story.view(now: clock.now).cast == nil)
        clock.advance(to: t1.addingTimeInterval(200))
        check("TS8 and the view wakes the moment the stay ends", changes == [120] && story.view(now: clock.now).line == nil)

        // A trip with an arrival cast: the camp beat is left alone until the cast has had its time.
        let camp = StubBeats()
        camp.beats[.arrive] = TakenBeat(id: "b0000000000a1", short: "Orrin tips a hat.", kind: .moment, duration: 100, cast: cast)
        let (a, clockA) = drive(camp, liveFor: 300)
        let end = a.view(now: clockA.now).trip!.end
        camp.beats[.camp] = TakenBeat(id: "b0000000000c1", short: "Camp is quiet.", kind: .moment)
        var arrivals: [Date] = []
        a.onChange = { arrivals.append(clockA.now) }
        clockA.advance(to: end.addingTimeInterval(99))
        a.tick()
        check("TS8 no stay beat is taken while the arrival cast is up", !camp.taken.contains("b0000000000c1") && a.view(now: clockA.now).cast == cast)
        clockA.advance(to: end.addingTimeInterval(100))
        check("TS8 the view wakes as the arrival cast ends, and the stay beat is taken then",
              arrivals.contains(end.addingTimeInterval(100)) && camp.taken.contains("b0000000000c1") && a.view(now: clockA.now).line == "Camp is quiet.")

        // With no arrival cast, the arrival line has its time first.
        let plain = StubBeats()
        let (b, clockB) = drive(plain, liveFor: 300)
        let endB = b.view(now: clockB.now).trip!.end
        plain.beats[.camp] = TakenBeat(id: "b0000000000c2", short: "Camp is quiet.", kind: .moment)
        clockB.advance(to: endB.addingTimeInterval(1))
        b.tick()
        check("TS8 no stay beat is taken while the arrival line is up", plain.taken.isEmpty && b.view(now: clockB.now).phase == .arrive)
        clockB.advance(to: endB.addingTimeInterval(SimConfig().arriveSeconds))
        check("TS8 and it is taken as the arrival line ends", plain.taken == ["b0000000000c2"] && b.view(now: clockB.now).line == "Camp is quiet.")
    }

    // TS2-TS7 (3.10a): the real Sim resolves a due beat into the trip's cast (people, things, crowd, place), each with its kit
    do {
        let t1 = Date(timeIntervalSince1970: 1_780_000_000)
        let day = dateKey(of: t1, calendar: cal)
        func line(_ s: String) -> String { s.components(separatedBy: " line=").last ?? "" }
        /// A sim with one entity and one beat saved; the trip starts as in TS1 (an event record, then 5 minutes).
        func trip(role: EntityRole = .figure, look: String = "hen", state: EntityState = .here, kind: BeatKind = .meet, cue: Cue = .road, crowd: Int = 0, who: Bool = true,
                  extra: [CanonEntity] = [], whoIDs: [String]? = nil, place: String? = nil) -> (sim: Sim, clock: ManualSimClock, view: StoryView, id: String) {
            let clock = ManualSimClock(now: t1, calendar: cal)
            let store = InMemoryCanonStore(seed: 31)
            let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), canonStore: store)
            let e = CanonEntity(id: "e00000000f001", role: role, name: "Marna", kind: "keeper", trait: "feeds the hens", look: look, origin: .local, state: state, madeAt: t1, seenAt: t1)
            store.saveEntity(e)
            for x in extra { store.saveEntity(x) }
            let id = "b0000000000s1"
            store.saveBeat(StoryBeat(id: id, day: day, at: t1.addingTimeInterval(-60), duration: 90, kind: kind, who: whoIDs ?? (who ? [e.id] : []), cue: cue, line: "Marna waves at Jeb from the lane.", short: "Marna waves hello.", author: .local, crowd: crowd, place: place))
            sim.ingest(.live(["aa11": LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm", "dur": 60, "t": 10, "v": 1]])!]))
            clock.advance(to: t1.addingTimeInterval(300))
            clock.advance(to: t1.addingTimeInterval(311))
            return (sim, clock, sim.snapshot().story, id)
        }
        let hen = KitUpgrade.fromGrammar1("hen")
        let a = trip()
        check("TS2 a road beat with a live figure gives the road view that figure's kit (a grammar 1 look is upgraded), grounded, no crowd, and no wayside",
              a.view.cast == StageCast(beat: a.id, people: [StageKit(id: "e00000000f001", kit: hen.json, rests: "ground")], things: [], crowd: [], place: nil, order: ["e00000000f001"])
              && a.view.trip?.roadCast == a.view.cast && a.view.trip?.arriveCast == nil && a.view.trip?.wayside == nil)
        let dbg = a.sim.snapshot().debug
        check("TS2 the debug line shows cast=p1t0c0 just before line=, and the beat's line", dbg.contains(" cast=p1t0c0 line=") && line(dbg) == "Marna waves hello.")
        let p = trip(role: .place, look: "hand-work")
        let pd = p.sim.snapshot().debug
        check("TS3 a place in who is drawn as the cast's place (its kit), no people, shown as cast=p0t0c0@place, and the line is the beat's short",
              p.view.cast?.place?.id == "e00000000f001" && p.view.cast?.people.isEmpty == true && pd.contains(" cast=p0t0c0@place line=") && line(pd) == "Marna waves hello.")
        let spring = CanonEntity(id: "e00000000f002", role: .place, name: "Wick", kind: "spring", trait: "cool", look: KitLook.encode(KitDerive.derive(id: "e00000000f002", kind: "spring", role: .place, trait: "cool")), origin: .local, state: .here, madeAt: t1, seenAt: t1)
        let withPlace = trip(extra: [spring], place: spring.id)
        check("TS3 a beat's own place is drawn behind a figure that is in who", withPlace.view.cast?.place?.id == spring.id && withPlace.view.cast?.people.count == 1 && withPlace.sim.snapshot().debug.contains(" cast=p1t0c0@place line="))
        let u = trip(look: "dragon")
        check("TS4 a figure whose look is not in the bible draws its derived kit, not nothing", u.view.cast?.people.first?.kit == KitDerive.derive(id: "e00000000f001", kind: "keeper", role: .figure, trait: "feeds the hens").json)
        let g = trip(state: .gone)
        check("TS4 a gone figure draws nothing: no cast and no cast= in the debug line", g.view.cast == nil && g.view.trip?.roadCast == nil && !g.sim.snapshot().debug.contains(" cast="))
        let s5 = trip(kind: .setpiece, crowd: 9)
        check("TS5 a crowd of 9 with one figure is drawn whole (no per-beat count), each member a seeded person kit",
              s5.view.cast?.crowd.count == 9 && s5.view.cast?.crowd.enumerated().allSatisfy { $0.element == StageKit(id: "\(s5.id)#\($0.offset)", kit: KitDerive.crowd(beat: s5.id, index: $0.offset).json, rests: "ground") } == true
              && s5.sim.snapshot().debug.contains(" cast=p1t0c9 line="))
        let c = trip(kind: .setpiece, crowd: 3, who: false)
        check("TS5 a crowd with no figures is a crowd-only cast, shown as cast=p0t0c3", c.view.cast?.people.isEmpty == true && c.view.cast?.crowd.count == 3 && c.sim.snapshot().debug.contains(" cast=p0t0c3 line="))
        let ar = trip(cue: .arrive)
        check("TS6 an arrive beat is the arrival line, and the road view has no cast yet", ar.view.trip?.arrive == "Marna waves hello." && ar.view.trip?.roadCast == nil && ar.view.cast == nil && ar.view.trip?.arriveCast?.beat == ar.id)
        ar.clock.advance(to: t1.addingTimeInterval(320))
        let arrived = ar.sim.snapshot()
        check("TS6 on arrival the view's cast is the arrival beat's, and cast= shows in the debug line", arrived.story.phase == .arrive && arrived.story.cast?.beat == ar.id && arrived.story.cast?.people.count == 1 && arrived.debug.contains(" cast=p1t0c0 line="))
        ar.clock.advance(to: t1.addingTimeInterval(320 + 200))
        check("TS6 the arrival cast lingers for the beat's duration, at least 90 seconds, then goes", ar.sim.snapshot().story.cast == nil || ar.sim.snapshot().story.cast?.beat != ar.id)
        // TS7: camp and home beats give the stay's cast, for 90 seconds at least
        do {
            let clock = ManualSimClock(now: t1, calendar: cal)
            let store = InMemoryCanonStore(seed: 31)
            let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), canonStore: store)
            store.saveEntity(CanonEntity(id: "e00000000f001", role: .figure, name: "Marna", kind: "keeper", trait: "feeds the hens", look: "hen", origin: .local, state: .here, madeAt: t1, seenAt: t1))
            store.saveBeat(StoryBeat(id: "b0000000000h1", day: day, at: t1.addingTimeInterval(-60), duration: 30, kind: .moment, who: ["e00000000f001"], cue: .home, line: "Marna waves at Jeb from the lane.", short: "Marna waves hello.", author: .local))
            sim.tick()
            let v0 = sim.snapshot()
            check("TS7 a home beat gives the stay's cast while he is home, shown in the debug line", v0.story.kind == .home && v0.story.cast?.beat == "b0000000000h1" && v0.debug.contains(" cast=p1t0c0 line="))
            clock.advance(to: t1.addingTimeInterval(80)); sim.tick()
            check("TS7 a beat that lasts 30 seconds still holds its cast at 80 (the least is 90)", sim.snapshot().story.cast?.beat == "b0000000000h1")
            clock.advance(to: t1.addingTimeInterval(130)); sim.tick()
            check("TS7 and the cast is gone after that", sim.snapshot().story.cast == nil && !sim.snapshot().debug.contains(" cast="))
        }
    }
}
