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
// Migrate child (M-crash): a migration that signals through a file, then never finishes; the parent kills it.
if args.count >= 4 && args[1] == "--migrate-child" {
    let sync = args[3]
    let slow = [WorldMigration(version: 1) { db, ctx in
        try WorldSchema.migration1(db, ctx)
        FileManager.default.createFile(atPath: sync, contents: Data())
        while true { sleep(1) }
    }]
    _ = WorldStore(home: args[2], now: { Date(timeIntervalSince1970: 1_780_000_000) }, migrations: slow).open()
    exit(0)   // not reached
}
guard args.count >= 3 else { print("usage: world-test <work dir> <produced.txt>"); exit(2) }
let workDir = args[1], producedPath = args[2]
let contractPath = args.count > 3 ? args[3] : ""   // mod/tests/fixtures/world-view-contract.ts: the view bytes the plugin's reader test also accepts
/// The one-line string literal after `WORLD_VIEW_CONTRACT =` in that file, with its trailing `\n` escape turned into a newline.
func contractBytes() -> String? {
    guard let text = fm.contents(atPath: contractPath).flatMap({ String(data: $0, encoding: .utf8) }),
          let line = text.components(separatedBy: "\n").first(where: { $0.hasPrefix("  '{") && $0.hasSuffix("\\n'") }) else { return nil }
    return String(line.dropFirst(3).dropLast(3)) + "\n"
}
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
    check("1 user_version", try? s.scalar("PRAGMA user_version"), "4")
    let tables = ((try? s.rows("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")) ?? []).compactMap { $0[0] }
    check("1 tables", tables.joined(separator: ","), WorldSchema.tableNames.sorted().joined(separator: ","))
    check("1 table count", String(tables.count), "12")
    check("1 migration_log", (try? s.rows("SELECT version, at FROM migration_log"))?.map { ($0[0] ?? "") + "@" + ($0[1] ?? "") }.joined(separator: ";"), "1@1780000000;2@1780000000;3@1780000000;4@1780000000")
    check("1 world.db mode", mode(home + "/world.db"), "600")
    check("1 world.lock mode", mode(home + "/world.lock"), "600")
    check("1 journal_mode", try? s.scalar("PRAGMA journal_mode"), "wal")
    check("1 foreign_keys", try? s.scalar("PRAGMA foreign_keys"), "1")
    check("1 quick_check", s.quickCheckResult, "ok")
    g("1 fresh", "tables=\(tables.joined(separator: ","))\nuser_version=4\nmigration_log=1@1780000000;2@1780000000;3@1780000000;4@1780000000\nmode=\(mode(home + "/world.db"))\njournal=wal")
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
    check("6a migration_log still four rows", try? b.scalar("SELECT count(*) FROM migration_log"), "4")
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
    check("7 later user_version", try? again.scalar("PRAGMA user_version"), "4")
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
    check("4 user_version", try? s.scalar("PRAGMA user_version"), "4")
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
    check("16 backup user_version", ver, "4")
    check("16 backup townsfolk row", rowsSeen, "f1")
    g("16 backup", "result=\(describe(r))\nmode=\(mode(file))\ndir mode=\(mode(home + "/backups"))\nbackup user_version=\(ver)\nbackup row=\(rowsSeen)")
    s.close()
}

// MARK: 17 keep seven (W-B2)
do {
    let home = freshHome()
    for i in 0..<9 { _ = backedUp(home, at: 1_780_000_000 + Double(i) * 86_400, folk: "f\(i)") }
    let want = "world-20260530.db.lzma,world-20260531.db.lzma,world-20260601.db.lzma,world-20260602.db.lzma,world-20260603.db.lzma,world-20260604.db.lzma,world-20260605.db.lzma"
    check("17 seven newest remain", backupNames(home), want)
    // a same-day backup replaces, it does not add
    _ = backedUp(home, at: 1_780_000_000 + 8 * 86_400 + 60, folk: "again")
    check("17 same day replaces", backupNames(home), want)
    g("17 keep 7", "after nine days=\(want)\nsame day again=\(want)")
}

