// Smoke test for the JebSim module, linked as a library: a manual clock fires wakes in time order. Real clock tests come later.
import Foundation
import JebSim

var failed = false
func check(_ name: String, _ ok: Bool) {
    print("\(ok ? "PASS" : "FAIL")  \(name)")
    if !ok { failed = true }
}

let t0 = Date(timeIntervalSince1970: 1_780_000_000)
let clock = ManualSimClock(now: t0)
var order: [String] = []
clock.schedule(at: t0 + 20, key: "b") { order.append("b") }
clock.schedule(at: t0 + 10, key: "a") { order.append("a") }
clock.advance(to: t0 + 30)
check("S1 ManualSimClock fires two wakes in time order and moves now", order == ["a", "b"] && clock.now == t0 + 30)

// C1: wakes at the same `at` fire by sequence; a keyed reschedule replaces the old wake. Observes the fired-id list.
do {
    let c = ManualSimClock(now: t0)
    var ids: [String] = []
    c.schedule(at: t0 + 5, lane: .sim, key: nil) { ids.append("first") }
    c.schedule(at: t0 + 5, lane: .sim, key: "k") { ids.append("old") }
    c.schedule(at: t0 + 5, lane: .sim, key: nil) { ids.append("third") }
    c.schedule(at: t0 + 5, lane: .sim, key: "k") { ids.append("new") } // replaces "old", and sorts after "third"
    c.advance(to: t0 + 5)
    check("C1 same-time wakes fire by sequence and a keyed reschedule replaces the old wake", ids == ["first", "third", "new"])
    let t = c.schedule(at: t0 + 9, lane: .sim, key: nil) { ids.append("cancelled") }
    c.cancel(t)
    c.advance(to: t0 + 20)
    check("C1 cancel by token", ids == ["first", "third", "new"])
    // The same key in two lanes is two wakes.
    let d = ManualSimClock(now: t0)
    var seen: [String] = []
    d.schedule(at: t0 + 1, lane: .sim, key: "k") { seen.append("sim") }
    d.schedule(at: t0 + 1, lane: .stage("a"), key: "k") { seen.append("stage") }
    d.advance(to: t0 + 1)
    check("C1 a key is per lane", seen == ["sim", "stage"])
}

// C2: a stage wake 10 s out, its lane paused for 30 s and resumed, fires 10 s after the resume; a sim wake is unaffected.
do {
    let c = ManualSimClock(now: t0)
    let lane = SimLane.stage("s1")
    var fires: [(String, TimeInterval)] = []
    func note(_ n: String) { fires.append((n, c.now.timeIntervalSince(t0))) }
    c.schedule(at: t0 + 10, lane: lane, key: nil) { note("stage") }
    c.schedule(at: t0 + 12, lane: .sim, key: nil) { note("sim") }
    c.pause(lane)
    c.advance(to: t0 + 30)
    c.resume(lane)
    c.advance(to: t0 + 100)
    check("C2 a stage wake paused 30 s fires 10 s after resume, the sim wake on time",
          fires.map(\.0) == ["sim", "stage"] && fires.map(\.1) == [12, 40])
    // Paused part-way: 4 s run, 30 s paused, the 6 s left run after the resume. A wake set while paused counts from the resume.
    let e = ManualSimClock(now: t0)
    var at: [TimeInterval] = []
    e.schedule(at: t0 + 10, lane: lane, key: nil) { at.append(e.now.timeIntervalSince(t0)) }
    e.advance(to: t0 + 4)
    e.pause(lane)
    e.advance(to: t0 + 34)
    e.schedule(after: 5, lane: lane, key: nil) { at.append(e.now.timeIntervalSince(t0)) }
    check("C2 nothing in a paused lane is due", e.nextWake == nil && at.isEmpty)
    e.resume(lane)
    e.advance(to: t0 + 100)
    check("C2 remaining time is frozen, and a wake set while paused waits its full time after the resume", at == [39, 40])
    var s = ManualSimClock(now: t0)
    s.pause(.sim)
    var simFired = false
    s.schedule(at: t0 + 1, lane: .sim, key: nil) { simFired = true }
    s.advance(to: t0 + 2)
    check("C2 the sim lane cannot be paused", simFired)
    s = ManualSimClock(now: t0)
}

