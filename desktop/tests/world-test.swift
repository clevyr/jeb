// Checks the world store (desktop/src/World/WorldStore.swift + WorldSchema.swift), compiled standalone with Foundation and SQLite3 only.
// run-world-test.sh passes: argv[1] a work directory (each case gets its own fixture home under it), argv[2] where to write the golden rows.
// Cases are numbered after the chunk 2d design; later steps add theirs (2-5 import, 6b-6c, 11 backups, ...). The clock is fixed, so every
// row is deterministic; no temp path or pid reaches the golden.

import Foundation
import SQLite3
import Compression

var failures = 0
func check(_ name: String, _ got: String?, _ want: String?) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got ?? "nil"), want \(want ?? "nil")"); failures += 1 }
}
func yes(_ name: String, _ condition: Bool) { check(name, condition ? "yes" : "no", "yes") }

let args = CommandLine.arguments
// Crash child (case 5): opens the store with a source that dies mid-transaction, after inserting a row.
if args.count >= 3 && args[1] == "--crash-child" {
    let src = ImportSource(name: "crash.json", fileName: "crash.json", policy: .moveAside) { db, _, _ in
        try db.exec("INSERT INTO chronicle_day(day, kind, e1, n) VALUES ('2026-01-01', 'crash.row', 'x', 1)")
        exit(1)
    }
    _ = WorldStore(home: args[2], now: { Date(timeIntervalSince1970: 1_780_000_000) }, sources: [src]).open()
    exit(0)   // not reached
}
guard args.count >= 3 else { print("usage: world-test <work dir> <produced.txt>"); exit(2) }
let workDir = args[1], producedPath = args[2]
let fm = FileManager.default
var golden = ""
func g(_ label: String, _ body: String) { golden += "== \(label)\n\(body)\n" }

let fixedNow = Date(timeIntervalSince1970: 1_780_000_000)
let clock: () -> Date = { fixedNow }
var caseCounter = 0
func freshHome() -> String {
    caseCounter += 1
    let p = "\(workDir)/home\(caseCounter)"
    try? fm.createDirectory(atPath: p, withIntermediateDirectories: true)
    return p
}
func mode(_ p: String) -> String {
    let m = ((try? fm.attributesOfItem(atPath: p)[.posixPermissions]) as? NSNumber)?.intValue ?? -1
    return String(m, radix: 8)
}
func describe(_ o: WorldOpenOutcome) -> String {
    switch o {
    case .ready: return "ready"
    case .sqliteTooOld(let v): return "sqliteTooOld(\(v >= 3_037_000 ? "?" : "old"))"
    case .badHome: return "badHome"
    case .oldHome: return "oldHome"
    case .busy: return "busy"
    case .cannotOpen: return "cannotOpen"
    case .tooNew(let f): return "tooNew(\(f))"
    case .migrationFailed(let v, let m): return "migrationFailed(\(v), \(m))"
    }
}
func fails(_ store: WorldStore, _ sql: String, _ args: [SQLValue] = []) -> String? {
    do { try store.execute(sql, args); return nil } catch { return (error as? WorldError)?.message ?? "\(error)" }
}

// MARK: 1 fresh
do {
    let home = freshHome()
    let s = WorldStore(home: home, now: clock)
    check("1 fresh open", describe(s.open()), "ready")
    check("1 user_version", try? s.scalar("PRAGMA user_version"), "1")
    let tables = ((try? s.rows("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")) ?? []).compactMap { $0[0] }
    check("1 tables", tables.joined(separator: ","), WorldSchema.tableNames.sorted().joined(separator: ","))
    check("1 table count", String(tables.count), "8")
    check("1 migration_log", (try? s.rows("SELECT version, at FROM migration_log"))?.map { ($0[0] ?? "") + "@" + ($0[1] ?? "") }.joined(separator: ";"), "1@1780000000")
    check("1 world.db mode", mode(home + "/world.db"), "600")
    check("1 world.lock mode", mode(home + "/world.lock"), "600")
    check("1 journal_mode", try? s.scalar("PRAGMA journal_mode"), "wal")
    check("1 foreign_keys", try? s.scalar("PRAGMA foreign_keys"), "1")
    check("1 quick_check", s.quickCheckResult, "ok")
    g("1 fresh", "tables=\(tables.joined(separator: ","))\nuser_version=1\nmigration_log=1@1780000000\nmode=\(mode(home + "/world.db"))\njournal=wal")
    s.close()
    check("1 closed", s.isOpen ? "open" : "closed", "closed")
}

// MARK: 6a reopen runs no migration
do {
    let home = freshHome()
    let a = WorldStore(home: home, now: clock)
    _ = a.open(); a.close()
    let b = WorldStore(home: home, now: { Date(timeIntervalSince1970: 1_790_000_000) })
    check("6a reopen", describe(b.open()), "ready")
    check("6a migration_log still one row", try? b.scalar("SELECT count(*) FROM migration_log"), "1")
    check("6a log time unchanged", try? b.scalar("SELECT at FROM migration_log WHERE version = 1"), "1780000000")
    g("6a reopen", "migration_log rows=1 at=1780000000")
    b.close()
}