// MARK: 17b backup before a migration (W-B3a, W-B3b, W-B3c)
/// Reads `PRAGMA user_version` and the townsfolk ids out of a packed backup, "?" when it cannot.
func probeBackup(_ file: String, tmp: String) -> (version: String, rows: String) {
    let raw = (try? (NSData(contentsOfFile: file) ?? NSData()).decompressed(using: .lzma) as Data) ?? Data()
    fm.createFile(atPath: tmp, contents: raw)
    var h: OpaquePointer?
    var ver = "?", rows: [String] = []
    if sqlite3_open_v2(tmp, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let h {
        var st: OpaquePointer?
        if sqlite3_prepare_v2(h, "PRAGMA user_version", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW { ver = String(sqlite3_column_int(st, 0)) }
        sqlite3_finalize(st)
        if sqlite3_prepare_v2(h, "SELECT id FROM townsfolk ORDER BY id", -1, &st, nil) == SQLITE_OK {
            while sqlite3_step(st) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(st, 0))) }
        }
        sqlite3_finalize(st)
        sqlite3_close(h)
    }
    return (ver, rows.joined(separator: ","))
}
func liveVersion(_ s: WorldStore) -> String { ((try? s.rows("PRAGMA user_version")) ?? []).first?.first.flatMap { $0 } ?? "?" }
let oldMigrations = Array(WorldSchema.migrations.prefix(3))
let dayC = "20260530"   // two days after the fixed clock
do {
    let home = freshHome()
    let a = WorldStore(home: home, now: clock, migrations: oldMigrations, log: { _ in })
    _ = a.open()
    addFolk(a, "f1")
    a.close()
    var lines: [String] = []
    let b = WorldStore(home: home, now: clockAt(1_780_000_000 + 2 * 86_400), log: { lines.append($0) })
    let outcome = b.open()
    check("17b a open", describe(outcome), "ready")
    check("17b a backup file", backupNames(home), "world-\(dayC).db.lzma")
    let p = probeBackup("\(home)/backups/world-\(dayC).db.lzma", tmp: home + "/probe.db")
    check("17b a backup user_version", p.version, "3")
    check("17b a backup row", p.rows, "f1")
    check("17b a live user_version", liveVersion(b), String(WorldSchema.current))
    yes("17b a no failure line", !lines.contains { $0.hasPrefix("backup before migration failed") })
    g("17b backup before migration", "open=\(describe(outcome))\nbackup=world-\(dayC).db.lzma\nbackup user_version=\(p.version)\nbackup row=\(p.rows)\nlive user_version=\(liveVersion(b))\nfailure logged=no")
    b.close()
}
do {
    let home = freshHome()
    let a = WorldStore(home: home, now: clock, migrations: oldMigrations, log: { _ in })
    _ = a.open()
    addFolk(a, "f1")
    a.close()
    try? fm.removeItem(atPath: home + "/backups")
    fm.createFile(atPath: home + "/backups", contents: Data("not a folder".utf8))
    var lines: [String] = []
    let b = WorldStore(home: home, now: clockAt(1_780_000_000 + 2 * 86_400), log: { lines.append($0) })
    let outcome = b.open()
    check("17b b open", describe(outcome), "ready")
    check("17b b live user_version", liveVersion(b), String(WorldSchema.current))
    let failure = lines.filter { $0.hasPrefix("backup before migration failed (") && $0.hasSuffix("; migrating anyway") }
    check("17b b failure logged once", String(failure.count), "1")
    g("17b failed backup", "open=\(describe(outcome))\nlive user_version=\(liveVersion(b))\nfailure logged=yes")
    b.close()
}
do {
    let home = freshHome()
    let s = WorldStore(home: home, now: clock, log: { _ in })
    let outcome = s.open()
    check("17b c open", describe(outcome), "ready")
    yes("17b c no backups dir", !fm.fileExists(atPath: home + "/backups"))
    g("17b fresh home", "open=\(describe(outcome))\nbackups dir=no")
    s.close()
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
    check("20 user_version", try? s.scalar("PRAGMA user_version"), "4")
    check("20 empty townsfolk", try? s.scalar("SELECT count(*) FROM townsfolk"), "0")
    check("20 log line", lines.joined(separator: ";"), "Jeb's world could not be restored, so it starts fresh")
    check("20 world.db mode", mode(home + "/world.db"), "600")
    g("20 fresh", "recovery=\(describe(s.lastRecovery))\nuser_version=2\ntownsfolk=0\nlog=\(lines.joined(separator: ";"))")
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
    check("26 one day on", String(w.backupDue(now: fixedNow.addingTimeInterval(day))), "true")
    g("26 backupDue", "none=true\ntoday=false\n+1d=true")
    w.close()
}

// MARK: world-view.json and migration 2
func viewBytes(_ home: String) -> String? { fm.contents(atPath: home + "/world-view.json").flatMap { String(data: $0, encoding: .utf8) } }
func addConnector(_ w: World, _ plugin: String, via: String = "observe", fresh: Int64) {
    try? w.store.execute("INSERT INTO connector(plugin, via, state, fresh_at, changed_at) VALUES (?, ?, 'connected', ?, ?)", [.text(plugin), .text(via), .int(fresh), .int(fresh)])
}
func addValue(_ w: World, _ plugin: String, _ kind: String, source: String = "observe", e: String?, n: Int64?, at: Int64) {
    try? w.store.execute("INSERT INTO connector_value(plugin, kind, source, e1, n, at) VALUES (?, ?, ?, ?, ?, ?)",
                         [.text(plugin), .text(kind), .text(source), e.map { .text($0) } ?? .null, n.map { .int($0) } ?? .null, .int(at)])
}
let nowS = Int64(1_780_000_000)

