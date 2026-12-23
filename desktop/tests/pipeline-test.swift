// The story pipeline driver (docs/design/story-engine.md 2.9 to 2.11), compiled by run-pipeline-test.sh (also `--build OUT`, which dev/run
// uses) with the real StoryDirector, World, Store reader and JebSim. It stands in for the rest of the app (the globals below) and for the
// Claude Code mod (a fake that reads story-ask.json from the home and writes the `story` ring to the store, the shape mod/hooks/story.ts writes).
//   pipeline-test --phase ask|take|all|catchup --home DIR --days N --seed S --scenario NAME --model stub|real [--start EPOCH]
// Scenarios (stub model): good, bad-good (the mod's first answer fails its check, the retry is good: only the good one is written), bad-bad
// (two failures: a decline is written), no-budget (the story budget is spent: nothing is written), silence (nothing is written).
// Phase ask: opens the world in DIR on a manual sim clock and runs until an ask is written (the fake mod does not answer it). Phase take: reopens
// the world and takes whatever ring the store holds (the stub's mod answers the written ask first). The real model has no fake mod. Phase all: N days, the fake mod answering each ask 2 minutes after it is written, a canon dump at the end.
// Phase catchup (CC6, story-engine 3.11): launches, sleep and wake against the same world; prints PASS/FAIL and exits 1 on a FAIL.
// The store is JEB_STORE_PATH, else DIR/store.json. Report lines go to stdout (time is sim time; ids are shown as ask#N); logs go to stderr.
// The dev trace (DevTrace.swift) is on in the driver, and the report's step lines are its rows.
import Foundation
import JebSim
import SQLite3

// MARK: Stand-ins for the app's globals

var env: [String: String] = { var e = ProcessInfo.processInfo.environment; e["JEB_DEV"] = "1"; return e }()
var jebHome = ""
var simClock: SimClock = ManualSimClock(now: Date(timeIntervalSince1970: 0))
func nowDate() -> Date { simClock.now }
func wallDate(_ simNow: Date) -> Date { simNow }
func log(_ message: String) { FileHandle.standardError.write(Data("[pipeline] \(message)\n".utf8)) }
struct AppFlags { var creativeDrops = true }
enum AppFlagsFile { static func load() -> AppFlags { AppFlags() } }
struct PipeFit: TextFit {
    func lines(_ s: String) -> [String] { s.count <= 30 ? [s] : [String(s.prefix(30)), String(s.dropFirst(30).prefix(30))] }
}

func die(_ message: String) -> Never {
    FileHandle.standardError.write(Data("pipeline-test: \(message)\n".utf8))
    exit(2)
}

/// The world's canon store with seeded ids: the world mints random ids and the name generator draws from them, so a run would not repeat.
final class PipeCanon: CanonStore {
    private let inner: CanonStore
    private let seed: UInt64
    private let now: () -> Date
    private var count = 0
    init(inner: CanonStore, seed: UInt64, now: @escaping () -> Date) { self.inner = inner; self.seed = seed; self.now = now }
    func loadEntities() -> [CanonEntity] { inner.loadEntities() }
    @discardableResult func saveEntity(_ e: CanonEntity) -> Bool { inner.saveEntity(e) }
    @discardableResult func saveEntity(_ e: CanonEntity, sprite: EntitySprite) -> Bool { inner.saveEntity(e, sprite: sprite) }
    func loadSprite(entity: String) -> EntitySprite? { inner.loadSprite(entity: entity) }
    @discardableResult func setSpriteHidden(entity: String, _ hidden: Bool) -> Bool { inner.setSpriteHidden(entity: entity, hidden) }
    func loadInterpretations() -> [Interpretation] { inner.loadInterpretations() }
    @discardableResult func saveInterpretation(_ i: Interpretation) -> Bool { inner.saveInterpretation(i) }
    func loadPlants() -> [Plant] { inner.loadPlants() }
    @discardableResult func savePlant(_ p: Plant) -> Bool { inner.savePlant(p) }
    @discardableResult func saveBeat(_ b: StoryBeat) -> Bool { inner.saveBeat(b) }
    func loadBeats(day: String) -> [StoryBeat] { inner.loadBeats(day: day) }
    func loadCurrents() -> CurrentsExport? { inner.loadCurrents() }
    func saveCurrents(_ c: CurrentsExport) { inner.saveCurrents(c) }
    func nameTaken(_ name: String) -> Bool { inner.nameTaken(name) }
    func mintID(prefix: String) -> String {
        count += 1
        var h: UInt64 = 0xcbf2_9ce4_8422_2325   // FNV-1a over seed, prefix, the clock's second and a counter
        for b in "\(seed)|\(prefix)|\(Int(now().timeIntervalSince1970))|\(count)".utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return prefix + String(format: "%012llx", h & 0xFFFF_FFFF_FFFF)
    }
}