// MARK: 7 io rollback
do {
    let home = freshHome()
    let failing = [WorldMigration(version: 1) { db, ctx in
        try WorldSchema.migration1(db, ctx)
        throw WorldError(message: "injected failure after the schema")
    }]
    let s = WorldStore(home: home, now: clock, migrations: failing)
    let outcome = s.open()
    check("7 outcome", describe(outcome), "migrationFailed(1, injected failure after the schema)")
    check("7 store closed after failure", s.isOpen ? "open" : "closed", "closed")
    // look at the file with a fresh store whose migration list is empty: nothing may have been created
    let probe = WorldStore(home: home, now: clock, migrations: [])
    check("7 probe open", describe(probe.open()), "ready")
    check("7 user_version unchanged", try? probe.scalar("PRAGMA user_version"), "0")
    check("7 no tables", try? probe.scalar("SELECT count(*) FROM sqlite_master WHERE type = 'table'"), "0")
    probe.close()
    let again = WorldStore(home: home, now: clock)
    check("7 later normal open", describe(again.open()), "ready")
    check("7 later user_version", try? again.scalar("PRAGMA user_version"), "1")
    g("7 rollback", "outcome=\(describe(outcome))\nuser_version after failure=0\ntables after failure=0\nlater open=ready")
    again.close()
}

// MARK: 8 tooNew
do {
    let home = freshHome()
    let prep = WorldStore(home: home, now: clock, migrations: [])
    _ = prep.open()
    try? prep.execute("PRAGMA user_version = 99")
    prep.close()
    let s = WorldStore(home: home, now: clock)
    check("8 outcome", describe(s.open()), "tooNew(99)")
    check("8 stays open", s.isOpen ? "open" : "closed", "open")
    check("8 not writable", s.isWritable ? "writable" : "read-only", "read-only")
    check("8 user_version unchanged", try? s.scalar("PRAGMA user_version"), "99")
    check("8 no tables made", try? s.scalar("SELECT count(*) FROM sqlite_master WHERE type = 'table'"), "0")
    check("8 write rejected", fails(s, "CREATE TABLE x(a INTEGER) STRICT"), "world store is read-only")
    check("8 transaction rejected", (try? s.transaction { _ in 1 }) == nil ? "rejected" : "ran", "rejected")
    // even raw SQL on the connection cannot write
    check("8 raw write refused by query_only", (try? s.rows("CREATE TABLE y(a INTEGER) STRICT")) == nil ? "refused" : "ok", "refused")
    g("8 tooNew", "outcome=tooNew(99)\nuser_version=99\nwrites=rejected")
    s.close()
}

// MARK: 9 busy
do {
    let home = freshHome()
    let first = WorldStore(home: home, now: clock)
    _ = first.open()
    let second = WorldStore(home: home, now: clock)
    check("9 second while first open", describe(second.open()), "busy")
    check("9 second holds nothing", second.isOpen ? "open" : "closed", "closed")
    first.close()
    check("9 after first close", describe(second.open()), "ready")
    g("9 busy", "while open=busy\nafter close=ready")
    second.close()
}

// MARK: 10 badHome
do {
    let rel = WorldStore(home: "relative/path", now: clock)
    check("10 relative", describe(rel.open()), "badHome")
    let old = workDir + "/home-old/.claude/jeb-desktop"
    try? fm.createDirectory(atPath: old, withIntermediateDirectories: true)
    let s = WorldStore(home: old, now: clock)
    check("10 old home", describe(s.open()), "oldHome")
    let slash = WorldStore(home: old + "/", now: clock)
    check("10 old home trailing slash", describe(slash.open()), "oldHome")
    check("10 old home left untouched", fm.fileExists(atPath: old + "/world.db") ? "created" : "untouched", "untouched")
    g("10 badHome", "relative=badHome\nold home=oldHome")
}

// MARK: 12 character is written once
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    try? s.execute("INSERT INTO townsfolk(id, character, first_seen, last_seen) VALUES (?, ?, ?, ?)", [.text("f1"), .text("miller"), .int(100), .int(100)])
    let err = fails(s, "UPDATE townsfolk SET character = ? WHERE id = ?", [.text("baker"), .text("f1")])
    check("12 character update refused", err, "character is written once")
    check("12 character kept", try? s.scalar("SELECT character FROM townsfolk WHERE id = 'f1'"), "miller")
    check("12 same character allowed", fails(s, "UPDATE townsfolk SET character = ? WHERE id = ?", [.text("miller"), .text("f1")]), nil)
    check("12 last_seen update ok", fails(s, "UPDATE townsfolk SET last_seen = ? WHERE id = ?", [.int(200), .text("f1")]), nil)
    check("12 last_seen kept", try? s.scalar("SELECT last_seen FROM townsfolk WHERE id = 'f1'"), "200")
    g("12 character once", "update character=\(err ?? "nil")\nlast_seen update=ok")
    s.close()
}

// MARK: 13 local name
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    try? s.execute("INSERT INTO townsfolk(id, character, first_seen, last_seen) VALUES (?, ?, ?, ?)", [.text("f1"), .text("miller"), .int(1), .int(1)])
    func put(_ name: String) -> String? { fails(s, "INSERT OR REPLACE INTO local_name(folk_id, name) VALUES (?, ?)", [.text("f1"), .text(name)]) }
    yes("13 empty rejected", put("") != nil)
    yes("13 33 chars rejected", put(String(repeating: "a", count: 33)) != nil)
    check("13 32 chars ok", put(String(repeating: "a", count: 32)), nil)
    check("13 one row", try? s.scalar("SELECT count(*) FROM local_name"), "1")
    yes("13 unknown folk rejected by FK", fails(s, "INSERT INTO local_name(folk_id, name) VALUES ('ghost', 'x')") != nil)
    check("13 raw delete of the folk", fails(s, "DELETE FROM townsfolk WHERE id = 'f1'"), nil)
    check("13 cascade removed the name", try? s.scalar("SELECT count(*) FROM local_name"), "0")
    g("13 local name", "empty=rejected\n33=rejected\n32=ok\ncascade=yes")
    s.close()
}

