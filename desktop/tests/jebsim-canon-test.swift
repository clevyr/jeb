// Chunk 3.4 tests (canon, plants, novelty, naming, the currents' saved form), compiled with jebsim-test.swift by
// run-jebsim-test.sh. main.swift calls runCanonTests. Everything runs on an in-memory store and a manual clock: no I/O.
import Foundation
import JebSim

let NM1_GOLDEN = ["Tansy Wagner", "Briar Bottom", "Wade's Shovel"]

func runCanonTests(_ check: (String, Bool) -> Void) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    let t0 = Date(timeIntervalSince1970: 1_780_000_000)   // 2026-05-28 15:26 in Chicago
    let day: TimeInterval = 86_400
    func makeCanon(seed: UInt64 = 7, taken: @escaping (String) -> Bool = { _ in false }) -> (Canon, InMemoryCanonStore) {
        let store = InMemoryCanonStore(seed: 1, taken: taken)
        return (Canon(store: store, seed: seed, theme: .appalachian, calendar: cal), store)
    }
    let idShape = try! NSRegularExpression(pattern: "^[a-z][0-9a-f]{12}$")
    func isID(_ s: String) -> Bool { idShape.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    let nameShape = try! NSRegularExpression(pattern: "^[A-Za-z][A-Za-z .'-]{1,23}$")
    func isName(_ s: String) -> Bool { nameShape.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    func farewell(_ c: Canon, _ id: String, at: Date) {
        c.saveBeat(StoryBeat(id: c.newBeatID(), day: dateKey(of: at, calendar: cal), at: at, duration: 90, kind: .farewell, who: [id], cue: .road, line: "They tip a hat and go.", short: "A hat tips.", author: .local))
    }
    func plantIn(_ c: Canon, from: Date, days: Double = 2, target: String? = nil) -> Plant {
        c.plant(author: .local, kind: "weather", target: target, payload: "{\"a\":1}", dueFrom: from, dueTo: from.addingTimeInterval(days * day), now: t0)!
    }

    // CA1 an entity seen on two distinct local days is an anchor; seen twice on one day it is not
    do {
        let (c, _) = makeCanon()
        let e = c.create(role: .figure, kind: "miller", trait: "slow to anger", look: "apron", now: t0)!
        check("CA1 a new entity starts new, not an anchor, zero days seen, with a well-formed id and name", e.state == .new && !e.anchor && e.daysSeen == 0 && isID(e.id) && e.id.hasPrefix("e") && isName(e.name))
        let a = c.see(e.id, now: t0)!
        let b = c.see(e.id, now: t0 + 3600)!   // same Chicago day
        check("CA1 seen twice on the same local day: here, days seen 1, no anchor", a.state == .here && b.daysSeen == 1 && !b.anchor)
        let d = c.see(e.id, now: t0 + day)!
        check("CA1 seen on a second local day: days seen 2 and an anchor", d.daysSeen == 2 && d.anchor && c.entity(e.id)?.anchor == true)
        let e2 = c.create(role: .place, kind: "hill", trait: "windy", look: "bare", now: t0)!
        _ = c.see(e2.id, now: t0)
        let e2b = c.see(e2.id, now: t0 + 10 * 3600)   // 01:26 the next Chicago day, only 10 hours later
        check("CA1 days are local days, not 24-hour spans (a sight 10 hours later falls on the next local day)", e2b?.daysSeen == 2 && e2b?.anchor == true)
    }

    // CA2 the two-step departure and the anchor's dormancy
    do {
        let (c, _) = makeCanon()
        let e = c.create(role: .figure, kind: "baker", trait: "early riser", look: "cap", now: t0)!
        c.see(e.id, now: t0)
        check("CA2 non-anchor at +3d minus a second is still here", c.sweep(now: t0 + 3 * day - 1).isEmpty && c.entity(e.id)?.state == .here)
        let s3 = c.sweep(now: t0 + 3 * day)
        check("CA2 non-anchor unseen 3 days goes leaving (seen time untouched)", s3.entities == [e.id] && c.entity(e.id)?.state == .leaving && c.entity(e.id)?.seenAt == t0)
        check("CA2 leaving unseen 3 days and 1 second is not gone yet", c.sweep(now: t0 + 4 * day - 1).isEmpty)
        check("CA2 a leaving entity unseen 4 days with no farewell planned is still leaving", c.sweep(now: t0 + 4 * day).isEmpty && c.entity(e.id)?.state == .leaving)
        farewell(c, e.id, at: t0 + 3 * day)
        let s4 = c.sweep(now: t0 + 4 * day)
        check("CA2 a leaving entity unseen 4 days with its farewell planned is gone, goneAt set", s4.entities == [e.id] && c.entity(e.id)?.state == .gone && c.entity(e.id)?.goneAt == t0 + 4 * day)
        check("CA2 a gone entity is not seen again", c.see(e.id, now: t0 + 5 * day) == nil && c.entity(e.id)?.state == .gone)
        let (c2, _) = makeCanon()
        let a = c2.create(role: .figure, kind: "smith", trait: "stern", look: "apron", now: t0)!
        c2.see(a.id, now: t0); c2.see(a.id, now: t0 + day)
        c2.sweep(now: t0 + day + 3 * day)
        check("CA2 an anchor unseen 3 days goes dormant", c2.entity(a.id)?.state == .dormant && c2.entity(a.id)?.anchor == true)
        c2.sweep(now: t0 + day + 30 * day)
        check("CA2 a dormant anchor is never gone through a sweep", c2.entity(a.id)?.state == .dormant)
        c2.see(a.id, now: t0 + day + 31 * day)
        check("CA2 a dormant anchor seen again is here", c2.entity(a.id)?.state == .here)
        let l = c2.create(role: .thing, kind: "fiddle", trait: "old", look: "worn", now: t0)!
        c2.see(l.id, now: t0)
        c2.sweep(now: t0 + 3 * day)
        c2.see(l.id, now: t0 + 3 * day + 5)
        check("CA2 a leaving entity seen again is here", c2.entity(l.id)?.state == .here)
        check("CA2 the constants", Canon.anchorDays == 2 && Canon.leaveAfterDays == 3 && Canon.goneAfterLeavingDays == 1 && Canon.maxLeavingDays == 14 && Canon.interpretationLife == 14 * day)
    }

    // CA10 nobody goes without a farewell, short of 14 days leaving
    do {
        let (c, _) = makeCanon()
        let e = c.create(role: .figure, kind: "baker", trait: "early riser", look: "cap", now: t0)!
        c.see(e.id, now: t0)
        c.sweep(now: t0 + 5 * day)
        c.sweep(now: t0 + 19 * day - 1)
        check("CA10 a leaver with no farewell is still leaving a second before 14 days of it", c.entity(e.id)?.state == .leaving)
        c.sweep(now: t0 + 19 * day)
        check("CA10 and is gone at 14 days leaving, farewell or not", c.entity(e.id)?.state == .gone && c.entity(e.id)?.goneAt == t0 + 19 * day)

        let (c2, _) = makeCanon()
        let old = c2.create(role: .figure, kind: "smith", trait: "stern", look: "apron", now: t0)!
        c2.see(old.id, now: t0); c2.see(old.id, now: t0 + day)
        c2.sweep(now: t0 + 30 * day)   // an anchor: dormant
        c2.depart(old.id, now: t0 + 40 * day)
        c2.sweep(now: t0 + 40 * day)
        c2.sweep(now: t0 + 54 * day - 1)
        check("CA10 one the model asked to leave, long unseen, counts its 14 days from the asking", c2.entity(old.id)?.state == .leaving)
        farewell(c2, old.id, at: t0 + 54 * day - 1)
        c2.sweep(now: t0 + 54 * day - 1)
        check("CA10 and goes as soon as its farewell is planned", c2.entity(old.id)?.state == .gone)

        let (c3, _) = makeCanon()
        let asked = c3.create(role: .figure, kind: "miller", trait: "kind", look: "apron", now: t0)!
        c3.see(asked.id, now: t0)
        c3.depart(asked.id, now: t0 + 60)
        farewell(c3, asked.id, at: t0 + 60)
        c3.sweep(now: t0 + 120)
        check("CA10 one just seen and asked to leave waits out the unseen days, farewell planned or not", c3.entity(asked.id)?.state == .leaving)
        c3.sweep(now: t0 + 12 * day)
        check("CA10 a farewell 12 days old still counts", c3.entity(asked.id)?.state == .gone)

        let (c4, _) = makeCanon()
        let back = c4.create(role: .figure, kind: "drover", trait: "walks", look: "cap", now: t0)!
        c4.see(back.id, now: t0)
        c4.depart(back.id, now: t0)
        farewell(c4, back.id, at: t0)
        c4.see(back.id, now: t0 + 60)
        c4.sweep(now: t0 + 6 * day)
        c4.sweep(now: t0 + 6 * day + 60)
        check("CA10 a farewell from before it came back does not count for the next leaving", c4.entity(back.id)?.state == .leaving)
    }

    // CA3 a gist is live at +14d minus a second and gone at +14d
    do {
        let (c, _) = makeCanon()
        let i = c.interpret(current: "c000000000001", gist: "a busy stretch, honey for the road", author: .haiku, now: t0)!
        check("CA3 expiry is at + 14 days", i.expiresAt == t0 + 14 * day && isID(i.id))
        check("CA3 live one second before expiry", c.liveGists(now: t0 + 14 * day - 1) == ["a busy stretch, honey for the road"])
        check("CA3 gone at exactly expiry", c.liveGists(now: t0 + 14 * day).isEmpty)
        check("CA3 a gist of 49 characters or an empty one is refused", c.interpret(current: "c000000000001", gist: String(repeating: "g", count: 49), author: .local, now: t0) == nil
              && c.interpret(current: "c000000000001", gist: "", author: .local, now: t0) == nil && c.interpret(current: "c000000000001", gist: String(repeating: "g", count: 48), author: .local, now: t0) != nil)
    }

    // CA4 plants never show on a user-facing snapshot; only the inspector with spoilers lists them
    do {
        let clock = ManualSimClock(now: t0, calendar: cal)
        let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30())
        func record() -> LiveRecord { LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm"]])! }
        sim.ingest(.live(["aa11": record()]))
        sim.ingest(.farm(Farm(["unlocks": ["creek"]])))
        var typeNames: [String] = []
        func walk(_ v: Any, depth: Int) {
            typeNames.append(String(describing: type(of: v)))
            guard depth < 10 else { return }
            for child in Mirror(reflecting: v).children { walk(child.value, depth: depth + 1) }
        }
        walk(sim.snapshot(), depth: 0)
        check("CA4 the walk saw the snapshot's values (self-check)", typeNames.count > 20 && typeNames.contains { $0.contains("StoryView") })
        check("CA4 no value in a real SimSnapshot has a type named for a plant", !typeNames.contains { $0.contains("Plant") })
        let (c, _) = makeCanon()
        let p = plantIn(c, from: t0)
        check("CA4 inspect without spoilers lists no plants", c.inspect(spoilers: false).plants.isEmpty)
        check("CA4 inspect with spoilers lists the plant", c.inspect(spoilers: true).plants == [p])
    }

    // CA5 a plant sprouts inside its window, deterministically per seed
    do {
        var times: [UInt64: Date] = [:]
        for seed in [UInt64(1), 2] {
            let (c, _) = makeCanon(seed: seed)
            let from = t0 + day
            let p = plantIn(c, from: from, days: 3)
            let s1 = Plants.sproutTime(p, seed: seed)
            check("CA5 seed \(seed): sprout time inside [dueFrom, dueTo]", s1 >= p.dueFrom && s1 <= p.dueTo)
            check("CA5 seed \(seed): the same seed gives the same time", Plants.sproutTime(p, seed: seed) == s1)
            check("CA5 seed \(seed): before the time the plant stays hidden", c.sweep(now: s1 - 1).isEmpty && c.inspect(spoilers: true).plants.first?.state == .hidden)
            let s = c.sweep(now: s1)
            check("CA5 seed \(seed): at the time it sprouts", s.sprouted == [p.id] && c.inspect(spoilers: true).plants.first?.state == .sprouted)
            times[seed] = s1
            let (late, _) = makeCanon(seed: seed)
            let q = plantIn(late, from: from, days: 3)
            late.sweep(now: from + 10 * day)
            check("CA5 seed \(seed): a late sweep still sprouts it (catch-up)", late.inspect(spoilers: true).plants.first(where: { $0.id == q.id })?.state == .sprouted)
        }
        // the same plant id under two seeds need not match, but each is stable; different seeds move the time for at least one of several ids
        let probe = Plant(id: "p000000000001", author: .local, madeAt: t0, dueFrom: t0, dueTo: t0 + 3 * day, kind: "weather", targetEntity: nil, payload: "{}")
        let spread = Set((1...20).map { Plants.sproutTime(probe, seed: UInt64($0)) })
        check("CA5 different seeds spread the sprout time", spread.count > 10)
        let (c, _) = makeCanon()
        let target = c.create(role: .figure, kind: "miller", trait: "kind", look: "apron", now: t0)!
        let p = plantIn(c, from: t0 + 10 * day, target: target.id)
        c.see(target.id, now: t0)
        c.sweep(now: t0 + 3 * day); farewell(c, target.id, at: t0 + 3 * day); c.sweep(now: t0 + 4 * day)   // leaving, then gone, all before the plant is due
        let state = c.inspect(spoilers: true).plants.first(where: { $0.id == p.id })?.state
        check("CA5 a hidden plant whose target is gone is dropped (never sprouts)", c.entity(target.id)?.state == .gone && state == .dropped)
        check("CA5 a plant window under 1 day or over 3 days, or a 257-byte payload, is refused",
              c.plant(author: .local, kind: "weather", payload: "{}", dueFrom: t0, dueTo: t0 + day - 1, now: t0) == nil
              && c.plant(author: .local, kind: "weather", payload: "{}", dueFrom: t0, dueTo: t0 + 3 * day + 1, now: t0) == nil
              && c.plant(author: .local, kind: "weather", payload: "{\"k\":\"" + String(repeating: "a", count: 249) + "\"}", dueFrom: t0, dueTo: t0 + day, now: t0) == nil)
    }

    // CA6 reinterpretation adds a gist and keeps the old one until it expires
    do {
        let (c, _) = makeCanon()
        c.interpret(current: "c000000000001", gist: "a quiet stretch", author: .local, now: t0)
        let later = t0 + 5 * day
        c.reinterpret(current: "c000000000001", gist: "the quiet ended with a rush", author: .haiku, now: later)
        check("CA6 both gists are live after a reinterpretation", c.liveGists(now: later) == ["a quiet stretch", "the quiet ended with a rush"])
        check("CA6 the old one drops at its own expiry, the new stays", c.liveGists(now: t0 + 14 * day) == ["the quiet ended with a rush"])
        check("CA6 the new one drops at its own expiry", c.liveGists(now: later + 14 * day).isEmpty)
    }

    // NV1 novelty
    do {
        check("NV1 an exact repeat (case and punctuation differ) is 1000", Novelty.penalty("Honey, for the ROAD!", against: ["honey for the road"]) == 1000)
        check("NV1 an unrelated gist is 0", Novelty.penalty("rain on a tin roof", against: ["honey for the road"]) == 0)
        check("NV1 partial overlap is the word-set Jaccard in thousandths (3 shared of 5 distinct: 600)", Novelty.penalty("honey for the road", against: ["honey for the hill"]) == 600)
        check("NV1 rounding: 1 shared of 3 distinct is 333, 2 of 3 is 667", Novelty.penalty("a b", against: ["b c"]) == 333 && Novelty.penalty("a b c", against: ["a b"]) == 667)
        check("NV1 the worst match over the list counts", Novelty.penalty("honey for the road", against: ["rain", "honey for the hill", "honey road"]) == 600)
        check("NV1 an empty list is 0", Novelty.penalty("anything", against: []) == 0)
        check("NV1 normalize keeps letters and single spaces only", Novelty.normalize("  Don't  stop-now 42! ") == "don t stop now")
    }

    // NM1 to NM4 naming
    do {
        let ids = ["e0123456789ab", "e00000000cafe", "effffffffffff"]
        let roles: [EntityRole] = [.figure, .place, .thing]
        let drawn = zip(roles, ids).map { Naming.name(seed: 42, theme: .appalachian, role: $0, id: $1, taken: { _ in false }) ?? "nil" }
        check("NM1 a fixed seed, theme, role and id give the golden names (\(drawn))", drawn == NM1_GOLDEN)
        check("NM1 the same inputs always give the same name", (0..<5).allSatisfy { _ in Naming.name(seed: 42, theme: .appalachian, role: .figure, id: ids[0], taken: { _ in false }) == drawn[0] })
        check("NM1 a different seed or id changes the name", Naming.draw(seed: 43, theme: .appalachian, role: .figure, id: ids[0], attempt: 0) != drawn[0]
              || Naming.draw(seed: 44, theme: .appalachian, role: .figure, id: ids[0], attempt: 0) != drawn[0])

        func hexID(_ n: Int) -> String { "e" + String(repeating: "0", count: 12 - String(n, radix: 16).count) + String(n, radix: 16) }
        for role in roles {
            var live: Set<String> = []
            var all: [String] = []
            var misses = 0
            for n in 1...1000 {
                guard let name = Naming.name(seed: 9, theme: .appalachian, role: role, id: hexID(n), taken: { live.contains($0.lowercased()) }) else { misses += 1; continue }
                live.insert(name.lowercased())
                all.append(name)
            }
            check("NM2 \(role.rawValue): 1000 draws all found a name and match the entity pattern", misses == 0 && all.count == 1000 && all.allSatisfy(isName))
            check("NM2 \(role.rawValue): with live names taken, all 1000 are unique ignoring case", Set(all.map { $0.lowercased() }).count == 1000)
        }

        let first = Naming.draw(seed: 5, theme: .appalachian, role: .figure, id: ids[0], attempt: 0)
        let second = Naming.draw(seed: 5, theme: .appalachian, role: .figure, id: ids[0], attempt: 1)
        check("NM3 a taken first draw is skipped for the attempt-1 draw (and the two differ)", first != second
              && Naming.name(seed: 5, theme: .appalachian, role: .figure, id: ids[0], taken: { $0 == first }) == second)
        check("NM3 taken ignoring case: the check goes through the caller's closure", Naming.name(seed: 5, theme: .appalachian, role: .figure, id: ids[0], taken: { $0.lowercased() == first.lowercased() }) == second)
        var tried = 0
        check("NM3 always taken gives nil after 32 attempts", Naming.name(seed: 5, theme: .appalachian, role: .figure, id: ids[0], taken: { _ in tried += 1; return true }) == nil && tried == 32)
        let (c, _) = makeCanon(taken: { _ in true })
        check("NM3 an entity cannot be made when no name is found (fail closed)", c.create(role: .figure, kind: "miller", trait: "kind", look: "apron", now: t0) == nil && c.entities().isEmpty)
        let (c2, _) = makeCanon()
        let made = (0..<20).compactMap { _ in c2.create(role: .figure, kind: "miller", trait: "kind", look: "apron", now: t0) }
        check("NM3 live entity names are unique ignoring case through the store's check", made.count == 20 && Set(made.map { $0.name.lowercased() }).count == 20)
        check("NM3 a refused kind or trait makes nothing", c2.create(role: .figure, kind: "Miller", trait: "kind", look: "x", now: t0) == nil && c2.create(role: .figure, kind: "miller", trait: "", look: "x", now: t0) == nil)

        // NM4 only table parts, and every table combination fits the pattern
        let t = Naming.tables(.appalachian)
        check("NM4 table sizes (60 given, 60 surnames, at least 100 place prefixes, at least 16 suffixes, at least 30 nouns)",
              t.given.count == 60 && t.surnames.count == 60 && t.placePrefixes.count >= 100 && t.placeSuffixes.count >= 16 && t.thingNouns.count >= 30)
        check("NM4 no table repeats a word", [t.given, t.surnames, t.placePrefixes, t.placeSuffixes, t.thingNouns].allSatisfy { Set($0).count == $0.count })
        check("NM4 every figure combination fits the pattern", t.given.allSatisfy { g in t.surnames.allSatisfy { isName(g + " " + $0) } })
        check("NM4 every place combination fits the pattern", t.placePrefixes.allSatisfy { p in t.placeSuffixes.allSatisfy { isName(p + " " + $0) } })
        check("NM4 every thing combination fits the pattern", t.given.allSatisfy { g in t.thingNouns.allSatisfy { isName(g + "'s " + $0) } })
        for role in roles {
            let ok = (1...1000).allSatisfy { n -> Bool in
                let name = Naming.draw(seed: 3, theme: .appalachian, role: role, id: hexID(n), attempt: 0)
                switch role {
                case .figure:
                    let p = name.split(separator: " ").map(String.init)
                    return p.count == 2 && t.given.contains(p[0]) && t.surnames.contains(p[1])
                case .place:
                    let p = name.split(separator: " ", maxSplits: 1).map(String.init)
                    return p.count == 2 && t.placePrefixes.contains(p[0]) && t.placeSuffixes.contains(p[1])
                case .thing:
                    let p = name.components(separatedBy: "'s ")
                    return p.count == 2 && t.given.contains(p[0]) && t.thingNouns.contains(p[1])
                }
            }
            check("NM4 \(role.rawValue): 1000 draws decompose into table parts only", ok)
        }
    }

    // CU7 currents export and restore
    do {
        func sig(_ kind: SignalKind, _ source: SourceKind, count: Int, at: Date) -> Signal { Signal(kind: kind, source: source, count: count, at: at) }
        let stream1: [Signal] = [sig(.arrived, .sessions, count: 2, at: t0), sig(.busyStretch, .workday, count: 1, at: t0 + 600), sig(.connector, .slack, count: 5, at: t0 + 1200),
                                 sig(.lateNight, .sessions, count: 1, at: t0 + 3000), sig(.returned, .sessions, count: 1, at: t0 + 4000)]
        let stream2: [Signal] = [sig(.quiet, .sessions, count: 1, at: t0 + 7200), sig(.connector, .slack, count: 2, at: t0 + 7300), sig(.together, .sessions, count: 3, at: t0 + 9000),
                                 sig(.projectShift, .workday, count: 1, at: t0 + 20_000)]
        func setUp() -> Currents {
            let c = Currents(seed: 11)
            stream1.forEach(c.feed)
            for cur in c.live(now: t0 + 4000).prefix(3) { c.link(entity: "e00000000000" + String(cur.kind.rawValue.count), current: cur.id, weightMilli: 300) }
            c.markRead(id: c.live(now: t0 + 4000)[0].id, at: t0 + 4000)
            return c
        }
        let a = setUp()
        let exported = a.export()
        let b = Currents(seed: 11)
        b.restore(exported)
        let now1 = t0 + 5000
        check("CU7 the restored dump is byte for byte the dump it was exported from", !a.dump(now: now1).isEmpty && b.dump(now: now1) == a.dump(now: now1) && b.export() == exported)
        check("CU7 the export is sorted and carries the shares, asOf, bornAt, fedAt, readMilli, links and the sequence",
              exported.currents.map(\.id) == exported.currents.map(\.id).sorted() && exported.sequence == UInt64(exported.currents.count) && !exported.links.isEmpty
              && exported.currents.contains { $0.shares.count > 1 } && exported.currents.contains { $0.readMilli > 0 })
        stream2.forEach(a.feed); stream2.forEach(b.feed)
        let end = t0 + 30_000
        check("CU7 feeding on after a restore matches the instance that was never restored (ids, sequence and all)", a.dump(now: end) == b.dump(now: end) && a.export() == b.export())
        // through the Sim: the saved currents come back at the next start
        let store = InMemoryCanonStore()
        let clock = ManualSimClock(now: t0, calendar: cal)
        let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), canonStore: store)
        check("CU7 a sim with nothing to save leaves the store without currents", store.loadCurrents() == nil)
        sim.ingest(.signal(sig(.connector, .slack, count: 2, at: t0)))
        check("CU7 a fed signal saves the currents", store.loadCurrents()?.currents.count == 1)
        let again = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), canonStore: store)
        check("CU7 a new sim over the same store restores them (same dump)", again.currentsDump() == sim.currentsDump() && !again.currentsDump().isEmpty)
    }
}