// W-M2 fresh open
do {
    let s = WorldStore(home: freshHome(), now: clock)
    check("W-M2 open", describe(s.open()), "ready")
    check("W-M2 user_version", try? s.scalar("PRAGMA user_version"), "4")
    let t = ((try? s.rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('connector','connector_value','observed_seq') ORDER BY name")) ?? []).compactMap { $0[0] }
    check("W-M2 tables", t.joined(separator: ","), "connector,connector_value,observed_seq")
    check("W-M2 migration_log", (try? s.rows("SELECT version, at FROM migration_log ORDER BY version"))?.map { ($0[0] ?? "") + "@" + ($0[1] ?? "") }.joined(separator: ";"), "1@1780000000;2@1780000000;3@1780000000;4@1780000000")
    let textInt = fails(s, "INSERT INTO connector(plugin, via, state, fresh_at, changed_at) VALUES ('a', 'host', 'x', 'soon', 1)")
    let badVia = fails(s, "INSERT INTO connector(plugin, via, state, fresh_at, changed_at) VALUES ('a', 'nope', 'x', 1, 1)")
    let badSource = fails(s, "INSERT INTO connector_value(plugin, kind, source, at) VALUES ('a', 'k', 'nope', 1)")
    let textSeq = fails(s, "INSERT INTO observed_seq(token, q, at) VALUES ('t', 'one', 1)")
    yes("W-M2 text into INTEGER fails", textInt != nil && textSeq != nil)
    yes("W-M2 bad via fails", badVia != nil)
    yes("W-M2 bad source fails", badSource != nil)
    let negN = fails(s, "INSERT INTO connector_value(plugin, kind, source, n, at) VALUES ('a', 'k', 'observe', -1, 1)")
    let negAt = fails(s, "INSERT INTO connector_value(plugin, kind, source, at) VALUES ('a', 'k', 'observe', -1)")
    let negFresh = fails(s, "INSERT INTO connector(plugin, via, state, fresh_at, changed_at) VALUES ('b', 'host', 'x', -1, 1)")
    let negChanged = fails(s, "INSERT INTO connector(plugin, via, state, fresh_at, changed_at) VALUES ('b', 'host', 'x', 1, -1)")
    yes("W-M2 negative numbers fail", negN != nil && negAt != nil && negFresh != nil && negChanged != nil)
    check("W-M2 null n is allowed", fails(s, "INSERT INTO connector_value(plugin, kind, source, n, at) VALUES ('a', 'k', 'observe', NULL, 0)"), nil)
    check("W-M2 good rows", fails(s, "INSERT INTO connector(plugin, via, state, fresh_at, changed_at) VALUES ('a', 'host', 'x', 1, 1)"), nil)
    g("W-M2 fresh", "user_version=4\ntables=\(t.joined(separator: ","))\ntext into INTEGER=\(textInt != nil ? "rejected" : "ok")\nbad via=\(badVia != nil ? "rejected" : "ok")\nbad source=\(badSource != nil ? "rejected" : "ok")\nnegative numbers=\(negN != nil && negAt != nil && negFresh != nil && negChanged != nil ? "rejected" : "ok")")
    s.close()
}

// W-M2u v1 database migrates to the current schema
do {
    let home = freshHome()
    let v1 = WorldStore(home: home, now: clock, migrations: [WorldSchema.migrations[0]])
    _ = v1.open()
    try? v1.execute("INSERT INTO raw_fact(plugin, kind, at, e1, n) VALUES ('sim', 'presence', 1779999000, 'away', 2)")
    try? v1.execute("INSERT INTO job_state(plugin, job, crashes) VALUES ('sim', 'presence', 3)")
    check("W-M2u v1 version", try? v1.scalar("PRAGMA user_version"), "1")
    v1.close()
    let s = WorldStore(home: home, now: { Date(timeIntervalSince1970: 1_790_000_000) })
    check("W-M2u reopen", describe(s.open()), "ready")
    check("W-M2u version", try? s.scalar("PRAGMA user_version"), "4")
    let facts = (try? s.rows("SELECT plugin, kind, at, e1, n FROM raw_fact"))?.map { $0.map { $0 ?? "nil" }.joined(separator: "|") }.joined(separator: ";")
    let jobs = (try? s.rows("SELECT plugin, job, crashes FROM job_state"))?.map { $0.map { $0 ?? "nil" }.joined(separator: "|") }.joined(separator: ";")
    check("W-M2u raw_fact intact", facts, "sim|presence|1779999000|away|2")
    check("W-M2u job_state intact", jobs, "sim|presence|3")
    check("W-M2u new tables", try? s.scalar("SELECT count(*) FROM sqlite_master WHERE name IN ('connector','connector_value','observed_seq')"), "3")
    check("W-M2u log", (try? s.rows("SELECT version, at FROM migration_log ORDER BY version"))?.map { ($0[0] ?? "") + "@" + ($0[1] ?? "") }.joined(separator: ";"), "1@1780000000;2@1790000000;3@1790000000;4@1790000000")
    g("W-M2u v1 to v4", "version=4\nraw_fact=\(facts ?? "nil")\njob_state=\(jobs ?? "nil")\nmigration_log=1@1780000000;2@1790000000;3@1790000000;4@1790000000")
    s.close()
}

// MARK: WS slack_name (migration 3, World.slackNames and World.syncSlackNames)
func slackRows(_ w: World) -> [String] {
    ((try? w.store.rows("SELECT id, kind, name, saved_at, named_at, left_at FROM slack_name ORDER BY id")) ?? []).map { $0.map { $0 ?? "nil" }.joined(separator: "|") }
}
func at(_ t: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(t)) }
let chan = "C0EXAMPLE01", chan2 = "C0EXAMPLE09", person = "U0EXAMPLE01"

// WS1 a fresh database has the table
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    let cols = ((try? s.rows("SELECT name FROM pragma_table_info('slack_name') ORDER BY cid")) ?? []).compactMap { $0[0] }
    check("WS1 columns", cols.joined(separator: ","), "id,kind,name,saved_at,named_at,left_at,checked_at")
    check("WS1 version", try? s.scalar("PRAGMA user_version"), "4")
    check("WS1 checked_at is required", try? s.scalar("SELECT \"notnull\" FROM pragma_table_info('slack_name') WHERE name = 'checked_at'"), "1")
    check("WS1 left_at is nullable", try? s.scalar("SELECT \"notnull\" FROM pragma_table_info('slack_name') WHERE name = 'left_at'"), "0")
    check("WS1 empty", try? s.scalar("SELECT count(*) FROM slack_name"), "0")
    s.close()
}

// WS2 a v2 database upgrades to v3 and keeps its rows
do {
    let home = freshHome()
    let v2 = WorldStore(home: home, now: clock, migrations: Array(WorldSchema.migrations[0...1]))
    _ = v2.open()
    try? v2.execute("INSERT INTO connector(plugin, via, state, fresh_at, changed_at) VALUES ('a', 'host', 'x', 1, 1)")
    try? v2.execute("INSERT INTO townsfolk(id, character, first_seen, last_seen) VALUES ('t1', 'jeb', 1, 2)")
    check("WS2 v2 version", try? v2.scalar("PRAGMA user_version"), "2")
    v2.close()
    let s = WorldStore(home: home, now: { Date(timeIntervalSince1970: 1_790_000_000) })
    check("WS2 reopen", describe(s.open()), "ready")
    check("WS2 version", try? s.scalar("PRAGMA user_version"), "4")
    check("WS2 v2 rows intact", try? s.scalar("SELECT (SELECT count(*) FROM connector) || '|' || (SELECT character FROM townsfolk WHERE id = 't1')"), "1|jeb")
    check("WS2 slack_name exists and empty", try? s.scalar("SELECT count(*) FROM slack_name"), "0")
    check("WS2 log", try? s.scalar("SELECT at FROM migration_log WHERE version = 3"), "1790000000")
    g("WS2 v2 to v4", "version=4\nrows kept=1|jeb\nslack_name=0")
    s.close()
}