// C3: a recurring wake keeps its phase. A sim-lane one fires on its grid (phase 5, every 10: 5, 15, 25...) however the
// clock is driven. A stage-lane one keeps the grid in lane time: a 30 s pause moves every later fire by exactly 30 s.
do {
    let c = ManualSimClock(now: t0)
    var simAt: [TimeInterval] = [], stageAt: [TimeInterval] = []
    let lane = SimLane.stage("s2")
    c.recurring(every: 10, lane: .sim, phase: 5) { simAt.append(c.now.timeIntervalSince(t0)) }
    c.recurring(every: 10, lane: lane, phase: 5) { stageAt.append(c.now.timeIntervalSince(t0)) }
    c.advance(to: t0 + 22)
    c.pause(lane)
    c.advance(to: t0 + 52)
    c.resume(lane)
    c.advance(to: t0 + 80)
    check("C3 a sim recurring wake keeps its grid across a stage pause", simAt == [5, 15, 25, 35, 45, 55, 65, 75])
    check("C3 a stage recurring wake keeps its grid in lane time: later fires shift by the pause", stageAt == [5, 15, 55, 65, 75])
    let t = c.recurring(every: 10, lane: .sim, phase: 10) { simAt.append(-1) }
    c.cancel(t)
    c.advance(to: t0 + 200)
    check("C3 a cancelled recurring wake stops", !simAt.contains(-1))
}


// S1: every sim-day script runs headless through the JebSim SimDay driver; its output equals the script's block of the golden.
// sections.json runs its looks, days, moon and parse sections here too; its audit section needs the art and stays in the app,
// so that script is compared up to the "-- audit" line.
// A ManualSimClock on a gregorian calendar in America/Chicago, the script's .env sidecar as SimConfig, fixtures read here.
struct Fit30: TextFit { func lines(_ s: String) -> [String] { bubbleLines(s, chars: 30) } }

if let repo = ProcessInfo.processInfo.environment["JEBSIM_REPO"] {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    let goldenText = (try? String(contentsOfFile: repo + "/desktop/tests/simday-golden.txt", encoding: .utf8)) ?? ""
    var blocks: [String: String] = [:]
    var current: String?
    for line in goldenText.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
        if line.hasPrefix("== ") { current = String(line.dropFirst(3)) }
        if let c = current { blocks[c, default: ""] += line + "\n" }
    }
    let dir = repo + "/desktop/tests/simday"
    let scripts = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
    var s1Stores: [InMemoryCanonStore] = []
    check("S1 the simday scripts and the golden are there", !scripts.isEmpty && !blocks.isEmpty)
    for file in scripts {
        let path = dir + "/" + file
        guard let data = FileManager.default.contents(atPath: path), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = o["name"] as? String, let start = (o["start"] as? String).flatMap({ simLocal($0, calendar: cal) }) else {
            check("S1 \(file) reads", false); continue
        }
        var env: [String: String] = [:]
        if let side = try? String(contentsOfFile: path.replacingOccurrences(of: ".json", with: ".env"), encoding: .utf8) {
            for pair in side.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { env[kv[0]] = kv[1] }
            }
        }
        let config = SimConfig(placeSeed: env["JEB_PLACE"], placeSince: env["JEB_PLACE_SINCE"].flatMap(Double.init))
        let clock = ManualSimClock(now: start, calendar: cal)
        let canonStore = InMemoryCanonStore()
        s1Stores.append(canonStore)
        let sim = Sim(clock: clock, config: config, stateStore: InMemoryStoryStateStore(), textFit: Fit30(), canonStore: canonStore)
        var lines = ["== \(name)"]
        let sections = SimSections(calendar: cal, out: { lines.append($0) }, listDir: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }, readStore: { path in
            guard let d = FileManager.default.contents(atPath: path), let store = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
            var live: [String: Any] = [:]
            for (k, v) in store where k.hasPrefix("live:") { live[String(k.dropFirst(5))] = v }
            return (store["farm"] as? [String: Any], live, store["areas"] as? [String: Any], store["story"] != nil)
        })
        let day = SimDay(clock: clock, sim: sim, out: { lines.append($0) }, fixture: { rel in
            guard let d = FileManager.default.contents(atPath: repo + "/desktop/" + rel), let store = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
            var live: [String: [String: Any]] = [:]
            for (k, v) in store where k.hasPrefix("live:") { if let r = v as? [String: Any] { live[String(k.dropFirst(5))] = r } }
            return (live, store["areas"] as? [String: Any] ?? [:])
        }, section: { n, o in
            if !sections.run(n, o, root: repo + "/desktop") { lines.append(n == "audit" ? "" : "unknown section") }
        })
        for op in (o["ops"] as? [Any] ?? []).compactMap({ $0 as? [String: Any] }) { day.op(op) }
        var got = lines.joined(separator: "\n") + "\n"
        var want = blocks[name]
        if file == "sections.json" {
            // Up to the audit line: the audit's output needs the art (the app's side of the same golden).
            if let r = got.range(of: "-- audit\n") { got = String(got[..<r.upperBound]) }
            if let w = want, let r = w.range(of: "-- audit\n") { want = String(w[..<r.upperBound]) }
            print("NOTE  S1 sections.json is compared up to its audit section, which needs the art and runs in the app")
        }
        let ok = got == want
        check("S1 \(file) headless equals its golden block", ok)
        if !ok, let want {
            let a = got.split(separator: "\n", omittingEmptySubsequences: false), b = want.split(separator: "\n", omittingEmptySubsequences: false)
            for i in 0..<min(a.count, b.count) where a[i] != b[i] { print("  first difference at line \(i + 1)\n  got:  \(a[i])\n  want: \(b[i])"); break }
        }
    }
    // L5: planLocal is never called by these scripts, so the beat source finds nothing and no entity or beat is made.
    check("L5 after the S1 scripts (planLocal never called) the canon stores hold 0 beats and 0 entities", !s1Stores.isEmpty && s1Stores.allSatisfy { $0.beatCount == 0 && $0.loadEntities().isEmpty })
} else {
    check("S1 JEBSIM_REPO is set (the runner passes the repo root)", false)
}