// MARK: Arguments

var phase = "all", homeArg: String?, days = 1, seed: UInt64 = 424242, scenario = "good", model = "stub", startArg: Double?
let argv = CommandLine.arguments
var ai = 1
while ai < argv.count {
    let flag = argv[ai]
    guard ai + 1 < argv.count else { die("\(flag) needs a value") }
    let value = argv[ai + 1]
    switch flag {
    case "--phase": phase = value
    case "--home": homeArg = value
    case "--days": guard let n = Int(value), (1...60).contains(n) else { die("--days is 1 to 60") }; days = n
    case "--seed": guard let n = UInt64(value) else { die("--seed is a number") }; seed = n
    case "--scenario": scenario = value
    case "--model": model = value
    case "--start": guard let n = Double(value) else { die("--start is epoch seconds") }; startArg = n
    default: die("unknown flag \(flag)")
    }
    ai += 2
}
guard ["ask", "take", "all", "catchup"].contains(phase) else { die("--phase is ask, take, all or catchup") }
guard ["good", "bad-good", "bad-bad", "no-budget", "silence"].contains(scenario) else { die("--scenario is good, bad-good, bad-bad, no-budget or silence") }
guard ["stub", "real"].contains(model) else { die("--model is stub or real") }
if model == "real" && phase == "all" { die("--model real needs --phase ask or --phase take") }

// MARK: Home, store, settings