// WS3 sync: upserts, marks unpicked rows as left (never deletes), re-pick clears it, keeps a row when the name is unknown, named_at moves on rename
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    var seen: [String] = []
    func step(_ label: String) { seen.append("\(label): " + slackRows(w).joined(separator: " ; ")) }
    check("WS3 sync ok", String(w.syncSlackNames(picks: [(chan, "channel"), (person, "person")], names: [chan: "general-example", person: "Sample Person One"], now: at(1000))), "true")
    check("WS3 upserted", slackRows(w).joined(separator: " ; "), "\(chan)|channel|general-example|1000|1000|nil ; \(person)|person|Sample Person One|1000|1000|nil")
    step("1 picked")
    w.syncSlackNames(picks: [(chan, "channel")], names: [chan: "general-example", person: "Sample Person One"], now: at(2000))
    check("WS3 unpicked is marked left, not deleted", slackRows(w).last, "\(person)|person|Sample Person One|1000|1000|2000")
    check("WS3 the picked row is untouched", slackRows(w).first, "\(chan)|channel|general-example|1000|1000|nil")
    step("2 unpicked person")
    w.syncSlackNames(picks: [(chan, "channel")], names: [:], now: at(2500))
    yes("WS3 an already left row keeps its left_at", slackRows(w).last?.hasSuffix("|2000") == true)
    w.syncSlackNames(picks: [(chan, "channel"), (person, "person")], names: [:], now: at(3000))
    check("WS3 re-pick without a name keeps the row and clears left_at", slackRows(w).last, "\(person)|person|Sample Person One|1000|1000|nil")
    step("3 re-picked, no name")
    w.syncSlackNames(picks: [(chan, "channel"), (person, "person")], names: [chan: "general-renamed"], now: at(4000))
    check("WS3 a rename updates the name and named_at", slackRows(w).first, "\(chan)|channel|general-renamed|1000|4000|nil")
    step("4 renamed")
    w.syncSlackNames(picks: [(chan, "channel"), (chan2, "channel")], names: [:], now: at(4500))
    check("WS3 a pick with no name and no row adds nothing", String(slackRows(w).count), "2")
    w.syncSlackNames(picks: [], names: [chan: "x-name"], now: at(5000))
    check("WS3 nothing picked: every picked row is left now, an earlier left_at stays", slackRows(w).map { String($0.split(separator: "|", omittingEmptySubsequences: false).last ?? "") }.joined(separator: ","), "5000,4500")
    step("5 none picked")
    w.syncSlackNames(picks: [(chan, "channel")], names: [chan: "general-renamed"], now: at(6000))
    check("WS3 same name: re-pick clears left_at and named_at stays", slackRows(w).first, "\(chan)|channel|general-renamed|1000|4000|nil")
    step("6 same name")
    check("WS3 bad picks and bad kinds are skipped", String(w.syncSlackNames(picks: [("SHORT", "channel"), (chan2, "dm")], names: ["SHORT": "x", chan2: "y"], now: at(8000))), "true")
    check("WS3 and add nothing", String(slackRows(w).count), "2")
    check("WS3 a name too long is skipped", String(w.syncSlackNames(picks: [(chan2, "channel")], names: [chan2: String(repeating: "n", count: 81)], now: at(8100))), "true")
    check("WS3 still two rows", String(slackRows(w).count), "2")
    g("WS3 sync", seen.joined(separator: "\n"))
    w.close()
}

// WD names for IDs that are not picked are not saved
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    w.syncSlackNames(picks: [(chan, "channel")], names: [chan: "general-example", person: "Sample Person One", chan2: "other-example"], now: at(1000))
    check("WD only the picked ID has a row", slackRows(w).joined(separator: " ; "), "\(chan)|channel|general-example|1000|1000|nil")
    check("WD and none is kept for the others, left or not", w.slackNames(includeLeft: true).keys.sorted().joined(separator: ","), chan)
    w.close()
}

// WS4 the CHECKs
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    func insert(_ id: String, _ kind: String, _ name: String) -> String? {
        fails(s, "INSERT INTO slack_name(id, kind, name, saved_at, named_at) VALUES (?, ?, ?, 1, 1)", [.text(id), .text(kind), .text(name)])
    }
    check("WS4 a good row", insert(chan, "channel", "n"), nil)
    yes("WS4 bad kind", insert(chan2, "dm", "n") != nil)
    yes("WS4 id too short", insert("C0SHORT", "channel", "n") != nil)
    yes("WS4 id too long", insert("C0" + String(repeating: "A", count: 14), "channel", "n") != nil)
    yes("WS4 empty name", insert(chan2, "channel", "") != nil)
    yes("WS4 name over 80", insert(chan2, "channel", String(repeating: "n", count: 81)) != nil)
    yes("WS4 text into INTEGER", fails(s, "INSERT INTO slack_name(id, kind, name, saved_at, named_at) VALUES ('C0EXAMPLE05', 'channel', 'n', 'one', 1)") != nil)
    yes("WS4 duplicate id", insert(chan, "channel", "m") != nil)
    g("WS4 checks", "bad kind, short or long id, empty or long name, text into INTEGER, duplicate id: all rejected")
    s.close()
}

// WS7 a v3 database upgrades to v4: checked_at is added and backfilled from named_at
do {
    let home = freshHome()
    let v3 = WorldStore(home: home, now: clock, migrations: Array(WorldSchema.migrations[0...2]))
    _ = v3.open()
    try? v3.execute("INSERT INTO slack_name(id, kind, name, saved_at, named_at) VALUES (?, 'channel', 'general-example', 1000, 1500)", [.text(chan)])
    try? v3.execute("INSERT INTO slack_name(id, kind, name, saved_at, named_at, left_at) VALUES (?, 'person', 'Sample Person One', 1000, 2500, 3000)", [.text(person)])
    check("WS7 v3 version", try? v3.scalar("PRAGMA user_version"), "3")
    v3.close()
    let s = WorldStore(home: home, now: { Date(timeIntervalSince1970: 1_790_000_000) })
    check("WS7 reopen", describe(s.open()), "ready")
    check("WS7 version", try? s.scalar("PRAGMA user_version"), "4")
    let rows = ((try? s.rows("SELECT id, named_at, checked_at FROM slack_name ORDER BY id")) ?? []).map { $0.map { $0 ?? "nil" }.joined(separator: "|") }
    check("WS7 checked_at is backfilled from named_at", rows.joined(separator: " ; "), "\(chan)|1500|1500 ; \(person)|2500|2500")
    check("WS7 log", try? s.scalar("SELECT at FROM migration_log WHERE version = 4"), "1790000000")
    g("WS7 v3 to v4", "version=4\nrows=\(rows.joined(separator: " ; "))")
    s.close()
}