// MARK: 14 STRICT
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    let err = fails(s, "INSERT INTO raw_fact(plugin, kind, at) VALUES (?, ?, ?)", [.text("p"), .text("k"), .text("abc")])
    yes("14 TEXT into INTEGER column rejected", err != nil)
    check("14 good row ok", fails(s, "INSERT INTO raw_fact(plugin, kind, at) VALUES (?, ?, ?)", [.text("p"), .text("k"), .int(5)]), nil)
    g("14 strict", "text into at=rejected\nint into at=ok")
    s.close()
}

// MARK: import helpers
func write(_ path: String, _ text: String) { fm.createFile(atPath: path, contents: Data(text.utf8)) }
func fixtureSource(_ name: String, _ policy: ImportPolicy, rows: Int = 1) -> ImportSource {
    ImportSource(name: name, fileName: name, policy: policy) { db, data, _ in
        guard String(data: data, encoding: .utf8) == "good" else { throw ImportParseError(reason: "bad fixture") }
        for i in 0..<rows { try db.exec("INSERT INTO chronicle_day(day, kind, e1, n) VALUES ('2026-01-01', ?, ?, ?)", [.text("fixture"), .text("\(name)-\(i)"), .int(Int64(i))]) }
        return rows
    }
}
func importLog(_ s: WorldStore) -> String {
    ((try? s.rows("SELECT source, outcome, rows, at, moved FROM import_log ORDER BY source")) ?? []).map { $0.map { $0 ?? "nil" }.joined(separator: "|") }.joined(separator: ";")
}
func chronicle(_ s: WorldStore) -> String {
    ((try? s.rows("SELECT day, kind, e1, n FROM chronicle_day ORDER BY day, kind, e1")) ?? []).map { $0.map { $0 ?? "nil" }.joined(separator: "|") }.joined(separator: ";")
}
let storyBody = "{\"d\":\"2026-05-27\",\"id\":\"pie\",\"step\":7}\n"

// MARK: 2 mirror
do {
    let home = freshHome()
    write(home + "/story.json", storyBody)
    let s = WorldStore(home: home, now: clock)
    check("2 open", describe(s.open()), "ready")
    check("2 chronicle", chronicle(s), "2026-05-27|story.thread|pie|7")
    check("2 import_log", importLog(s), "story.json|imported|1|1780000000|0")
    check("2 story.json untouched", try? String(contentsOfFile: home + "/story.json", encoding: .utf8), storyBody)
    yes("2 nothing moved", !fm.fileExists(atPath: home + "/migrated"))
    g("2 mirror", "chronicle=\(chronicle(s))\nimport_log=\(importLog(s))\nstory.json in place=yes\nmigrated dir=no")
    s.close()
}

// MARK: 3 moveAside
do {
    let home = freshHome()
    write(home + "/a.json", "good")
    write(home + "/b.json", "good")
    try? fm.createDirectory(atPath: home + "/migrated", withIntermediateDirectories: true)
    write(home + "/migrated/b.json", "older copy")
    let s = WorldStore(home: home, now: clock, sources: [fixtureSource("a.json", .moveAside, rows: 2), fixtureSource("b.json", .moveAside)])
    check("3 open", describe(s.open()), "ready")
    check("3 import_log", importLog(s), "a.json|imported|2|1780000000|1;b.json|imported|1|1780000000|1")
    yes("3 a moved", fm.fileExists(atPath: home + "/migrated/a.json") && !fm.fileExists(atPath: home + "/a.json"))
    yes("3 b moved", !fm.fileExists(atPath: home + "/b.json"))
    check("3 existing target kept", try? String(contentsOfFile: home + "/migrated/b.json", encoding: .utf8), "older copy")
    check("3 suffixed copy", try? String(contentsOfFile: home + "/migrated/b.json.1", encoding: .utf8), "good")
    g("3 moveAside", "import_log=\(importLog(s))\nmigrated=a.json,b.json,b.json.1\nb.json kept=older copy")
    s.close()
}

// MARK: 4 malformed and missing
do {
    let home = freshHome()
    write(home + "/story.json", "{ not json")
    write(home + "/good.json", "good")
    var lines: [String] = []
    let s = WorldStore(home: home, now: clock, sources: WorldImport.sources + [fixtureSource("good.json", .mirror), fixtureSource("gone.json", .mirror)], log: { lines.append($0) })
    check("4 open", describe(s.open()), "ready")
    check("4 user_version", try? s.scalar("PRAGMA user_version"), "1")
    check("4 import_log", importLog(s), "gone.json|missing|0|1780000000|0;good.json|imported|1|1780000000|0;story.json|skipped|0|1780000000|0")
    check("4 log line", lines.joined(separator: ";"), "skipped story.json: not the expected story shape")
    check("4 only the good rows", chronicle(s), "2026-01-01|fixture|good.json-0|0")
    check("4 bad file left", try? String(contentsOfFile: home + "/story.json", encoding: .utf8), "{ not json")
    // out-of-range step is malformed too
    let home2 = freshHome()
    write(home2 + "/story.json", "{\"d\":\"2026-05-27\",\"id\":\"pie\",\"step\":91}")
    let s2 = WorldStore(home: home2, now: clock, log: { _ in })
    _ = s2.open()
    check("4 step 91 skipped", importLog(s2), "story.json|skipped|0|1780000000|0")
    // a story without a date-key day is malformed too
    let home3 = freshHome()
    write(home3 + "/story.json", "{\"d\":\"May 27\",\"id\":\"pie\",\"step\":7}")
    let s3 = WorldStore(home: home3, now: clock, log: { _ in })
    _ = s3.open()
    check("4 bad day skipped", importLog(s3), "story.json|skipped|0|1780000000|0")
    s3.close()
    g("4 malformed", "import_log=\(importLog(s))\nlog=\(lines.joined(separator: ";"))\nuser_version=1\nstep 91=\(importLog(s2))")
    s.close(); s2.close()
}