// R1: the system registry. The built-ins run in registration order; a test economy system, backed by a tiny data table and
// registered without touching the core, adds its output to the snapshot. Observes the snapshot and the registry's name list.
do {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    let noon = cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12))!
    var farm = Farm()
    farm.unlocks = ["creek", "lunch"]; farm.festival = (d: "2026-12-25", tint: "gold")
    let reg = SystemRegistry()
    check("R1 the built-ins are registered, in order", reg.names == ["looks", "almanac", "festival", "holiday"])
    let base = reg.run(farm: farm, now: noon, calendar: cal)
    check("R1 the built-ins fill looks, day flags, festival tint and holidays",
          base.looks.map(\.id) == ["creek", "lunch"] && base.day.isChristmas && base.festivalTint == "gold" && base.holidays.first == "christmas" && base.extras.isEmpty)
    // The economy: one crop table, a rule that lists the crops a farm unlocks (a row whose "need" is below the unlock count).
    let table = DataTable(name: "crops", rows: [.init("corn", ["need": 1]), .init("apples", ["need": 2]), .init("tobacco", ["need": 9])])
    reg.register(TableSystem(name: "economy", table: table) { t, input in
        t.rows.filter { ($0.values["need"] ?? 0) <= input.farm.unlocks.count }.map(\.id)
    })
    reg.register(TableSystem(name: "late", table: DataTable(name: "none", rows: [])) { _, input in ["looks=\(input.snapshot.looks.count)", "extras=\(input.snapshot.extras.keys.sorted().joined(separator: ","))"] })
    let snap = reg.run(farm: farm, now: noon, calendar: cal)
    check("R1 a registered system's output is in the snapshot, built-ins unchanged", snap.extras["economy"] == ["corn", "apples"] && snap.looks == base.looks && snap.day == base.day)
    check("R1 systems run in registration order: a later one sees the earlier ones' output", snap.extras["late"] == ["looks=2", "extras=economy"] && reg.names == ["looks", "almanac", "festival", "holiday", "economy", "late"])
    reg.register(TableSystem(name: "economy", table: DataTable(name: "crops", rows: [.init("tobacco", ["need": 0])])) { t, _ in t.rows.map(\.id) })
    check("R1 registering a name again replaces it in place", reg.names.firstIndex(of: "economy") == 4 && reg.run(farm: farm, now: noon, calendar: cal).extras["economy"] == ["tobacco"])
    // The meaning half rides along: the after-rain and the star reach the looks.
    farm.unlocks = ["afterrain"]
    var meaning = FarmSnapshot(); meaning.wet = true; meaning.rainbow = true
    check("R1 the meaning half feeds the systems", reg.run(farm: farm, now: noon, calendar: cal, meaning: meaning).looks.map(\.id) == ["puddles", "rainbow"])
}