// WS8 stampSlackNames touches saved rows only, refreshes name and named_at on a rename, ignores unknown IDs; slackNameChecks returns the map
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    func rows() -> String {
        ((try? w.store.rows("SELECT id, name, named_at, checked_at, left_at FROM slack_name ORDER BY id")) ?? []).map { $0.map { $0 ?? "nil" }.joined(separator: "|") }.joined(separator: " ; ")
    }
    check("WS8 empty map", String(w.slackNameChecks().count), "0")
    w.syncSlackNames(picks: [(chan, "channel"), (person, "person")], names: [chan: "general-example", person: "Sample Person One"], now: at(1000))
    check("WS8 a saved row starts checked at its save", w.slackNameChecks().map { "\($0.key)=\(Int($0.value.timeIntervalSince1970))" }.sorted().joined(separator: ","), "\(chan)=1000,\(person)=1000")
    w.stampSlackNames([chan: "general-example", chan2: "unknown-example"], now: at(5000))
    check("WS8 same name only moves checked_at, and unknown IDs add nothing", rows(), "\(chan)|general-example|1000|5000|nil ; \(person)|Sample Person One|1000|1000|nil")
    w.stampSlackNames([chan: "general-renamed", person: "Sample Person Two"], now: at(6000))
    check("WS8 a rename refreshes name, named_at and checked_at", rows(), "\(chan)|general-renamed|6000|6000|nil ; \(person)|Sample Person Two|6000|6000|nil")
    w.syncSlackNames(picks: [(chan, "channel")], names: [:], now: at(7000))
    w.stampSlackNames([person: "Sample Person Two"], now: at(8000))
    check("WS8 a left row is stamped too and stays left", rows(), "\(chan)|general-renamed|6000|6000|nil ; \(person)|Sample Person Two|6000|8000|7000")
    check("WS8 slackNameChecks returns every saved row", w.slackNameChecks().map { "\($0.key)=\(Int($0.value.timeIntervalSince1970))" }.sorted().joined(separator: ","), "\(chan)=6000,\(person)=8000")
    w.stampSlackNames([chan: String(repeating: "n", count: 81), person: ""], now: at(9000))
    check("WS8 a name that does not fit changes nothing", rows(), "\(chan)|general-renamed|6000|6000|nil ; \(person)|Sample Person Two|6000|8000|7000")
    g("WS8 stamp", rows())
    w.close()
}

// WS5 slackNames gives names only, WS6 and leaves left rows out
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    check("WS5 empty", String(w.slackNames().count), "0")
    w.syncSlackNames(picks: [(chan, "channel"), (person, "person")], names: [chan: "general-example", person: "Sample Person One"], now: at(1000))
    check("WS5 id to name only", w.slackNames().map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ","), "\(chan)=general-example,\(person)=Sample Person One")
    w.syncSlackNames(picks: [(chan, "channel")], names: [:], now: at(2000))
    check("WS6 left rows are omitted", w.slackNames().map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ","), "\(chan)=general-example")
    check("WS6 includeLeft keeps the left rows", w.slackNames(includeLeft: true).map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ","), "\(chan)=general-example,\(person)=Sample Person One")
    check("WS6 and are still in the table", try? w.store.scalar("SELECT count(*) FROM slack_name"), "2")
    w.syncSlackNames(picks: [(chan, "channel"), (person, "person")], names: [:], now: at(3000))
    check("WS6 a re-pick lists it again", String(w.slackNames().count), "2")
    g("WS5 names", "id to name only; left rows omitted; re-pick lists again")
    w.close()
}

// W-V1 golden bytes
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    addConnector(w, "observe.slack", fresh: nowS)
    addConnector(w, "apple.health", via: "host", fresh: nowS - 3 * 86_400)
    addConnector(w, "quiet", fresh: nowS - 1000)
    addValue(w, "observe.slack", "state", e: "connected", n: nil, at: nowS)
    addValue(w, "observe.slack", "call", e: "read", n: 7, at: nowS)
    addValue(w, "observe.slack", "write", e: nil, n: 1, at: nowS - 100)
    addValue(w, "observe.slack", "tie", source: "job", e: "job", n: 1, at: nowS - 50)
    addValue(w, "observe.slack", "tie", source: "serve", e: "serve", n: 2, at: nowS - 50)
    addValue(w, "observe.slack", "newer", source: "observe", e: "old", n: nil, at: nowS - 60)
    addValue(w, "observe.slack", "newer", source: "job", e: "new", n: nil, at: nowS - 10)
    addValue(w, "apple.health", "steps", source: "serve", e: nil, n: 4200, at: nowS - 3600)
    w.writeViewNow(); w.flush()
    let bytes = viewBytes(home) ?? "none"
    check("W-V1 mode", mode(home + "/world-view.json"), "600")
    yes("W-V1 trailing newline", bytes.hasSuffix("}\n") && !bytes.hasSuffix("}\n\n"))
    yes("W-V1 no temp file", !fm.fileExists(atPath: home + "/world-view.json.tmp"))
    check("W-V1 equals the shared contract fixture", bytes, contractBytes())
    g("W-V1 view", bytes + "mode=\(mode(home + "/world-view.json"))")
    w.close()
}

// W-V2 windows
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    addConnector(w, "fresh", fresh: nowS)
    addConnector(w, "week", fresh: nowS - 7 * 86_400)
    addConnector(w, "stale", fresh: nowS - 7 * 86_400 - 1)
    addValue(w, "fresh", "in", e: "x", n: nil, at: nowS - 24 * 3600)
    addValue(w, "fresh", "out", e: "x", n: nil, at: nowS - 25 * 3600)
    addValue(w, "stale", "in", e: "x", n: nil, at: nowS)
    w.writeViewNow(); w.flush()
    let bytes = viewBytes(home) ?? "none"
    yes("W-V2 25 h kind omitted", !bytes.contains("\"out\""))
    yes("W-V2 24 h kind kept", bytes.contains("\"in\""))
    yes("W-V2 8 d connector omitted", !bytes.contains("stale"))
    yes("W-V2 7 d connector kept with no kinds", bytes.contains("\"week\":{\"via\":\"observe\",\"seen\":\(nowS - 7 * 86_400),\"kinds\":{}}"))
    g("W-V2 windows", bytes)
    w.close()
}