// MARK: 5 crash mid-import
do {
    let home = freshHome()
    write(home + "/crash.json", "good")
    let child = Process()
    child.executableURL = URL(fileURLWithPath: args[0])
    child.arguments = ["--crash-child", home]
    try? child.run(); child.waitUntilExit()
    check("5 child died nonzero", String(child.terminationStatus), "1")
    let probe = WorldStore(home: home, now: clock, migrations: [])
    check("5 probe open", describe(probe.open()), "ready")
    check("5 user_version", try? probe.scalar("PRAGMA user_version"), "0")
    check("5 no tables", try? probe.scalar("SELECT count(*) FROM sqlite_master WHERE type = 'table'"), "0")
    probe.close()
    yes("5 file not moved", fm.fileExists(atPath: home + "/crash.json") && !fm.fileExists(atPath: home + "/migrated"))
    let s = WorldStore(home: home, now: clock, sources: [fixtureSource("crash.json", .moveAside)])
    check("5 second open", describe(s.open()), "ready")
    check("5 imported once", chronicle(s), "2026-01-01|fixture|crash.json-0|0")
    check("5 import_log", importLog(s), "crash.json|imported|1|1780000000|1")
    yes("5 file moved", fm.fileExists(atPath: home + "/migrated/crash.json"))
    check("5 migrated mode (created by the importer)", mode(home + "/migrated"), "700")
    g("5 crash", "child exit=1\nuser_version after crash=0\ntables after crash=0\nfile moved after crash=no\nsecond open=\(importLog(s))\nrows=\(chronicle(s))\nmigrated mode=\(mode(home + "/migrated"))")
    s.close()
}

// MARK: 6 idempotent
do {
    let home = freshHome()
    write(home + "/story.json", storyBody)
    write(home + "/m.json", "good")
    let list = WorldImport.sources + [fixtureSource("m.json", .moveAside)]
    let a = WorldStore(home: home, now: clock, sources: list)
    _ = a.open()
    let rowsBefore = chronicle(a), logBefore = importLog(a)
    a.close()
    let b = WorldStore(home: home, now: { Date(timeIntervalSince1970: 1_790_000_000) }, sources: list)
    check("6 reopen", describe(b.open()), "ready")
    check("6 rows unchanged", chronicle(b), rowsBefore)
    check("6 import_log unchanged", importLog(b), logBefore)
    yes("6 nothing moved twice", fm.fileExists(atPath: home + "/migrated/m.json") && !fm.fileExists(atPath: home + "/migrated/m.json.1"))
    // a crash between COMMIT and the move: moved=0 by hand, the file back in place
    try? b.execute("UPDATE import_log SET moved = 0 WHERE source = 'm.json'")
    try? fm.moveItem(atPath: home + "/migrated/m.json", toPath: home + "/m.json")
    b.close()
    let c = WorldStore(home: home, now: clock, sources: list)
    check("6 third open", describe(c.open()), "ready")
    check("6 finished the move", importLog(c), "m.json|imported|1|1780000000|1;story.json|imported|1|1780000000|0")
    yes("6 file under migrated", fm.fileExists(atPath: home + "/migrated/m.json") && !fm.fileExists(atPath: home + "/m.json"))
    check("6 rows still once", chronicle(c), rowsBefore)
    g("6 idempotent", "rows=\(rowsBefore)\nimport_log after reopen=\(logBefore)\nafter half-done move=\(importLog(c))")
    c.close()
}

// MARK: backup helpers
let dayA = "20260528"   // the fixed clock 1780000000, in UTC
func clockAt(_ t: TimeInterval) -> () -> Date { { Date(timeIntervalSince1970: t) } }
func addFolk(_ s: WorldStore, _ id: String) {
    try? s.execute("INSERT INTO townsfolk(id, character, first_seen, last_seen) VALUES (?, ?, ?, ?)", [.text(id), .text("miller"), .int(1), .int(1)])
}
func folk(_ s: WorldStore) -> String { ((try? s.rows("SELECT id FROM townsfolk ORDER BY id")) ?? []).compactMap { $0[0] }.joined(separator: ",") }
func backupNames(_ home: String) -> String {
    (((try? fm.contentsOfDirectory(atPath: home + "/backups")) ?? []).filter { $0.hasSuffix(".lzma") }).sorted().joined(separator: ",")
}
func corruptNames(_ home: String) -> String {
    (((try? fm.contentsOfDirectory(atPath: home)) ?? []).filter { $0.hasPrefix("world.db.corrupt-") }).sorted().joined(separator: ",")
}
func garbage(_ path: String) { fm.createFile(atPath: path, contents: Data("this is not a database, just garbage bytes ......".utf8)) }
func describe(_ r: WorldBackupResult) -> String {
    switch r { case .done(let f): return "done(\(f))"; case .failed: return "failed" }
}
func describe(_ r: WorldRecovery) -> String {
    switch r { case .none: return "none"; case .restored(let d): return "restored(\(d))"; case .fresh: return "fresh" }
}
/// Opens a store on `home`, takes one backup at time `t`, closes it.
func backedUp(_ home: String, at t: TimeInterval, folk id: String) -> WorldBackupResult {
    let s = WorldStore(home: home, now: clockAt(t))
    _ = s.open()
    addFolk(s, id)
    let r = s.backup()
    s.close()
    return r
}