var madeTemp: String?
let home: String = {
    if let h = homeArg {
        guard h.hasPrefix("/") else { die("--home must be an absolute path") }
        guard !DevTrace.isInstalled(h) else { die("refusing the installed home") }   // by path, before anything is created
        try? FileManager.default.createDirectory(atPath: h, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return h
    }
    let t = NSTemporaryDirectory() + "jeb-pipeline-\(getpid())"
    try? FileManager.default.createDirectory(atPath: t, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    madeTemp = t
    return t
}()
jebHome = home
let storeFile = env["JEB_STORE_PATH"] ?? home + "/store.json"
env["JEB_STORE_PATH"] = storeFile
let suiteName = "com.jeb.pipeline-test.\(getpid())"
UserDefaults().removePersistentDomain(forName: suiteName)
let settings = UserDefaults(suiteName: suiteName)!
func cleanUp() {
    UserDefaults().removePersistentDomain(forName: suiteName)
    if let t = madeTemp { try? FileManager.default.removeItem(atPath: t) }
}

// MARK: Time and text helpers

let calendar = Calendar.current
func hms(_ d: Date) -> String {
    let c = calendar.dateComponents([.hour, .minute, .second], from: d)
    return String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
}
func stamp(_ d: Date) -> String { "\(dateKey(of: d, calendar: calendar)) \(hms(d))" }
func out(_ line: String) { print(line); fflush(stdout) }

// MARK: Rig

final class Rig {
    let clock = ManualSimClock(now: Date(timeIntervalSince1970: 0))
    let world: World
    let sim: Sim
    let driver: StoryDirector
    var labels: [String: String] = [:]
    var lastTraceRow: Int64 = 0
    var handled = Set<String>()   // ask ids the fake mod has answered or ignored
    var live: [String: LiveRecord] { ["tok": LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0])!] }

    /// The beats a launch's catch-up reported and the story_beat rows it added (both 0 without `launch`).
    var launched = (reported: 0, rows: 0)

    var beatRows: Int { world.withStory { (try? $0.store.scalar("SELECT count(*) FROM story_beat")) ?? nil }.flatMap { Int($0) } ?? -1 }
    var lastSeen: Date? { world.withStory { $0.meta("last_seen") }.flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) } }

    /// `start` is given by the caller, or read from the world (the last ask's time plus 2 minutes) when nil and the world has asks.
    /// `launch` runs the launch catch-up before the driver starts, as main.swift does.
    init(start: Date?, launch: Bool = false, catchesUp: Bool = true) {
        simClock = clock
        let w = World(home: home, now: { [clock] in clock.now }, log: { log("world: \($0)") })
        w.open()
        guard w.store.isWritable else { die("the world in \(home) is not writable") }
        world = w
        if w.withStory({ $0.meta("pipeline_seed") }) == nil {   // a fresh world: a fixed seed, so names and currents repeat
            _ = try? w.withStory { try $0.setMeta("world_seed", String(seed)); try $0.setMeta("pipeline_seed", "1") }
        }
        let worldSeed = w.withStory({ $0.meta("world_seed") }).flatMap { UInt64($0) } ?? seed
        let known = Rig.allAsks(w)
        clock.now = start ?? known.last.map { Date(timeIntervalSince1970: Double($0.madeAt) + 120) } ?? Date()
        sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: PipeFit())
        sim.attachCanon(PipeCanon(inner: w.canonStore, seed: worldSeed, now: { [clock] in clock.now }), seed: worldSeed)
        DevTrace.shared = DevTrace(home: home, env: env, now: { [clock] in clock.now })
        guard DevTrace.shared != nil else { die("the dev trace did not open in \(home)") }
        driver = StoryDirector(world: w, sim: sim, settings: settings, sprites: SpriteCheck.References(font: [:], palette: [], colours: [:], stock: []), catchesUp: catchesUp)
        for (i, a) in known.enumerated() { labels[a.id] = "ask#\(i + 1)" }
        lastTraceRow = traceRows(after: Int64.max).last?.rowid ?? maxTraceRow()
        if launch {
            let before = beatRows
            let n = driver.catchUp(now: clock.now)
            launched = (n, beatRows - before)
        }
        driver.noteActivity(live: live, now: clock.now)
        driver.start()
    }

    func finish() {
        flushTrace()
        world.close()
    }

    // Trace

    private func openTrace() -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(DevTrace.path(home: home), &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        return db
    }

    private func maxTraceRow() -> Int64 {
        guard let db = openTrace() else { return 0 }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT coalesce(max(rowid), 0) FROM ev", -1, &st, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(st) }
        return sqlite3_step(st) == SQLITE_ROW ? sqlite3_column_int64(st, 0) : 0
    }

    private func traceRows(after row: Int64) -> [(rowid: Int64, ts: Int64, kind: String, ask: String?, slot: String?, json: String)] {
        guard row != Int64.max, let db = openTrace() else { return [] }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT rowid, ts, kind, ask_id, slot, json FROM ev WHERE rowid > ? ORDER BY rowid", -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, row)
        func text(_ i: Int32) -> String? { sqlite3_column_text(st, i).map { String(cString: $0) } }
        var rows: [(rowid: Int64, ts: Int64, kind: String, ask: String?, slot: String?, json: String)] = []
        while sqlite3_step(st) == SQLITE_ROW {
            rows.append((sqlite3_column_int64(st, 0), sqlite3_column_int64(st, 1), text(2) ?? "", text(3), text(4), text(5) ?? "{}"))
        }
        return rows
    }

    func label(_ id: String) -> String {
        if let l = labels[id] { return l }
        let l = "ask#\(labels.count + 1)"
        labels[id] = l
        return l
    }

    /// Prints the trace rows added since the last flush as report lines.
    func flushTrace() {
        let names = ["ask": "ask written", "ask-failed": "ask not written", "ring": "ring read", "take": "take result", "apply": "apply counts", "local": "local plan", "outage": "outage count"]
        for r in traceRows(after: lastTraceRow) {
            lastTraceRow = r.rowid
            let at = stamp(Date(timeIntervalSince1970: Double(r.ts)))
            out("\(at)  \(names[r.kind] ?? r.kind)\(r.slot.map { " slot=\($0)" } ?? "")\(r.ask.map { " \(label($0))" } ?? "") \(r.json)")
        }
    }

    // Asks

    static func allAsks(_ w: World) -> [(id: String, madeAt: Int64, state: String)] {
        w.withStory { (try? $0.store.rows("SELECT id, made_at, state FROM story_ask ORDER BY made_at, id")) ?? [] }.compactMap { r in
            guard let id = r[0], let at = r[1].flatMap({ Int64($0) }), let state = r[2] else { return nil }
            return (id, at, state)
        }
    }

    func pendingAsks() -> [(id: String, madeAt: Int64, state: String)] { Rig.allAsks(world).filter { $0.state == "written" && !handled.contains($0.id) } }

    // The fake mod

    func modAnswers() {
        for ask in pendingAsks() {
            handled.insert(ask.id)
            let name = label(ask.id)
            guard model == "stub" else { continue }
            guard let bytes = FileManager.default.contents(atPath: home + "/story-ask.json"),
                  let askJSON = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any], askJSON["id"] as? String == ask.id else {
                out("\(stamp(clock.now))  mod: no ask file for \(name)"); continue
            }
            switch scenario {
            case "good":
                writeRing(reply(for: askJSON))
                out("\(stamp(clock.now))  mod: reply written for \(name)")
            case "bad-good":
                out("\(stamp(clock.now))  mod: first answer failed its check for \(name), retried")
                writeRing(reply(for: askJSON))
                out("\(stamp(clock.now))  mod: reply written for \(name)")
            case "bad-bad":
                out("\(stamp(clock.now))  mod: two answers failed their check for \(name)")
                writeRing(["declined": true, "id": ask.id, "v": 1])
                out("\(stamp(clock.now))  mod: decline written for \(name)")
            case "no-budget":
                out("\(stamp(clock.now))  mod: story budget spent, nothing written for \(name)")
            default:
                out("\(stamp(clock.now))  mod: silent for \(name)")
            }
            if scenario == "good" || scenario == "bad-good" || scenario == "bad-bad" {
                clock.advance(to: clock.now.addingTimeInterval(120))   // the store watch picks the write up
                takePhase()
            }
        }
    }

    /// A good reply for the ask: a meeting with the first cast member, or a newcomer when the cast is empty. Shapes are the contract's.
    func reply(for ask: [String: Any]) -> [String: Any] {
        let cast = (ask["cast"] as? [[String: Any]]) ?? []
        let currents = (ask["currents"] as? [[String: Any]]) ?? []
        var reply: [String: Any] = ["departs": [], "id": ask["id"] as? String ?? "", "plants": [], "v": 1, "wants": [], "thread": "the honey run"]
        reply["interpretations"] = currents.first.flatMap { $0["kind"] as? String }.map { [["current": $0, "gist": "a busy stretch, so honey for the road"]] } ?? []
        if let first = cast.first, let id = first["id"] as? String, let who = first["name"] as? String {
            reply["beats"] = [["cue": "road", "kind": "meet", "line": "\(who) waves Jeb down to talk about the honey run.", "short": "Honey run, Jeb?", "who": [id]]]
            reply["newcomers"] = []
            reply["summary"] = "\(who) asks about the honey run."
        } else {
            reply["beats"] = [["cue": "arrive", "kind": "meet", "line": "A tinker with a squeaky cart rolls up behind Jeb.", "short": "Squeaky cart here.", "who": ["n1"]]]
            reply["newcomers"] = [["kind": "tinker", "kit": ["build": "stocky", "form": "person", "hat": "brim", "main": "denim", "rests": "ground", "size": "m", "trim": "wood"],
                                   "ref": "n1", "role": "figure", "trait": "mends anything but his own cart"]]
            reply["summary"] = "A tinker turns up on the road."
        }
        return reply
    }

    /// Adds `entry` to the store's `story` ring the way ringWith does (3 entries, newest last, an entry for an id already there replaces it).
    func writeRing(_ entry: [String: Any]) {
        var store = (FileManager.default.contents(atPath: storeFile).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let previous = ((store["story"] as? [String: Any])?["ring"] as? [[String: Any]]) ?? []
        let ring = Array((previous.filter { $0["id"] as? String != entry["id"] as? String } + [entry]).suffix(3))
        store["story"] = ["ring": ring, "v": 1] as [String: Any]
        guard let data = try? JSONSerialization.data(withJSONObject: store, options: [.sortedKeys]) else { return }
        let tmp = storeFile + ".tmp"
        guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) else { die("cannot write the store") }
        rename(tmp, storeFile)
    }

    // Phases

    /// Phase one: runs the sim until a new ask is written (the stub model's fake mod answers it as it goes), or `end`.
    func askPhase(until end: Date) {
        let before = Rig.allAsks(world).count
        runUntil(end) { Rig.allAsks(self.world).count > before }
        if Rig.allAsks(world).count == before { out("\(stamp(clock.now))  no ask was due") }
    }

    /// Phase two: takes whatever ring the store holds into the world.
    func takePhase() {
        guard let data = FileManager.default.contents(atPath: storeFile), let ring = storeSlices(data)?.story else {
            out("\(stamp(clock.now))  ring read: none in the store")
            return
        }
        driver.takeReplies(ring, now: clock.now)
        flushTrace()
    }

    /// Runs the clock to `end`, wake by wake. `stop`, when given, ends the run early once it is true after a wake.
    func runUntil(_ end: Date, stop: (() -> Bool)? = nil) {
        var guardCount = 0
        while let next = clock.nextWake, next <= end, guardCount < 100_000 {
            guardCount += 1
            clock.advance(to: next)
            flushTrace()
            if model == "stub" && phase == "all" { modAnswers() }   // phase ask leaves its ask for the take phase
            if let stop, stop() { return }
        }
        if clock.now < end { clock.advance(to: end) }
        flushTrace()
    }

    // The canon dump: names, kinds, states and text only, never an id.

    func dump() {
        func rows(_ sql: String) -> [[String?]] { world.withStory { (try? $0.store.rows(sql)) ?? [] } }
        func show(_ r: [String?]) -> String { r.map { $0 ?? "-" }.joined(separator: " | ") }
        out("== asks")
        for r in rows("SELECT day, slot, state, tries FROM story_ask ORDER BY day, made_at, slot") { out(show(r)) }
        out("== entities")
        for r in rows("SELECT role, kind, name, state, origin FROM entity ORDER BY made_at, name") { out(show(r)) }
        out("== beats")
        let beats = rows("SELECT id, day, cue, kind, author, state, short FROM story_beat ORDER BY at, short")
        for b in beats {
            let who = world.withStory { (try? $0.store.rows("SELECT e.name FROM story_beat_who w JOIN entity e ON e.id = w.entity_id WHERE w.beat_id = ? ORDER BY w.ord", [.text(b[0] ?? "")])) ?? [] }
            out(show(Array(b.dropFirst())) + " | who: " + who.compactMap { $0[0] }.joined(separator: ", "))
        }
        out("== log")
        for r in rows("SELECT day, summary FROM story_log ORDER BY at, summary") { out(show(r)) }
        out("== thread")
        for r in rows("SELECT title, state FROM story_thread ORDER BY opened, title") { out(show(r)) }
        out("== counts")
        for (label, sql) in [("interpretations", "SELECT count(*) FROM interpretation"), ("plants", "SELECT count(*) FROM plant")] {
            out("\(label): \(rows(sql).first?.first.flatMap { $0 } ?? "?")")
        }
    }
}

