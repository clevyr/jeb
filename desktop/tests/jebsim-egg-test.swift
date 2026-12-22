// Chunk 3.16 tests for the random visitor (E1 to E8), compiled with jebsim-test.swift by run-jebsim-test.sh. main.swift calls runEggTests.
// E1 and E5 to E8 observe the real Sim's snapshots and events; E2 to E4 read the table and its draw.
import Foundation
import JebSim

func runEggTests(_ check: (String, Bool) -> Void) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    let seed: UInt64 = 0x4A45_4253
    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
    func plus(_ d: Date, days: Int) -> Date { cal.date(byAdding: .day, value: days, to: d)! }
    func world(_ now: Date, store: CanonStore = InMemoryCanonStore(), seed s: UInt64 = seed) -> (sim: Sim, clock: ManualSimClock) {
        let clock = ManualSimClock(now: now, calendar: cal)
        return (Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), currentsSeed: s, canonStore: store), clock)
    }
    func isEgg(_ v: StoryView) -> Bool { v.cast?.beat.hasPrefix("egg:") == true }

    // E1: 60 days from 2026-06-01 on the default seed, one look an hour; the visit's start and end come only from the sim's own wake.
    let from = at(2026, 6, 1)
    do {
        let (sim, clock) = world(from)
        var starts: [String] = [], shown: [String] = [], left = 0, up = false
        func look() {
            let v = sim.snapshot().story
            if isEgg(v), !up {
                up = true
                let c = cal.dateComponents([.hour, .minute, .second], from: clock.now)
                starts.append("\(dateKey(of: clock.now, calendar: cal)) " + String(format: "%02d:%02d:%02d", c.hour!, c.minute!, c.second!))
                shown.append(v.line ?? "")
            } else if !isEgg(v), up { up = false; left += 1 }
        }
        sim.onEvent { _ in look() }
        for h in 0..<(60 * 24) {
            clock.advance(to: from.addingTimeInterval(Double(h) * 3600))
            sim.ingest(.minute)
            look()
        }
        let golden = ["2026-06-03 13:07:02", "2026-06-24 14:54:31", "2026-07-05 16:22:31", "2026-07-11 11:18:52"]
        if starts != golden { print("      E1 got \(starts)") }
        check("E1 over 60 days on a fixed seed the visitor comes at the golden times and at no other", starts == golden)
        check("E1 each visit says a line from the pool and leaves again", !starts.isEmpty && left == starts.count && shown.allSatisfy { EasterEggs.all[0].lines.contains($0) })
    }

    // E2/E3: 10,000 days on each of three seeds.
    for s in [seed, 7, 0xDEAD_BEEF] as [UInt64] {
        let egg = EasterEggs.all[0]
        var days: [Int] = [], inHours = true
        var d = at(2026, 1, 1, 12)
        for i in 0..<10_000 {
            if let v = EasterEggs.visit(on: d, seed: s, calendar: cal) {
                days.append(i)
                inHours = inHours && EasterEggs.hours.contains(cal.component(.hour, from: v.start)) && v.end.timeIntervalSince(v.start) == EasterEggs.span
                    && cal.isDate(v.start, inSameDayAs: d)
            }
            d = plus(d, days: 1)
        }
        let gap = zip(days, days.dropFirst()).map { $1 - $0 }.min() ?? 0
        check("E2 seed \(s): no two visits in 10,000 days are within the cooldown (closest \(gap) days), each on its own day in the visiting hours", gap > egg.cooldown && inHours)
        let p = 1 / Double(egg.odds), want = p * pow(1 - p, Double(egg.cooldown)), rate = Double(days.count) / 10_000
        check("E3 seed \(s): the visit rate \(rate) is within 20% of \(String(format: "%.4f", want)) and under the odds", abs(rate - want) < want * 0.2 && rate < p)
    }

    // E4: every line of every egg through the gate, as a home beat with the visitor's kit.
    for egg in EasterEggs.all {
        for l in egg.lines {
            let p = BeatProposal(id: "b1", kind: .moment, who: ["e1"], cue: .home, at: from, duration: EasterEggs.span, line: l, short: l, crowd: 0, origin: .local, kits: [ProposalKit(entity: "e1", kit: egg.kit)])
            let r = StoryGate.admit([p], GateContext(now: from, live: ["e1": egg.name], leaving: [], fit: Fit30(), booked: []))
            check("E4 the gate admits \(egg.id)'s line with no fix to its kit: \(l)", r == GateResult(admitted: ["b1"], rejected: []))
        }
    }
    check("E4 egg ids are unique", Set(EasterEggs.all.map(\.id)).count == EasterEggs.all.count)
    let sure = { (id: String) in EasterEgg(id: id, name: id, odds: 1, cooldown: 0, kit: EasterEggs.all[0].kit, lines: ["Hi."]) }
    check("E4 with two eggs due on one day only the first row's comes", EasterEggs.visit(on: from, seed: seed, calendar: cal, eggs: [sure("a"), sure("b")])?.egg == "a")

    guard let v = EasterEggs.next(after: from, seed: seed, calendar: cal) else { check("E5 a next visit is found", false); return }
    let before = v.start.addingTimeInterval(-1), during = v.start.addingTimeInterval(1)

    // E5: a visit changes nothing but the story view (and the farm's copy of the story line).
    do {
        let store = InMemoryCanonStore()
        store.saveEntity(CanonEntity(id: "e00000000000a", role: .figure, name: "Hollis", kind: "fiddler", trait: "hums", look: "{}", state: .here, madeAt: from, seenAt: from))
        let (sim, clock) = world(before, store: store)
        sim.ingest(.minute)
        func facts() -> String { "\(sim.inspect(spoilers: true))|\(store.loadBeats(day: dateKey(of: v.start, calendar: cal)))|\(sim.currentsDump())" }
        let a = sim.snapshot(), factsBefore = facts()
        clock.advance(to: during)
        let b = sim.snapshot(), factsDuring = facts()
        clock.advance(to: v.end.addingTimeInterval(1))
        let c = sim.snapshot()
        var bare = b.farm
        bare.storyLine = a.farm.storyLine
        check("E5 the visitor is up during the visit only", !isEgg(a.story) && isEgg(b.story) && !isEgg(c.story) && b.story.line == v.line && b.story.cast == v.cast)
        check("E5 canon, beats and currents are the same before, during and after", factsBefore == factsDuring && factsDuring == facts())
        check("E5 the farm half is unchanged but for the story line, and the records and areas are too", bare == a.farm && b.records.isEmpty && b.areas.isEmpty && c.farm == a.farm)
        check("E5 the spoiler-free inspection never lists the visitor", sim.inspect(spoilers: false).entities.map(\.id) == ["e00000000000a"])
    }

    // E6: a planned beat due while the visitor is up takes the stage.
    do {
        let store = InMemoryCanonStore()
        let (sim, clock) = world(before, store: store)
        sim.ingest(.minute)
        clock.advance(to: during)
        let first = isEgg(sim.snapshot().story)
        store.saveEntity(CanonEntity(id: "e00000000f001", role: .figure, name: "Marna", kind: "keeper", trait: "feeds the hens", look: "hen", origin: .local, state: .here, madeAt: before, seenAt: before))
        store.saveBeat(StoryBeat(id: "b0000000000h1", day: dateKey(of: v.start, calendar: cal), at: v.start, duration: 90, kind: .moment, who: ["e00000000f001"], cue: .home, line: "Marna waves at Jeb.", short: "Marna waves hello.", author: .local))
        clock.advance(to: v.start.addingTimeInterval(45))
        sim.ingest(.minute)
        let s = sim.snapshot().story
        check("E6 a due home beat takes over from the visitor", first && s.cast?.beat == "b0000000000h1" && s.line == "Marna waves hello.")
    }

    // E7: a restart in the middle of a visit picks the same visit up and ends it on time; another world has its own days.
    do {
        let (sim, clock) = world(v.start.addingTimeInterval(60))
        sim.ingest(.minute)
        let mid = sim.snapshot().story.cast
        clock.advance(to: v.end.addingTimeInterval(-1))
        let late = isEgg(sim.snapshot().story)
        clock.advance(to: v.end)
        check("E7 a sim started mid-visit shows the same visit and ends it at the same moment", mid == v.cast && late && !isEgg(sim.snapshot().story))
        let other: UInt64 = 7
        guard let o = EasterEggs.next(after: from, seed: other, calendar: cal) else { check("E7 seed 7 has a visit", false); return }
        let (moved, moving) = world(o.start.addingTimeInterval(-1))
        moved.attachCanon(InMemoryCanonStore(), seed: other)
        moved.ingest(.minute)
        moving.advance(to: o.start.addingTimeInterval(1))
        check("E7 attaching a world's canon moves the draw onto that world's seed", o.start != v.start && moved.snapshot().story.cast == o.cast)
        check("E7 the sim's next visit is the draw's, and the one in progress counts", moved.nextVisit() == o)
    }

    // E8: second by second through a visit that a trip cuts across, the visitor is up exactly while Jeb stays.
    do {
        let (sim, clock) = world(v.start.addingTimeInterval(-300))
        sim.ingest(.live(["aa11": LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm", "dur": 60, "t": 10, "v": 1]])!]))
        var agree = true, away = 0, staying = 0
        for s in 0..<Int(EasterEggs.span) {
            clock.advance(to: v.start.addingTimeInterval(Double(s)))
            let story = sim.snapshot().story
            if story.phase == .stay { staying += 1 } else { away += 1 }
            agree = agree && isEgg(story) == (story.phase == .stay)
        }
        check("E8 the visitor is up only while Jeb stays, never on a trip or an arrival (\(staying) s staying, \(away) s away)", agree && away > 0 && staying > 0)
    }
}