// MARK: 16a orphaned temp files are swept
do {
    let home = freshHome()
    let s = WorldStore(home: home, now: clock)
    _ = s.open()
    addFolk(s, "f1")
    let dir = home + "/backups"
    try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    write(dir + "/world-20200101.db.tmp", "x")
    write(dir + "/world-20200101.db.lzma.tmp", "x")
    write(dir + "/world-20200102.db.lzma", "keep")
    check("16a backup", describe(s.backup()), "done(world-\(dayA).db.lzma)")
    check("16a old temp files are gone, real backups stay", ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted().joined(separator: ","),
          "world-20200102.db.lzma,world-\(dayA).db.lzma")
    s.close()
}

// MARK: 16 backup round trip
do {
    let home = freshHome()
    let s = WorldStore(home: home, now: clock)
    _ = s.open()
    addFolk(s, "f1")
    let r = s.backup()
    check("16 result", describe(r), "done(world-\(dayA).db.lzma)")
    let file = "\(home)/backups/world-\(dayA).db.lzma"
    yes("16 file exists", fm.fileExists(atPath: file))
    check("16 file mode", mode(file), "600")
    check("16 backups dir mode", mode(home + "/backups"), "700")
    check("16 only the backup remains", ((try? fm.contentsOfDirectory(atPath: home + "/backups")) ?? []).sorted().joined(separator: ","), "world-\(dayA).db.lzma")
    // decompress it ourselves and look inside
    let raw = (try? (NSData(contentsOfFile: file) ?? NSData()).decompressed(using: .lzma) as Data) ?? Data()
    let probePath = home + "/probe.db"
    fm.createFile(atPath: probePath, contents: raw)
    var h: OpaquePointer?
    var ver = "?", rowsSeen = "?"
    if sqlite3_open_v2(probePath, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let h {
        var st: OpaquePointer?
        if sqlite3_prepare_v2(h, "PRAGMA user_version", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW { ver = String(sqlite3_column_int(st, 0)) }
        sqlite3_finalize(st)
        if sqlite3_prepare_v2(h, "SELECT id FROM townsfolk", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW { rowsSeen = String(cString: sqlite3_column_text(st, 0)) }
        sqlite3_finalize(st)
        sqlite3_close(h)
    }
    check("16 backup user_version", ver, "1")
    check("16 backup townsfolk row", rowsSeen, "f1")
    g("16 backup", "result=\(describe(r))\nmode=\(mode(file))\ndir mode=\(mode(home + "/backups"))\nbackup user_version=\(ver)\nbackup row=\(rowsSeen)")
    s.close()
}

// MARK: 17 keep two
do {
    let home = freshHome()
    _ = backedUp(home, at: 1_780_000_000, folk: "a")
    _ = backedUp(home, at: 1_780_000_000 + 86_400, folk: "b")
    _ = backedUp(home, at: 1_780_000_000 + 2 * 86_400, folk: "c")
    check("17 two newest remain", backupNames(home), "world-20260529.db.lzma,world-20260530.db.lzma")
    // a same-day backup replaces, it does not add
    _ = backedUp(home, at: 1_780_000_000 + 2 * 86_400 + 60, folk: "d")
    check("17 same day replaces", backupNames(home), "world-20260529.db.lzma,world-20260530.db.lzma")
    g("17 keep 2", "after three days=world-20260529.db.lzma,world-20260530.db.lzma\nsame day again=world-20260529.db.lzma,world-20260530.db.lzma")
}

// MARK: 18 restore newest
do {
    let home = freshHome()
    _ = backedUp(home, at: 1_780_000_000, folk: "old")                  // world-20260528: has "old"
    _ = backedUp(home, at: 1_780_000_000 + 86_400, folk: "new")         // world-20260529: has "old", "new"
    garbage(home + "/world.db")
    try? fm.removeItem(atPath: home + "/world.db-wal"); try? fm.removeItem(atPath: home + "/world.db-shm")
    var lines: [String] = []
    let s = WorldStore(home: home, now: clockAt(1_780_000_000 + 5 * 86_400), log: { lines.append($0) })
    check("18 open", describe(s.open()), "ready")
    check("18 lastRecovery", describe(s.lastRecovery), "restored(2026-05-29)")
    check("18 newest backup's rows", folk(s), "new,old")
    check("18 quick_check after", s.quickCheckResult, "ok")
    check("18 corrupt set", corruptNames(home), "world.db.corrupt-20260602-202640")
    check("18 corrupt name reported", s.lastCorruptName, "world.db.corrupt-20260602-202640")
    check("18 log line", lines.joined(separator: ";"), "Jeb's world was restored from the backup of 2026-05-29")
    check("18 world.db mode", mode(home + "/world.db"), "600")
    g("18 restore newest", "open=ready\nrecovery=restored(2026-05-29)\nrows=\(folk(s))\ncorrupt=\(corruptNames(home))\nlog=\(lines.joined(separator: ";"))")
    s.close()
}

// MARK: 19 fall back to older
do {
    let home = freshHome()
    _ = backedUp(home, at: 1_780_000_000, folk: "old")
    _ = backedUp(home, at: 1_780_000_000 + 86_400, folk: "new")
    garbage(home + "/backups/world-20260529.db.lzma")
    garbage(home + "/world.db")
    var lines: [String] = []
    let s = WorldStore(home: home, now: clockAt(1_780_000_000 + 5 * 86_400), log: { lines.append($0) })
    check("19 open", describe(s.open()), "ready")
    check("19 lastRecovery", describe(s.lastRecovery), "restored(2026-05-28)")
    check("19 older backup's rows", folk(s), "old")
    yes("19 damaged backup left on disk", fm.fileExists(atPath: home + "/backups/world-20260529.db.lzma"))
    check("19 log line", lines.joined(separator: ";"), "Jeb's world was restored from the backup of 2026-05-28")
    g("19 fall back", "recovery=\(describe(s.lastRecovery))\nrows=\(folk(s))\ndamaged backup kept=yes\nlog=\(lines.joined(separator: ";"))")
    s.close()
}

// MARK: 20 fresh
do {
    let home = freshHome()
    try? fm.createDirectory(atPath: home + "/backups", withIntermediateDirectories: true)
    garbage(home + "/backups/world-20260529.db.lzma")
    garbage(home + "/world.db")
    var lines: [String] = []
    let s = WorldStore(home: home, now: clock, log: { lines.append($0) })
    check("20 open", describe(s.open()), "ready")
    check("20 lastRecovery", describe(s.lastRecovery), "fresh")
    check("20 user_version", try? s.scalar("PRAGMA user_version"), "1")
    check("20 empty townsfolk", try? s.scalar("SELECT count(*) FROM townsfolk"), "0")
    check("20 log line", lines.joined(separator: ";"), "Jeb's world could not be restored, so it starts fresh")
    check("20 world.db mode", mode(home + "/world.db"), "600")
    g("20 fresh", "recovery=\(describe(s.lastRecovery))\nuser_version=1\ntownsfolk=0\nlog=\(lines.joined(separator: ";"))")
    s.close()
    // no backups folder at all
    let home2 = freshHome()
    garbage(home2 + "/world.db")
    let s2 = WorldStore(home: home2, now: clock, log: { _ in })
    check("20 no backups at all", describe(s2.open()) + "/" + describe(s2.lastRecovery), "ready/fresh")
    s2.close()
}

// MARK: 21 one corrupt set
do {
    let home = freshHome()
    garbage(home + "/world.db")
    let a = WorldStore(home: home, now: clockAt(1_780_000_000), log: { _ in })
    _ = a.open(); a.close()
    check("21 first corrupt set", corruptNames(home), "world.db.corrupt-20260528-202640")
    garbage(home + "/world.db")
    try? fm.removeItem(atPath: home + "/world.db-wal"); try? fm.removeItem(atPath: home + "/world.db-shm")
    let b = WorldStore(home: home, now: clockAt(1_780_000_000 + 3600), log: { _ in })
    check("21 second open", describe(b.open()), "ready")
    check("21 only the newest remains", corruptNames(home), "world.db.corrupt-20260528-212640")
    g("21 one corrupt set", "after two corruptions=\(corruptNames(home))")
    b.close()
}

// MARK: 22 backup on a tooNew store
do {
    let home = freshHome()
    let prep = WorldStore(home: home, now: clock, migrations: [])
    _ = prep.open()
    try? prep.execute("PRAGMA user_version = 99")
    prep.close()
    let s = WorldStore(home: home, now: clock)
    check("22 outcome", describe(s.open()), "tooNew(99)")
    check("22 backup rejected", describe(s.backup()), "failed")
    yes("22 no backups dir", !fm.fileExists(atPath: home + "/backups"))
    let closed = WorldStore(home: freshHome(), now: clock)
    check("22 backup on a closed store", describe(closed.backup()), "failed")
    g("22 tooNew backup", "backup=failed\nbackups dir=no")
    s.close()
}

// MARK: 23 not corruption
do {
    let home = freshHome()
    let seed = WorldStore(home: home, now: clock)
    _ = seed.open()
    addFolk(seed, "keep")
    _ = seed.backup()
    seed.close()
    fm.createFile(atPath: home + "/world.db.corrupt-20200101-000000", contents: Data("older set".utf8))
    let before = fm.contents(atPath: home + "/world.db")
    chmod(home + "/world.db", 0o000)            // unreadable, but a perfectly good database: an environmental failure, not corruption
    let s = WorldStore(home: home, now: clockAt(1_780_000_000 + 86_400), log: { _ in })
    check("23 outcome", describe(s.open()), "cannotOpen")
    check("23 lastRecovery", describe(s.lastRecovery), "none")
    chmod(home + "/world.db", 0o600)
    yes("23 world.db byte-identical", fm.contents(atPath: home + "/world.db") == before)
    check("23 older corrupt set kept, none made", corruptNames(home), "world.db.corrupt-20200101-000000")
    let again = WorldStore(home: home, now: clock)
    check("23 opens fine once readable", describe(again.open()) + "/" + folk(again), "ready/keep")
    g("23 not corruption", "outcome=cannotOpen\nrecovery=none\nworld.db identical=yes\ncorrupt sets=world.db.corrupt-20200101-000000")
    again.close()
}

// MARK: 24 cannot move aside
do {
    let home = freshHome()
    let seed = WorldStore(home: home, now: clock)
    _ = seed.open(); seed.close()
    garbage(home + "/world.db")
    try? fm.removeItem(atPath: home + "/world.db-wal"); try? fm.removeItem(atPath: home + "/world.db-shm")
    fm.createFile(atPath: home + "/world.db.corrupt-20200101-000000", contents: Data("older set".utf8))
    let before = fm.contents(atPath: home + "/world.db")
    chmod(home, 0o500)                           // the folder cannot be changed, so the rename fails
    let s = WorldStore(home: home, now: clockAt(1_780_000_000 + 86_400), log: { _ in })
    check("24 outcome", describe(s.open()), "cannotOpen")
    check("24 lastRecovery", describe(s.lastRecovery), "none")
    chmod(home, 0o700)
    yes("24 damaged file left in place", fm.contents(atPath: home + "/world.db") == before)
    check("24 older set not pruned", corruptNames(home), "world.db.corrupt-20200101-000000")
    g("24 cannot move aside", "outcome=cannotOpen\ndamaged file kept=yes\ncorrupt sets=world.db.corrupt-20200101-000000")
}

// MARK: World API helpers
func fact(_ kind: String, at: TimeInterval, e1: String? = nil, e2: String? = nil, n: Int? = nil) -> RawFact {
    RawFact(plugin: "sim", kind: kind, at: Date(timeIntervalSince1970: at), e1: e1, e2: e2, n: n)
}
func table(_ w: World, _ sql: String) -> String {
    ((try? w.store.rows(sql)) ?? []).map { $0.map { $0 ?? "nil" }.joined(separator: "|") }.joined(separator: ";")
}
func statusBytes(_ home: String) -> String? { fm.contents(atPath: home + "/world-status.json").flatMap { String(data: $0, encoding: .utf8) } }
let day = 86_400.0

// MARK: 11 thinning
do {
    let w = World(home: freshHome(), now: clock)
    check("11 open", describe(w.open()), "ready")
    w.record(fact("presence", at: 1_780_000_000 - 40 * day, e1: "away", n: 2))
    w.record(fact("presence", at: 1_780_000_000 - 40 * day + 60, e1: "away", n: 3))
    w.record(fact("presence", at: 1_780_000_000 - day, e1: "away", n: 1))
    w.flush()
    let old400 = WorldBackupFiles.utc(Date(timeIntervalSince1970: 1_780_000_000 - 400 * day), "yyyy-MM-dd")
    try? w.store.execute("INSERT INTO raw_day(day, plugin, kind, e1, count, sum) VALUES (?, 'sim', 'inbox', '', 4, 9)", [.text(old400)])
    try? w.store.execute("INSERT INTO chronicle_day(day, kind, e1, n) VALUES ('2025-01-01', 'story.thread', 'pie', 3)")
    w.thin(now: fixedNow)
    let raw = table(w, "SELECT plugin, kind, e1, n FROM raw_fact ORDER BY at")
    let rawDay = table(w, "SELECT day, plugin, kind, e1, count, sum FROM raw_day ORDER BY day")
    let chron = table(w, "SELECT day, kind, e1, n FROM chronicle_day ORDER BY day, kind")
    check("11 recent fact stays raw", raw, "sim|presence|away|1")
    check("11 old facts folded", rawDay, "2026-04-18|sim|presence|away|2|5")
    check("11 old raw_day became chronicle", chron, "2025-01-01|story.thread|pie|3;\(old400)|sim.inbox||4")
    w.thin(now: fixedNow)
    check("11 thin again changes nothing", table(w, "SELECT plugin, kind, e1, n FROM raw_fact ORDER BY at") + "/" + table(w, "SELECT day, plugin, kind, e1, count, sum FROM raw_day ORDER BY day") + "/" + table(w, "SELECT day, kind, e1, n FROM chronicle_day ORDER BY day, kind"), raw + "/" + rawDay + "/" + chron)
    // a second fold into the same day adds to it
    w.record(fact("presence", at: 1_780_000_000 - 40 * day + 120, e1: "away", n: 10))
    w.flush(); w.thin(now: fixedNow)
    check("11 later fold adds", table(w, "SELECT count, sum FROM raw_day"), "3|15")
    g("11 thinning", "raw_fact=\(raw)\nraw_day=\(rawDay)\nchronicle_day=\(chron.replacingOccurrences(of: old400, with: "<now-400d>"))\nthin again=unchanged\nlater fold=3|15")
    w.close()
}

// MARK: 15 status file
do {
    // a: fresh ready open with a story.json import
    let homeA = freshHome()
    write(homeA + "/story.json", storyBody)
    let a = World(home: homeA, now: clock)
    check("15a open", describe(a.open()), "ready")
    let bytesA = statusBytes(homeA) ?? "none"
    check("15a mode", mode(homeA + "/world-status.json"), "600")
    yes("15a no temp file left", !fm.fileExists(atPath: homeA + "/world-status.json.tmp"))
    // b: after a backup
    check("15b backup", describe(a.backup()), "done(world-\(dayA).db.lzma)")
    let bytesB = statusBytes(homeA) ?? "none"
    check("15b mode", mode(homeA + "/world-status.json"), "600")
    a.close()
    // c: tooNew
    let homeC = freshHome()
    let prep = WorldStore(home: homeC, now: clock, migrations: [])
    _ = prep.open(); try? prep.execute("PRAGMA user_version = 99"); prep.close()
    let c = World(home: homeC, now: clock)
    check("15c open", describe(c.open()), "tooNew(99)")
    let bytesC = statusBytes(homeC) ?? "none"
    check("15c mode", mode(homeC + "/world-status.json"), "600")
    c.close()
    // d: restored from a backup
    let homeD = freshHome()
    _ = backedUp(homeD, at: 1_780_000_000, folk: "old")
    garbage(homeD + "/world.db")
    try? fm.removeItem(atPath: homeD + "/world.db-wal"); try? fm.removeItem(atPath: homeD + "/world.db-shm")
    let d = World(home: homeD, now: clockAt(1_780_000_000 + 2 * day), log: { _ in })
    check("15d open", describe(d.open()), "ready")
    let bytesD = statusBytes(homeD) ?? "none"
    d.close()
    // busy: another owner holds the lock, so no file is written
    let homeE = freshHome()
    let owner = WorldStore(home: homeE, now: clock)
    _ = owner.open()
    let e = World(home: homeE, now: clock)
    check("15e open", describe(e.open()), "busy")
    yes("15e no status file", !fm.fileExists(atPath: homeE + "/world-status.json"))
    owner.close()
    // a relative home writes nothing either
    check("15f badHome", describe(World(home: "relative/path", now: clock).open()), "badHome")
    yes("15f nothing written", !fm.fileExists(atPath: "relative/path/world-status.json"))
    g("15a status ready", bytesA)
    g("15b status after backup", bytesB)
    g("15c status tooNew", bytesC)
    g("15d status restored", bytesD)
    g("15e status busy", "no file")
}

// MARK: 25 record and jobs
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    w.record(fact("presence", at: 1_780_000_000, e1: "away", n: 1))
    w.record(fact("inbox", at: 1_780_000_001, e1: nil, e2: "mention", n: nil))
    w.record(fact("status", at: 1_780_000_002, e1: "ok"))
    w.flush()
    check("25 raw_fact rows", table(w, "SELECT plugin, kind, at, e1, e2, n FROM raw_fact ORDER BY id"),
          "sim|presence|1780000000|away|nil|1;sim|inbox|1780000001|nil|mention|nil;sim|status|1780000002|ok|nil|nil")
    check("25 load before save", String(describing: w.load(plugin: "sim", job: "presence")), "nil")
    let rec = JobRecord(lastRun: Date(timeIntervalSince1970: 1_780_000_000), lastOutcome: .timedOut, crashes: 2, parked: true, version: "1.2.3")
    w.save(plugin: "sim", job: "presence", rec)
    yes("25 round trip", w.load(plugin: "sim", job: "presence") == rec)
    let rec2 = JobRecord(lastRun: nil, lastOutcome: nil, crashes: 0, parked: false, version: nil)
    w.save(plugin: "sim", job: "presence", rec2)
    yes("25 save replaces", w.load(plugin: "sim", job: "presence") == rec2)
    w.save(plugin: "sim", job: "other", rec)
    w.save(plugin: "zed", job: "x", rec)
    w.save(plugin: "aaa", job: "x", rec2)
    w.flush()
    check("25 version and parked round trip", "\(w.load(plugin: "zed", job: "x")?.version ?? "nil")/\(w.load(plugin: "zed", job: "x")?.parked == true)", "1.2.3/true")
    check("25 status lists parked plugins sorted, once each", (statusBytes(w.home) ?? "").contains("\"parkedJobs\":[\"sim\",\"zed\"]") ? "yes" : (statusBytes(w.home) ?? "nil"), "yes")
    w.save(plugin: "sim", job: "other", rec2); w.save(plugin: "zed", job: "x", rec2); w.save(plugin: "sim", job: "presence", rec2)
    w.flush()
    yes("25 unparking clears the status key", (statusBytes(w.home) ?? "").contains("\"parkedJobs\":[]"))
    check("25 job rows", table(w, "SELECT count(*) FROM job_state"), "4")
    check("25 nothing rejected", String(w.rejectedWrites), "0")
    g("25 record and jobs", "raw_fact=\(table(w, "SELECT plugin, kind, at, e1, e2, n FROM raw_fact ORDER BY id"))\njob round trip=ok\nrejected=0")
    w.close()
    // a tooNew world takes no writes
    let homeT = freshHome()
    let prep = WorldStore(home: homeT, now: clock, migrations: [])
    _ = prep.open(); try? prep.execute("PRAGMA user_version = 99"); prep.close()
    let t = World(home: homeT, now: clock)
    check("25 tooNew open", describe(t.open()), "tooNew(99)")
    t.record(fact("presence", at: 1_780_000_000))
    t.save(plugin: "sim", job: "presence", rec)
    t.flush()
    check("25 tooNew rejected", String(t.rejectedWrites), "2")
    check("25 tooNew load", String(describing: t.load(plugin: "sim", job: "presence")), "nil")
    check("25 tooNew no tables", table(t, "SELECT count(*) FROM sqlite_master WHERE type = 'table'"), "0")
    g("25 tooNew", "rejected=2\ntables=0")
    t.close()
}

// MARK: 26 backupDue
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    check("26 no backups", String(w.backupDue(now: fixedNow)), "true")
    _ = w.backup()
    check("26 backup today", String(w.backupDue(now: fixedNow)), "false")
    check("26 six days on", String(w.backupDue(now: fixedNow.addingTimeInterval(6 * day))), "false")
    check("26 seven days on", String(w.backupDue(now: fixedNow.addingTimeInterval(7 * day))), "true")
    g("26 backupDue", "none=true\ntoday=false\n+6d=false\n+7d=true")
    w.close()
}

try? golden.write(toFile: producedPath, atomically: true, encoding: .utf8)
print(failures == 0 ? "world: all ok" : "world: \(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
