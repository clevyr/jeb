// The migration marker as jebctl reads it (migrationRunning), the watchdog's decision while one runs, the doctor's World
// lines for the "migrating" state, and the quit notice. Nothing is signalled and no process is asked except by kill(pid, 0).
import Foundation

func migrationTests(_ t: Tester) {
    let before = stateHome
    let home = t.scratch("migration") + "/Jeb"
    setHome(home)
    defer { setHome(before) }
    let now = Clock.now
    let marker = home + "/world-migrating"
    func put(pid: Int32, at: Double, from: Int = 1, to: Int = 2) {
        writeFile(marker, #"{"pid":\#(pid),"from":\#(from),"to":\#(to),"at":\#(Int(at))}"# + "\n")
    }
    let yes: (Int32) -> Bool = { _ in true }

    t.test("migrationRunning: no marker is nil") {
        try? FileManager.default.removeItem(atPath: marker)
        t.eq(migrationRunning(isDesktop: yes), nil)
    }
    t.test("migrationRunning: a dead pid is nil") {
        put(pid: 2_000_000_000, at: now - 5)
        t.eq(migrationRunning(isDesktop: yes), nil)
    }
    t.test("migrationRunning: a live pid that is not a JebDesktop is nil (the real process check)") {
        put(pid: getpid(), at: now - 5)
        t.eq(migrationRunning(), nil)
        t.check(!isJebDesktopPid(getpid()), "the test runner is not a JebDesktop")
    }
    t.test("isJebDesktopName: the release and dev builds count, nothing else") {
        t.check(isJebDesktopName("JebDesktop"), "release")
        t.check(isJebDesktopName("JebDesktop.dev"), "dev")
        t.check(!isJebDesktopName("JebDesktop.devx") && !isJebDesktopName("jebctl") && !isJebDesktopName("JebDesktop.tmp"), "others")
    }
    t.test("migrationRunning: an old marker is nil") {
        put(pid: getpid(), at: now - migrationMaxAge - 1)
        t.eq(migrationRunning(isDesktop: yes), nil)
    }
    t.test("migrationRunning: a live JebDesktop with a young marker is the migration") {
        put(pid: getpid(), at: now - 30, from: 1, to: 3)
        t.eq(migrationRunning(isDesktop: yes), Migration(pid: getpid(), from: 1, to: 3, at: now - 30))
    }
    t.test("migrationRunning: a damaged marker is nil") {
        writeFile(marker, "{not json")
        t.eq(migrationRunning(isDesktop: yes), nil)
        writeFile(marker, #"{"pid":"x","from":1,"to":2,"at":1}"#)
        t.eq(migrationRunning(isDesktop: yes), nil)
    }
    t.test("migrationRunning never opens the world lock or the database") {
        put(pid: getpid(), at: now - 5)
        _ = migrationRunning(isDesktop: yes)
        t.check(!FileManager.default.fileExists(atPath: home + "/world.lock"), "world.lock was created")
        t.check(!FileManager.default.fileExists(atPath: home + "/world.db"), "world.db was created")
    }
    t.test("beatFiles reads the migrating flag") {
        let pid = getpid()
        writeFile(home + "/heartbeat/\(pid)", #"{"pid": \#(pid), "stamp": "s", "waiting": false, "migrating": true, "t": 1}"#)
        t.eq(beatFiles()[pid]?.migrating, true)
        writeFile(home + "/heartbeat/\(pid)", #"{"pid": \#(pid), "stamp": "s", "waiting": false, "t": 1}"#)
        t.eq(beatFiles()[pid]?.migrating, false)
        try? FileManager.default.removeItem(atPath: home + "/heartbeat/\(pid)")
    }

    let exe = Watchdog.appExe
    let live = Migration(pid: 100, from: 1, to: 2, at: now - 20)
    let one = [Proc(pid: 100, start: now - 500, path: exe)]
    let two = one + [Proc(pid: 200, start: now - 50, path: exe)]
    let staleBeat: [Int32: (waiting: Bool, age: Double)] = [100: (waiting: false, age: 40)]
    t.test("watchdog decide: a live migration skips a stale heartbeat, two instances and a start") {
        t.eq(Watchdog.decide(running: one, beats: staleBeat, migration: live, quitMarker: false), .skipMigration)
        t.eq(Watchdog.decide(running: two, beats: [:], migration: live, quitMarker: false), .skipMigration)
        t.eq(Watchdog.decide(running: [], beats: [:], migration: live, quitMarker: false), .skipMigration)
    }
    t.test("watchdog decide: with no migration the actions are today's") {
        t.eq(Watchdog.decide(running: [], beats: [:], migration: nil, quitMarker: false), .startOne)
        t.eq(Watchdog.decide(running: [], beats: [:], migration: nil, quitMarker: true), .idle)
        t.eq(Watchdog.decide(running: two, beats: [:], migration: nil, quitMarker: false), .retire([200], keeping: 100))
        t.eq(Watchdog.decide(running: two, beats: [200: (waiting: true, age: 3)], migration: nil, quitMarker: false), .handoff)
        t.eq(Watchdog.decide(running: one, beats: staleBeat, migration: nil, quitMarker: false), .checkHeartbeat)
    }

    func status(_ state: String) -> Data { Data(#"{"v":1,"state":"\#(state)","schema":2,"found":1,"check":"none","recovery":"none","skipped":[],"parkedJobs":[]}"#.utf8) }
    t.test("doctor worldLines: migrating with a live migration is an information line, not a problem") {
        let w = worldLines(status("migrating"), migration: live)
        t.eq(w?.problems, 0)
        t.eq(w?.steps.count, 0)
        t.eq(w?.lines.count, 1)
        t.check(w?.lines.first?.contains("World: upgrading data from schema 1 to 2 (since ") ?? false, "line was \(String(describing: w?.lines))")
    }
    t.test("doctor worldLines: migrating with no live migration is a FIX that restarts Jeb") {
        let w = worldLines(status("migrating"), migration: nil)
        t.eq(w?.problems, 1)
        t.eq(w?.lines, ["  FIX   World: a data upgrade stopped part-way; restart Jeb"])
        t.eq(w?.steps.map { $0.id }, [.restartAll])
    }
    t.test("quit notice") {
        t.eq(migrationQuitNotice, "Jeb is upgrading its data and will quit when it finishes")
    }
}