// MARK: Catch-up (CC6)

/// Launches, ticks, sleep and wake against one world. Times start off hours (18:00), so no ask is written.
func catchUpPhase(from t0: Date) -> Bool {
    var ok = true
    func check(_ name: String, _ pass: Bool) { out("\(pass ? "PASS" : "FAIL")  \(name)"); if !pass { ok = false } }
    func at(_ hours: Double) -> Date { t0.addingTimeInterval((hours * 3600).rounded()) }
    let minute = 1.0 / 60

    let first = Rig(start: t0, launch: true)
    check("CC6 a first run adds no chapter and saves last-seen", first.launched == (0, 0) && first.lastSeen == t0)
    first.driver.tick(now: at(5 * minute))
    check("CC6 a tick within 10 minutes does not save again", first.lastSeen == t0)
    first.driver.tick(now: at(11 * minute))
    check("CC6 a tick after 10 minutes saves last-seen", first.lastSeen == at(11 * minute))
    first.driver.saveLastSeen(now: at(15 * minute))
    check("CC6 shutdown saves last-seen", first.lastSeen == at(15 * minute))
    first.finish()

    let again = Rig(start: at(6), launch: true)
    check("CC6 reopening after a gap adds 1 to 3 beat rows and moves last-seen", (1...3).contains(again.launched.rows) && again.launched.reported == again.launched.rows && again.lastSeen == at(6))
    let total = again.beatRows
    again.finish()

    let twice = Rig(start: at(6 + 2 * minute), launch: true)
    check("CC6 a second reopen adds none", twice.launched == (0, 0) && total > 0)

    twice.driver.willSleep(now: at(7))
    check("CC6 going to sleep saves last-seen", twice.lastSeen == at(7))
    for h in [8.0, 9, 10, 11] { twice.clock.now = at(h); twice.driver.tick(now: at(h)) }
    twice.driver.saveLastSeen(now: at(11))
    check("CC6 ticks and a shutdown during sleep do not move last-seen", twice.lastSeen == at(7))
    var before = twice.beatRows
    twice.clock.now = at(13)
    let woke = twice.driver.didWake(now: at(13))
    check("CC6 waking after a long sleep adds the chapter once and moves last-seen", (1...3).contains(woke) && twice.beatRows - before == woke && twice.lastSeen == at(13))
    before = twice.beatRows
    check("CC6 a second wake adds none", twice.driver.didWake(now: at(13 + minute)) == 0 && twice.beatRows == before)
    twice.driver.tick(now: at(13 + 20 * minute))
    check("CC6 ticks save last-seen again after a wake", twice.lastSeen == at(13 + 20 * minute))
    twice.finish()

    let fixed = Rig(start: at(30), launch: true, catchesUp: false)
    fixed.driver.tick(now: at(31))
    fixed.driver.willSleep(now: at(31))
    check("CC6 a fixed clock makes no chapter and leaves last-seen alone", fixed.launched == (0, 0) && fixed.driver.didWake(now: at(40)) == 0 && fixed.lastSeen == at(13 + 20 * minute))
    fixed.finish()

    // P4: a reply that was taken but put no beat on stage hands its slot to the local director, once
    let empty = Rig(start: at(50), catchesUp: false)
    empty.sim.ingest(.signal(Signal(kind: .busyStretch, source: .sessions, count: 3, at: at(50))))   // so the local director has something to say
    let askID = "a00000000e001"
    try? empty.world.withStory { try $0.insertAsk(id: askID, day: dateKey(of: at(50), calendar: calendar), slot: "pm", madeAt: at(50)) }
    let ring = Data("""
        {"ring":[{"beats":[{"cue":"road","kind":"meet","line":"Nobody in the cast waves.","short":"A wave.","who":["e000000000000"]}],"departs":[],"id":"\(askID)","interpretations":[],"newcomers":[],"plants":[],"summary":"Nothing to stage.","thread":null,"v":1,"wants":[]}],"v":1}
        """.utf8)
    func count(_ sql: String) -> String { empty.world.withStory { (try? $0.store.scalar(sql)) ?? nil } ?? "?" }
    let beats = empty.beatRows, asks = count("SELECT count(*) FROM story_ask")
    let acted = empty.driver.takeReplies(ring, now: at(50 + minute))
    let added = empty.beatRows - beats
    check("P4 an empty reply plans its slot with the local director", acted == 1 && added >= 1 && count("SELECT count(*) FROM story_beat WHERE author = 'haiku' AND short = 'A wave.'") == "0")
    check("P4 it asks nothing again and counts no other try: the ask stays answered",
          count("SELECT state || ' ' || tries FROM story_ask WHERE id = '\(askID)'") == "answered 1" && count("SELECT count(*) FROM story_ask") == asks)
    check("P4 the same reply again plans nothing", empty.driver.takeReplies(ring, now: at(50 + 2 * minute)) == 0 && empty.beatRows - beats == added)
    empty.finish()

    // P5: after New world the driver carries nothing over: an old trigger makes no event ask, and the connector counts go in at once
    let fresh = Rig(start: at(64), catchesUp: false)   // a Thursday 10:00, in hours, before the first slot
    let friend = LiveRecord(["v": 1, "at": at(64).timeIntervalSince1970 * 1000, "frame": 0])!
    fresh.sim.ingest(.live(["tok": friend, "tok2": friend]))   // people together: a trigger, waiting out its quiet time
    func freshCount(_ sql: String) -> String { fresh.world.withStory { (try? $0.store.scalar(sql)) ?? nil } ?? "?" }
    try? fresh.world.withStory { try $0.store.execute("INSERT INTO raw_day(day, plugin, kind, e1, count, sum) VALUES (?, 'slack', 'message', '', 6, 0)", [.text(dateKey(of: at(64), calendar: calendar))]) }
    var cleared = false
    if case .done = fresh.world.newWorld() { cleared = fresh.world.attachCanon(to: fresh.sim) }
    fresh.driver.newWorld()
    fresh.clock.now = at(64 + 12 * minute)
    fresh.driver.tick(now: at(64 + 12 * minute))
    check("P5 a trigger from before New world makes no event ask or plan after it", cleared && freshCount("SELECT count(*) FROM story_ask") == "0")
    check("P5 the connector counts reach the new world at the next tick, not up to an hour later", freshCount("SELECT count(*) FROM current WHERE kind = 'chatter'") == "1")
    fresh.finish()
    return ok
}