// W-V3 fail closed
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    try? "stale".write(toFile: home + "/world-view.json", atomically: true, encoding: .utf8)
    w.writeViewNow(); w.flush()
    yes("W-V3 empty view removes the file", !fm.fileExists(atPath: home + "/world-view.json"))
    addConnector(w, "first", fresh: nowS)
    w.writeViewNow(); w.flush()
    yes("W-V3 a valid view is written first", fm.fileExists(atPath: home + "/world-view.json"))
    for i in 0..<8 {
        let p = "c\(i)"
        addConnector(w, p, fresh: nowS)
        for k in 0..<12 { addValue(w, p, "kind-number-\(k)", e: String(repeating: "e", count: 64), n: 1_000_000, at: nowS) }
    }
    w.writeViewNow(); w.flush()
    yes("W-V3 over 4096 bytes removes the file", !fm.fileExists(atPath: home + "/world-view.json"))
    g("W-V3 fail closed", "empty=removed\nover cap=removed")
    w.close()
}

// W-V4 eight newest, bad e
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    for i in 0..<10 { addConnector(w, "p\(i)", fresh: nowS - Int64(i) * 10) }
    addValue(w, "p0", "ok", e: "fine", n: nil, at: nowS)
    addValue(w, "p0", "unicode", e: "caf\u{e9}", n: nil, at: nowS)
    addValue(w, "p0", "long", e: String(repeating: "x", count: 65), n: nil, at: nowS)
    addValue(w, "p0", "quote", e: "a\"b", n: nil, at: nowS)
    addValue(w, "p0", "max", e: String(repeating: "x", count: 64), n: nil, at: nowS)
    addValue(w, "p0", "Bad_Kind", e: "x", n: nil, at: nowS)
    w.writeViewNow(); w.flush()
    let bytes = viewBytes(home) ?? "none"
    yes("W-V4 eight kept", bytes.components(separatedBy: "\"via\"").count - 1 == 8)
    yes("W-V4 two oldest dropped", !bytes.contains("\"p8\"") && !bytes.contains("\"p9\""))
    yes("W-V4 sorted by id", bytes.range(of: "\"p0\"")!.lowerBound < bytes.range(of: "\"p7\"")!.lowerBound)
    yes("W-V4 bad e drops the kind", !bytes.contains("unicode") && !bytes.contains("\"long\"") && !bytes.contains("\"quote\"") && !bytes.contains("Bad_Kind"))
    yes("W-V4 64 chars kept", bytes.contains("\"max\""))
    g("W-V4 eight and bad e", bytes)
    w.close()
}

// W-V5 tick timing
do {
    let home = freshHome()
    var t = Date(timeIntervalSince1970: 1_780_000_000)
    let w = World(home: home, now: { t })
    _ = w.open()
    addConnector(w, "p", fresh: nowS)
    let path = home + "/world-view.json"
    func tick(_ at: Double) -> Bool {   // true when the tick wrote the file
        t = Date(timeIntervalSince1970: 1_780_000_000 + at)
        try? fm.removeItem(atPath: path)
        w.tickView(); w.flush()
        return fm.fileExists(atPath: path)
    }
    w.markViewDirty()
    let first = tick(0)
    let idle = tick(120)
    check("W-V5 first tick writes", String(first), "true")
    check("W-V5 not dirty, under 300 s: no write", String(idle), "false")
    let anchor = tick(1000)        // 1000 s after the last write: heartbeat (and it clears dirty)
    check("W-V5 anchor write", String(anchor), "true")
    w.markViewDirty()
    let dirty30 = tick(1030)
    let dirty54 = tick(1054)
    let dirty55 = tick(1055)
    check("W-V5 dirty, 30 s since write: no write", String(dirty30), "false")
    check("W-V5 dirty, 54 s since write: no write", String(dirty54), "false")
    check("W-V5 dirty, 55 s since write (60 s less 5 s slack): write", String(dirty55), "true")
    let clean294 = tick(1055 + 294)
    let heartbeat = tick(1055 + 295)
    check("W-V5 not dirty, 294 s: no write", String(clean294), "false")
    check("W-V5 not dirty, 295 s (300 s less 5 s slack): heartbeat write", String(heartbeat), "true")
    let back = tick(1055 + 295 - 10)   // the clock stepped back 10 s: a negative gap writes at once
    check("W-V5 clock stepped backward: write", String(back), "true")
    g("W-V5 tick timing", "first=\(first)\nidle 120 s=\(idle)\ndirty 30 s=\(dirty30)\ndirty 54 s=\(dirty54)\ndirty 55 s=\(dirty55)\nclean 294 s=\(clean294)\nheartbeat 295 s=\(heartbeat)\nclock back=\(back)")
    w.close()
}

// W-V7 numbers out of range, bad e on the newest row, token-shaped e
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    addConnector(w, "p", fresh: nowS)
    let big: Int64 = 9_007_199_254_740_992
    addValue(w, "p", "bigat", e: nil, n: 1, at: big)
    addValue(w, "p", "bign", e: nil, n: big, at: nowS)
    addValue(w, "p", "maxn", e: nil, n: 9_007_199_254_740_991, at: nowS)
    addValue(w, "p", "newbad", source: "job", e: "bad\"e", n: nil, at: nowS)
    addValue(w, "p", "newbad", source: "observe", e: "good", n: nil, at: nowS - 10)
    addValue(w, "p", "slack", e: "xoxb-123", n: nil, at: nowS)
    addValue(w, "p", "app", e: "xapp-1", n: nil, at: nowS)
    addValue(w, "p", "fine", e: "xox", n: nil, at: nowS)
    // The CHECKs only reject negatives, so the over-range values above test the writer's own guard.
    w.writeViewNow(); w.flush()
    let bytes = viewBytes(home) ?? "none"
    yes("W-V7 out-of-range at drops the kind", !bytes.contains("bigat"))
    yes("W-V7 out-of-range n drops the kind", !bytes.contains("bign"))
    yes("W-V7 largest safe integer kept", bytes.contains("\"maxn\":{\"n\":9007199254740991"))
    yes("W-V7 bad e on the newest row drops the kind, older valid row hidden", !bytes.contains("newbad") && !bytes.contains("good"))
    yes("W-V7 token-shaped e drops the kind", !bytes.contains("\"slack\"") && !bytes.contains("\"app\"") && !bytes.contains("xox"+"b"))
    yes("W-V7 near-miss e kept", bytes.contains("\"fine\":{\"e\":\"xox\""))
    g("W-V7 range and secrets", bytes)
    w.close()
}