// D1: daysBetween counts in the injected calendar's zone, never the machine's. A date key is a calendar day in `calendar`, so
// the count is the same whatever the zone; a DST change inside the span does not turn a day into 0 or 2. Observes the count.
do {
    func zone(_ id: String) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: id)!; return c }
    for id in ["Pacific/Kiritimati", "America/Chicago", "UTC", "Pacific/Pago_Pago"] {
        let c = zone(id)
        check("D1 daysBetween in \(id): a week, a day over the March DST change, a leap year, backwards, same day",
              daysBetween("2026-03-01", "2026-03-08", calendar: c) == 7 && daysBetween("2026-03-07", "2026-03-08", calendar: c) == 1
              && daysBetween("2027-12-31", "2028-03-01", calendar: c) == 61 && daysBetween("2026-12-25", "2026-12-20", calendar: c) == -5 && daysBetween("2026-12-25", "2026-12-25", calendar: c) == 0)
    }
    check("D1 daysBetween: a key that is not a date is Int.max", daysBetween("2026-13-01", "2026-12-01", calendar: zone("UTC")) == Int.max && daysBetween("x", "2026-12-01", calendar: zone("UTC")) == Int.max)
    // The zone matters where it can: a calendar whose zone has a gap at midnight (Sao Paulo's old DST start) still counts calendar days.
    check("D1 dropLooks live-ness follows the injected calendar's day", {
        let farm = Farm(["surprises": [["kind": "decor", "day": "2026-12-25", "lasts": "today", "sprites": [["sprite": "cow", "zone": "yard"]]]]])
        // 23:30 on the 24th in Chicago is already the 25th (and 17:30) in Kiritimati (UTC+14, 20 hours ahead of Chicago).
        let t = zone("America/Chicago").date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 23, minute: 30))!
        return farm.dropLooks(now: t, calendar: zone("America/Chicago")).isEmpty && farm.dropLooks(now: t, calendar: zone("Pacific/Kiritimati")).count == 1
    }())
}