// MARK: Main

// 2026-06-01 (a Monday) 08:00 UTC: the 8 to 17 window's slots fall at 11:00 and 14:00.
let defaultStart = Date(timeIntervalSince1970: 1_780_300_800)
out("pipeline phase=\(phase) scenario=\(scenario) model=\(model) days=\(days) seed=\(seed)")
let startDate: Date? = startArg.map { Date(timeIntervalSince1970: $0) } ?? (model == "real" ? Date() : (phase == "take" ? nil : defaultStart))
if phase == "catchup" {
    let ok = catchUpPhase(from: defaultStart.addingTimeInterval(10 * 3600))
    cleanUp()
    exit(ok ? 0 : 1)
}
let rig = Rig(start: startDate)
switch phase {
case "ask":
    rig.askPhase(until: rig.clock.now.addingTimeInterval(86_400))
case "take":
    if model == "stub" && !rig.pendingAsks().isEmpty { rig.modAnswers() } else { rig.takePhase() }   // the stub's mod answers the written ask first
    rig.dump()
default:
    let first = rig.clock.now
    for d in 0..<days {
        let dayStart = first.addingTimeInterval(Double(d) * 86_400)
        if d > 0 { rig.runUntil(dayStart) }
        out("== day \(dateKey(of: rig.clock.now, calendar: calendar))")
        rig.driver.noteActivity(live: rig.live, now: rig.clock.now)
        rig.driver.tick()
        rig.flushTrace()
        rig.modAnswers()
        rig.runUntil(dayStart.addingTimeInterval(86_399))
    }
    rig.dump()
}
rig.finish()
cleanUp()
