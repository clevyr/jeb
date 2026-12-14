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


// S1: every sim-day script (except sections.json, which needs the farm and calendar rules and the audit that stay in the
// app until chunk 2.7) runs headless through the JebSim SimDay driver; its output equals the script's block of the golden.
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
    check("S1 the simday scripts and the golden are there", !scripts.isEmpty && !blocks.isEmpty)
    for file in scripts {
        guard file != "sections.json" else { print("NOTE  S1 sections.json skipped: it needs the looks, days and moon rules (chunk 2.7) and the app's audit"); continue }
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
        let story = StorySystem(clock: clock, config: config, stateStore: InMemoryStoryStateStore(), textFit: Fit30())
        var lines = ["== \(name)"]
        let day = SimDay(clock: clock, story: story, out: { lines.append($0) }, fixture: { rel in
            guard let d = FileManager.default.contents(atPath: repo + "/desktop/" + rel), let store = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
            var live: [String: [String: Any]] = [:]
            for (k, v) in store where k.hasPrefix("live:") { if let r = v as? [String: Any] { live[String(k.dropFirst(5))] = r } }
            return (live, store["areas"] as? [String: Any] ?? [:])
        }, section: { n, _ in lines.append("unknown section") })
        for op in (o["ops"] as? [Any] ?? []).compactMap({ $0 as? [String: Any] }) { day.op(op) }
        let got = lines.joined(separator: "\n") + "\n"
        let ok = got == blocks[name]
        check("S1 \(file) headless equals its golden block", ok)
        if !ok, let want = blocks[name] {
            let a = got.split(separator: "\n", omittingEmptySubsequences: false), b = want.split(separator: "\n", omittingEmptySubsequences: false)
            for i in 0..<min(a.count, b.count) where a[i] != b[i] { print("  first difference at line \(i + 1)\n  got:  \(a[i])\n  want: \(b[i])"); break }
        }
    }
} else {
    check("S1 JEBSIM_REPO is set (the runner passes the repo root)", false)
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

exit(failed ? 1 : 0)