// S2: the thread state round trip. The app's StoryStateFile writes exactly {"d":..,"id":..,"step":N}\n, mode 0600, and a fresh
// StorySystem on the same file restores the step; the in-memory store does the same without a file.
do {
    let work = (ProcessInfo.processInfo.environment["JEBSIM_TMP"] ?? NSTemporaryDirectory()) + "/story-state"
    let t1 = Date(timeIntervalSince1970: 1_780_000_000)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    func trip(_ store: StoryStateStore, clock: ManualSimClock) -> StorySystem {
        let story = StorySystem(clock: clock, config: SimConfig(), stateStore: store, textFit: Fit30())
        // one session at home with a happening: a call, then a trip (which advances the thread)
        let rec = LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm"]])!
        story.ingest(live: ["aa11": rec])
        clock.advance(to: clock.now.addingTimeInterval(1200))
        story.ingest(live: ["aa11": LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm"]])!])
        return story
    }
    let file = StoryStateFile(path: work + "/story.json", homeDir: nil)
    let clock = ManualSimClock(now: t1, calendar: cal)
    let first = trip(file, clock: clock)
    let stepOf = { (s: StorySystem) -> String in s.debug.components(separatedBy: " ").first { $0.hasPrefix("step=") } ?? "" }
    let attrs = try? FileManager.default.attributesOfItem(atPath: work + "/story.json")
    let bytes = FileManager.default.contents(atPath: work + "/story.json").flatMap { String(data: $0, encoding: .utf8) } ?? ""
    let dayKey = dateKey(of: clock.now, calendar: cal)
    let shape = bytes.hasPrefix("{\"d\":\"\(dayKey)\",\"id\":\"") && bytes.hasSuffix("\"step\":1}\n") && bytes.filter({ $0 == "\n" }).count == 1
    check("S2 the file holds the day, the thread id and the step, one line", shape && stepOf(first) == "step=1")
    check("S2 the file is mode 0600 and no .tmp is left", (attrs?[.posixPermissions] as? NSNumber)?.intValue == 0o600 && !FileManager.default.fileExists(atPath: work + "/story.json.tmp"))
    let second = StorySystem(clock: ManualSimClock(now: t1, calendar: cal), config: SimConfig(), stateStore: StoryStateFile(path: work + "/story.json", homeDir: nil), textFit: Fit30())
    check("S2 a fresh story on the same file restores the step", stepOf(second) == "step=1")
    try? "{\"d\":\"\(dayKey)\",\"id\":\"nope\",\"step\":1}\n".write(toFile: work + "/story.json", atomically: false, encoding: .utf8)
    let third = StorySystem(clock: ManualSimClock(now: t1, calendar: cal), config: SimConfig(), stateStore: StoryStateFile(path: work + "/story.json", homeDir: nil), textFit: Fit30())
    check("S2 a state with an unknown thread id is ignored", stepOf(third) == "step=-1")
    let mem = InMemoryStoryStateStore()
    let m1 = trip(mem, clock: ManualSimClock(now: t1, calendar: cal))
    let m2 = StorySystem(clock: ManualSimClock(now: t1, calendar: cal), config: SimConfig(), stateStore: mem, textFit: Fit30())
    check("S2 the in-memory store keeps the same bytes and restores the step", mem.data == StoryState.encode(day: dayKey, id: StoryState.decode(mem.data ?? Data())?.id ?? "", step: 1) && stepOf(m1) == "step=1" && stepOf(m2) == "step=1")
}

// N5: the Sim facade. (a) Two onEvent subscribers each pull snapshot() after an event and get equal snapshots (the debug
// strings). (b) With every stage lane paused, advancing the manual clock still moves the story: the sim lane is never paused.
// Observes the snapshot's debug string and the events.
do {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    let clock = ManualSimClock(now: Date(timeIntervalSince1970: 1_780_000_000), calendar: cal)
    let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30())
    var seenA: [String] = [], seenB: [String] = [], events = 0
    sim.onEvent { _ in events += 1; seenA.append(sim.snapshot().debug) }
    sim.onEvent { _ in seenB.append(sim.snapshot().debug) }
    for id in ["a", "b", "c"] { clock.pause(.stage(id)) }
    func record() -> LiveRecord { LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm"]])! }
    sim.ingest(.live(["aa11": record()]))
    let before = sim.snapshot().debug
    for _ in 0..<40 { clock.advance(to: clock.now.addingTimeInterval(30)) } // the clock alone: no ingest after the first
    let after = sim.snapshot().debug
    check("N5 the story moves on the manual clock with every stage lane paused (debug changed, events fired)", before != after && events > 0)
    check("N5 two subscribers pulling after each event get equal snapshots", !seenA.isEmpty && seenA == seenB && seenA.count == events && seenA.last == after)
    check("N5 the snapshot carries the story view, the farm meaning and the holidays", sim.snapshot().story.kindName == after.components(separatedBy: " ")[0].replacingOccurrences(of: "place=", with: "").components(separatedBy: ":")[0]
          && sim.snapshot().farm.looks.isEmpty && sim.snapshot().holidays == sim.snapshot().farm.holidays)
    sim.ingest(.farm(Farm(["unlocks": ["creek"]])))
    check("N5 a farm event reaches the registered systems", sim.snapshot().farm.looks.map(\.id) == ["creek"])
}

runCurrentsTests(check)
runGateTests(check)
runCanonTests(check)
runLocalTests(check)
runSpotlightTests(check)
runCadenceTests(check)
runDirectorTests(check)
runKitTests(check)
runStageTests(check)
runSkipTests(check)
runCatchUpTests(check)
runPluginTests(check)
runSpriteTests(check)
runEggTests(check)

exit(failed ? 1 : 0)