// W-V8 a failed write removes the view
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    addConnector(w, "p", fresh: nowS)
    w.writeViewNow(); w.flush()
    yes("W-V8 view written", fm.fileExists(atPath: home + "/world-view.json"))
    try? fm.removeItem(atPath: home + "/world-view.json")
    try? fm.createDirectory(atPath: home + "/world-view.json", withIntermediateDirectories: false)   // a non-empty directory the rename cannot replace
    try? "x".write(toFile: home + "/world-view.json/keep", atomically: true, encoding: .utf8)
    w.writeViewNow(); w.flush()
    yes("W-V8 failed write removes the view", !fm.fileExists(atPath: home + "/world-view.json"))
    w.markViewDirty()
    w.tickView(); w.flush()
    yes("W-V8 next tick retries", fm.fileExists(atPath: home + "/world-view.json"))
    g("W-V8 failed write", "removed=yes\nretried=yes")
    w.close()
}

// W-V6 close and open remove it
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    addConnector(w, "p", fresh: nowS)
    w.writeViewNow(); w.flush()
    yes("W-V6 written", fm.fileExists(atPath: home + "/world-view.json"))
    w.close()
    yes("W-V6 close removes it", !fm.fileExists(atPath: home + "/world-view.json"))
    try? "old".write(toFile: home + "/world-view.json", atomically: true, encoding: .utf8)
    let w2 = World(home: home, now: clock)
    _ = w2.open()
    yes("W-V6 open removes an old one", !fm.fileExists(atPath: home + "/world-view.json"))
    w2.close()
    g("W-V6 close and open", "close=removed\nopen=removed")
}

// W-V7 not writable
do {
    let home = freshHome()
    let prep = WorldStore(home: home, now: clock, migrations: [])
    _ = prep.open(); try? prep.execute("PRAGMA user_version = 99"); prep.close()
    let w = World(home: home, now: clock)
    check("W-V7 outcome", describe(w.open()), "tooNew(99)")
    try? "old".write(toFile: home + "/world-view.json", atomically: true, encoding: .utf8)
    w.markViewDirty()
    w.tickView(); w.flush()
    yes("W-V7 tick leaves no file", !fm.fileExists(atPath: home + "/world-view.json"))
    w.writeViewNow(); w.flush()
    yes("W-V7 writeViewNow leaves no file", !fm.fileExists(atPath: home + "/world-view.json"))
    g("W-V7 tooNew", "tick=no file")
    w.close()
}

