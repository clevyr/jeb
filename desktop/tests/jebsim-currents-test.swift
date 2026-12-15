// Chunk 3.3 tests (signals and currents), compiled with jebsim-test.swift by run-jebsim-test.sh. main.swift calls runCurrentsTests.
import Foundation
import JebSim

func runCurrentsTests(_ check: (String, Bool) -> Void) {
    let t0 = Date(timeIntervalSince1970: 1_780_000_000)
    let hour: TimeInterval = 3600
    func sig(_ kind: SignalKind, _ source: SourceKind = .sessions, count: Int = 1, at: Date = t0) -> Signal { Signal(kind: kind, source: source, count: count, at: at) }
    let idShape = try! NSRegularExpression(pattern: "^[ce][0-9a-f]{12}$")
    func isID(_ s: String) -> Bool { idShape.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    // CU1 strength after k half-lives, as a pure function and through a current
    let busyH = CurrentKind.busy.halfLife
    check("CU1 half-lives are the design's constants", CurrentKind.allCases.map { $0.halfLife / hour } == [2, 3, 12, 24, 4, 24, 6]
          && CurrentKind.allCases.map(\.rawValue) == ["busy", "quiet", "late", "away", "together", "change", "chatter"])
    check("CU1 1000 after 1, 2, 3 half-lives is 500, 250, 125", [1.0, 2, 3].map { Currents.fade(1000, elapsed: $0 * busyH, halfLife: busyH) } == [500, 250, 125])
    check("CU1 a non-round elapsed time rounds to thousandths (1.5 half-lives: 354; 700 over 5000 s of 12 h: 646; 1000 over 3333 s of 2 h: 726)",
          [Currents.fade(1000, elapsed: 1.5 * busyH, halfLife: busyH), Currents.fade(700, elapsed: 5000, halfLife: CurrentKind.late.halfLife), Currents.fade(1000, elapsed: 3333, halfLife: busyH)] == [354, 646, 726])
    let c1 = Currents(seed: 1)
    c1.feed(sig(.busyStretch, count: 3))   // 400 x 3 caps at 1000
    let busyID = c1.live(now: t0).first?.id ?? ""
    check("CU1 a fed current reads 1000, then 500 and 250 after one and two half-lives", [0, busyH, 2 * busyH].map { c1.strength(of: busyID, now: t0 + $0) } == [1000, 500, 250])
    check("CU1 fade never grows backwards in time", Currents.fade(500, elapsed: -100, halfLife: busyH) == 500)

    // CU2 one signal feeds two currents; one current links to three entities
    let c2 = Currents(seed: 2)
    c2.feed(sig(.lateNight))
    let kinds2 = c2.live(now: t0).map(\.kind)
    check("CU2 one late-night signal feeds two currents (late and busy)", kinds2.sorted { $0.rawValue < $1.rawValue } == [.busy, .late])
    check("CU2 the feed table gives every signal kind at least one current, each weight in 1...1000",
          SignalKind.allCases.allSatisfy { k in !Currents.feeds(k).isEmpty && Currents.feeds(k).count <= 2 && Currents.feeds(k).allSatisfy { (1...1000).contains($0.weightMilli) } })
    let late = c2.live(now: t0).first { $0.kind == .late }!
    let ents = ["e000000000001", "e000000000002", "e000000000003"]
    let ok = ents.enumerated().map { c2.link(entity: $1, current: late.id, weightMilli: 100 * ($0 + 1)) }
    check("CU2 one current links to three entities, read back sorted with weights", ok == [true, true, true]
          && c2.entities(of: late.id) == [Link(entity: ents[0], current: late.id, weightMilli: 100), Link(entity: ents[1], current: late.id, weightMilli: 200), Link(entity: ents[2], current: late.id, weightMilli: 300)])
    check("CU2 an entity reads its currents; a bad id or an unknown current is refused",
          c2.currents(of: ents[1]) == [late.id] && !c2.link(entity: "slack-name", current: late.id, weightMilli: 5) && !c2.link(entity: ents[0], current: "c999999999999", weightMilli: 5))

    // CU3 structural privacy: a Current and a Signal hold only enums, ids, Ints, Dates and collections of those
    func clean(_ v: Any, label: String?) -> Bool {
        if v is Int || v is Date { return true }
        if let s = v as? String { return label == "id" && isID(s) }
        let m = Mirror(reflecting: v)
        switch m.displayStyle {
        case .enum: return m.children.isEmpty
        case .optional, .struct, .tuple, .collection, .dictionary, .set: return m.children.allSatisfy { clean($0.value, label: $0.label) }
        default: return false
        }
    }
    let c3 = Currents(seed: 3)
    for k in SignalKind.allCases { for s in SourceKind.allCases { c3.feed(sig(k, s, count: 2)) } }
    let all3 = c3.live(now: t0)
    check("CU3 every current (all seven kinds, three sources) walks clean", all3.count == 7 && all3.allSatisfy { clean($0, label: nil) && isID($0.id) })
    check("CU3 every signal walks clean", SignalKind.allCases.allSatisfy { clean(sig($0, .slack, count: 5), label: nil) })
    check("CU3 the walk rejects a free string (self-check)", !clean(("hello", 1), label: nil) && !clean(["ZZMARK7"], label: nil))

    // CU4 the same stream gives identical bytes
    func run(seed: UInt64) -> String {
        let c = Currents(seed: seed)
        c.feed(sig(.arrived)); c.feed(sig(.busyStretch, count: 2, at: t0 + 600)); c.feed(sig(.connector, .slack, count: 4, at: t0 + 900))
        c.feed(sig(.lateNight, at: t0 + 2 * hour)); c.feed(sig(.left, at: t0 + 3 * hour))
        if let id = c.live(now: t0 + 3 * hour).first?.id { _ = c.link(entity: "e00000000000a", current: id, weightMilli: 400); _ = c.link(entity: "e00000000000b", current: id, weightMilli: 100) }
        return c.dump(now: t0 + 4 * hour)
    }
    let d1 = run(seed: 7), d2 = run(seed: 7)
    check("CU4 two fresh instances, same seed and stream, give identical dump bytes", d1 == d2 && d1.split(separator: "\n").count >= 5)
    check("CU4 a different seed changes the ids but not the shape", run(seed: 8) != d1)

    // CU6 forgetting a source removes its contribution; the current then fades
    let c6 = Currents(seed: 6)
    c6.feed(sig(.connector, .slack, count: 2))     // chatter 250 x 2 = 500 from slack
    c6.feed(sig(.connector, .workday, count: 1))   // 250 from workday
    let chat = c6.live(now: t0).first!
    check("CU6 two sources contribute: 750, sorted by source", chat.kind == .chatter && c6.strength(of: chat.id, now: t0) == 750 && c6.contributions(of: chat.id, now: t0).map(\.source) == [.workday, .slack])
    c6.forget(source: .slack)
    check("CU6 forgetting slack leaves workday's 250 only", c6.strength(of: chat.id, now: t0) == 250 && c6.contributions(of: chat.id, now: t0).map(\.source) == [.workday])
    let half = CurrentKind.chatter.halfLife
    check("CU6 it is still live a half-life on (125), then marked faded once under 50 (after 3 half-lives)",
          c6.live(now: t0 + half).count == 1 && c6.strength(of: chat.id, now: t0 + half) == 125 && c6.live(now: t0 + 3 * half).isEmpty)
    check("CU6 the faded current carries fadedAt", c6.current(chat.id)?.fadedAt != nil)
    let c6b = Currents(seed: 6)
    c6b.feed(sig(.connector, .slack, count: 2))
    let only = c6b.live(now: t0).first!.id
    c6b.forget(source: .slack)
    check("CU6 forgetting a current's only source fades it at once", c6b.live(now: t0).isEmpty && c6b.current(only)?.fadedAt != nil)
    c6b.feed(sig(.connector, .workday, at: t0 + 60))
    check("CU6 a later signal to a faded kind is born new, with another id", c6b.live(now: t0 + 60).count == 1 && c6b.live(now: t0 + 60).first?.id != only)

    // reinterpretation hook
    let c7 = Currents(seed: 9)
    c7.feed(sig(.connector, .slack))   // chatter 250
    let id7 = c7.live(now: t0).first!.id
    check("CU7 a rise of 250 is under the 300 threshold", c7.needsReading(now: t0).isEmpty)
    c7.feed(sig(.connector, .slack, at: t0 + 60))   // about 499
    check("CU7 a rise of 300 or more since the last reading asks for one", c7.needsReading(now: t0 + 60) == [id7])
    c7.markRead(id: id7, at: t0 + 60)
    check("CU7 marked read, it does not ask", c7.needsReading(now: t0 + 60).isEmpty)
    c7.feed(sig(.connector, .slack, at: t0 + 120))
    check("CU7 a further rise under 300 does not ask again", c7.needsReading(now: t0 + 120).isEmpty)
    c7.feed(sig(.connector, .slack, count: 3, at: t0 + 180))
    check("CU7 a further rise over 300 does", c7.needsReading(now: t0 + 180) == [id7])

    // session signals
    let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let noon = Date(timeIntervalSince1970: 1_780_056_000)          // 12:00 UTC
    let night = noon + 13 * hour                                   // 01:00 UTC
    func rec(_ at: Date, busy: Bool = false, area: String? = nil) -> LiveRecord {
        var d: [String: Any] = ["v": 1, "at": at.timeIntervalSince1970 * 1000, "frame": 0, "busy": busy]
        if let area { d["area"] = area }
        return LiveRecord(d)!
    }
    func kinds(_ s: [Signal]) -> [String] { s.map { "\($0.kind.rawValue)\($0.count)" } }
    func derive(_ p: [String: LiveRecord], _ n: [String: LiveRecord], _ now: Date) -> [String] { kinds(SessionSignals.derive(prev: p, next: n, now: now, calendar: cal)) }
    check("SS1 the first session after none arrives", derive([:], ["a": rec(noon)], noon) == ["arrived1"])
    check("SS2 the last one going stale is a left", derive(["a": rec(noon)], ["a": rec(noon)], noon + 700) == ["left1"])
    check("SS3 a second session makes them together; an unchanged set says nothing", derive(["a": rec(noon)], ["a": rec(noon), "b": rec(noon)], noon) == ["together2"]
          && derive(["a": rec(noon), "b": rec(noon)], ["a": rec(noon), "b": rec(noon)], noon).isEmpty)
    check("SS4 back after an hour is a returned; after five hours also a long absence",
          derive(["a": rec(noon - hour)], ["a": rec(noon)], noon) == ["returned1"] && derive(["a": rec(noon - 5 * hour)], ["a": rec(noon)], noon) == ["returned1", "longAbsence1"])
    check("SS5 activity arriving at 01:00 is late night; the same at noon is not", derive([:], ["a": rec(night)], night) == ["arrived1", "lateNight1"] && !derive([:], ["a": rec(noon)], noon).contains("lateNight1"))
    check("SS6 busy rising is a busy stretch; busy ending with none busy is a quiet",
          derive(["a": rec(noon)], ["a": rec(noon, busy: true)], noon) == ["busyStretch1"] && derive(["a": rec(noon, busy: true)], ["a": rec(noon)], noon) == ["quiet1"])
    check("SS7 a changed area is a project shift", derive(["a": rec(noon, area: "00000001")], ["a": rec(noon, area: "00000002")], noon) == ["projectShift1"])
    check("SS8 hidden sessions do not count", derive([:], ["a": { var r = rec(noon); r.hidden = true; return r }()], noon).isEmpty)
    let sigs = SessionSignals.derive(prev: [:], next: ["secret-token-1": rec(night), "secret-token-2": rec(night)], now: night, calendar: cal)
    check("SS9 output is sorted by kind and holds no token", sigs == sigs.sorted { SignalKind.allCases.firstIndex(of: $0.kind)! < SignalKind.allCases.firstIndex(of: $1.kind)! }
          && !"\(sigs)".contains("secret-token"))

    // the sim: a signal event feeds the currents, and the live stream derives signals; the snapshot's debug string is untouched
    let clock = ManualSimClock(now: noon, calendar: cal)
    let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), currentsSeed: 11)
    check("SM1 a fresh sim has no currents", sim.currentsDump().isEmpty)
    sim.ingest(.signal(Signal(kind: .connector, source: .slack, count: 2, at: noon)))
    check("SM1 a signal event feeds a chatter current", sim.currentsDump().contains(" chatter 500 ") && sim.currentsDump().contains("[slack=500]"))
    sim.ingest(.live(["a": rec(noon), "b": rec(noon)]))
    let dump = sim.currentsDump()
    check("SM1 a live set derives arrived and together into the together current (two arrivals 500 + two together 800, capped at 1000)", dump.contains(" together 1000 ") && dump.contains("[sessions=1000]"))
}