// MARK: M migration lockout
func markerJSON(_ home: String) -> [String: Any]? {
    fm.contents(atPath: home + "/world-migrating").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
}
func statusState(_ home: String) -> String? {
    (fm.contents(atPath: home + "/world-status.json").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["state"] as? String
}
final class Seen { var calls: [String] = []; var markerPid: Int?; var markerFrom: Int?; var markerTo: Int?; var markerMode = ""; var status: String?; var running = false; var raced = false }

// M-marker, M-hook, and the thread-safe state: inside the migration the marker and "migrating" status exist; after open they are gone.
do {
    let home = freshHome()
    let seen = Seen()
    var wref: World?
    let mig = [WorldMigration(version: 1) { db, ctx in
        try WorldSchema.migration1(db, ctx)
        let m = markerJSON(home)
        seen.markerPid = m?["pid"] as? Int; seen.markerFrom = m?["from"] as? Int; seen.markerTo = m?["to"] as? Int
        seen.markerMode = mode(home + "/world-migrating")
        seen.status = statusState(home)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { seen.running = wref?.migrationState.running ?? false; done.signal() }
        done.wait()
    }]
    let w = World(home: home, now: clock, migrations: mig)
    w.onMigrating = { r, f, t in seen.calls.append("\(r),\(f),\(t)") }
    wref = w
    check("M-marker open", describe(w.open()), "ready")
    check("M-marker pid", seen.markerPid.map(String.init), String(getpid()))
    check("M-marker from/to", "\(seen.markerFrom ?? -1)->\(seen.markerTo ?? -1)", "0->1")
    check("M-marker mode", seen.markerMode, "600")
    check("M-marker status inside", seen.status, "migrating")
    check("M-marker gone after", fm.fileExists(atPath: home + "/world-migrating") ? "present" : "gone", "gone")
    check("M-marker status after", statusState(home), "ready")
    check("M-hook calls", seen.calls.joined(separator: ";"), "true,0,1;false,0,1")
    yes("M-state readable from another thread", seen.running)
    check("M-state cleared", w.migrationState.running ? "running" : "idle", "idle")
    check("M-wait returns at once when idle", w.waitForMigration(timeout: 1) ? "done" : "timeout", "done")
    w.close()
    // reopen with nothing pending: no hook calls, no marker
    seen.calls = []
    let again = World(home: home, now: clock, migrations: mig)
    again.onMigrating = { r, f, t in seen.calls.append("\(r),\(f),\(t)") }
    check("M-hook reopen", describe(again.open()), "ready")
    check("M-hook reopen calls", String(seen.calls.count), "0")
    check("M-hook reopen no marker", fm.fileExists(atPath: home + "/world-migrating") ? "present" : "gone", "gone")
    again.close()
    g("M-marker and hook", "marker pid=ours from=0 to=1 mode=600\nstatus inside=migrating after=ready\nhook=true,0,1;false,0,1\nreopen: no calls, no marker")
}

// waitForMigration blocks until the migration ends
do {
    let home = freshHome()
    let gate = DispatchSemaphore(value: 0), entered = DispatchSemaphore(value: 0)
    let mig = [WorldMigration(version: 1) { db, ctx in
        try WorldSchema.migration1(db, ctx)
        entered.signal(); gate.wait()
    }]
    let s = WorldStore(home: home, now: clock, migrations: mig)
    DispatchQueue.global().async { _ = s.open() }
    entered.wait()
    check("M-wait times out while running", s.waitForMigration(timeout: 0.2) ? "done" : "timeout", "timeout")
    yes("M-wait state running", s.migrationState.running)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { gate.signal() }
    check("M-wait returns when finished", s.waitForMigration(timeout: 10) ? "done" : "timeout", "done")
    s.close()
}

// M-failed
do {
    let home = freshHome()
    var calls: [String] = []
    var markerSeen = false
    let mig = [WorldMigration(version: 1) { db, ctx in
        try WorldSchema.migration1(db, ctx)
        markerSeen = fm.fileExists(atPath: home + "/world-migrating")
        throw WorldError(message: "boom")
    }]
    let w = World(home: home, now: clock, migrations: mig)
    w.onMigrating = { r, _, _ in calls.append(String(r)) }
    check("M-failed outcome", describe(w.open()), "migrationFailed(1, boom)")
    yes("M-failed marker existed during", markerSeen)
    check("M-failed marker gone", fm.fileExists(atPath: home + "/world-migrating") ? "present" : "gone", "gone")
    check("M-failed hook", calls.joined(separator: ","), "true,false")
    check("M-failed status", statusState(home), "migrationFailed")
    let probe = WorldStore(home: home, now: clock, migrations: [])
    _ = probe.open()
    check("M-failed user_version", try? probe.scalar("PRAGMA user_version"), "0")
    probe.close()
    g("M-failed", "marker=gone hook=true,false status=migrationFailed user_version=0")
}

// M-crash: the process is killed mid-migration
do {
    let home = freshHome()
    let sync = home + "/child-in-migration"
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--migrate-child", home, sync]
    try? child.run()
    var waited = 0
    while !fm.fileExists(atPath: sync) && waited < 100 { usleep(100_000); waited += 1 }
    yes("M-crash child reached the migration", fm.fileExists(atPath: sync))
    check("M-crash marker names the child", markerJSON(home)?["pid"] as? Int == Int(child.processIdentifier) ? "yes" : "no", "yes")
    kill(child.processIdentifier, SIGKILL)
    child.waitUntilExit()
    yes("M-crash leftover marker", fm.fileExists(atPath: home + "/world-migrating"))
    var runs = 0
    let counted = [WorldMigration(version: 1) { db, ctx in runs += 1; try WorldSchema.migration1(db, ctx) }]
    let s = WorldStore(home: home, now: clock, migrations: counted)
    check("M-crash reopen", describe(s.open()), "ready")
    check("M-crash marker cleared", fm.fileExists(atPath: home + "/world-migrating") ? "present" : "gone", "gone")
    check("M-crash migration ran once", String(runs), "1")
    check("M-crash user_version", try? s.scalar("PRAGMA user_version"), "1")
    check("M-crash migration_log", try? s.scalar("SELECT count(*) FROM migration_log"), "1")
    s.close()
    g("M-crash", "leftover marker cleared on reopen\nmigration ran once\nuser_version=1 log=1")
}

// M-lock-retry: a holder that lets go within a second does not make open fail
do {
    let home = freshHome()
    let fd = Darwin.open(home + "/world.lock", O_CREAT | O_RDWR, 0o600)
    _ = flock(fd, LOCK_EX | LOCK_NB)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { flock(fd, LOCK_UN); Darwin.close(fd) }
    let s = WorldStore(home: home, now: clock)
    check("M-lock-retry brief holder", describe(s.open()), "ready")
    s.close()
    g("M-lock-retry", "brief holder=ready")
}

// M-import: a FIFO or an oversize file named as a source is skipped, and open does not hang
do {
    let home = freshHome()
    mkfifo(home + "/story.json", 0o600)
    let s = WorldStore(home: home, now: clock, log: { _ in })
    var outcome = ""
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { outcome = describe(s.open()); done.signal() }
    check("M-import fifo does not hang", done.wait(timeout: .now() + 10) == .success ? "returned" : "hung", "returned")
    check("M-import fifo open", outcome, "ready")
    check("M-import fifo outcome", try? s.scalar("SELECT outcome FROM import_log WHERE source = 'story.json'"), "skipped")
    s.close()
    let big = freshHome()
    fm.createFile(atPath: big + "/story.json", contents: Data(count: WorldImport.maxSourceBytes + 1))
    let b = WorldStore(home: big, now: clock, log: { _ in })
    check("M-import oversize open", describe(b.open()), "ready")
    check("M-import oversize outcome", try? b.scalar("SELECT outcome FROM import_log WHERE source = 'story.json'"), "skipped")
    b.close()
    g("M-import", "fifo=skipped oversize=skipped")
}

// pure gates
do {
    check("gate idle step", "\(ShutdownGate.decide(migrating: false, elapsed: 0))", "proceed")
    check("gate waits", "\(ShutdownGate.decide(migrating: true, elapsed: 3))", "wait")
    check("gate bound reached", "\(ShutdownGate.decide(migrating: true, elapsed: 10))", "proceed")
    check("gate bound over", "\(ShutdownGate.decide(migrating: true, elapsed: 99))", "proceed")
    check("gate custom bound", "\(ShutdownGate.decide(migrating: true, elapsed: 1, bound: 1))", "proceed")
    check("menu migrating line", MigrationGate(migrating: true).statusLine("Jeb is happy"), MigrationGate.statusText)
    check("menu idle line", MigrationGate(migrating: false).statusLine("Jeb is happy"), "Jeb is happy")
    yes("menu migrating disables", !MigrationGate(migrating: true).enabled(true) && !MigrationGate(migrating: true).actionsAllowed)
    yes("menu idle keeps state", MigrationGate(migrating: false).enabled(true) && !MigrationGate(migrating: false).enabled(false) && MigrationGate(migrating: false).actionsAllowed)
    g("gates", "shutdown: wait under 10 s, proceed at 10 s or idle\nmenu: status line replaced, items off, actions refused")
}

try? golden.write(toFile: producedPath, atomically: true, encoding: .utf8)
print(failures == 0 ? "world: all ok" : "world: \(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
