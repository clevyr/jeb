// Checks the world store (desktop/src/World/WorldStore.swift + WorldSchema.swift), compiled standalone with Foundation and SQLite3 only.
// run-world-test.sh passes: argv[1] a work directory (each case gets its own fixture home under it), argv[2] where to write the golden rows.
// Cases are numbered after the chunk 2d design; later steps add theirs (2-5 import, 6b-6c, 11 backups, ...). The clock is fixed, so every
// row is deterministic; no temp path or pid reaches the golden.

import Foundation
import SQLite3
import Compression
import JebSim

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
/// A text fit for the director seam: two lines of 30 characters.
struct WorldFit: TextFit {
    func lines(_ s: String) -> [String] { s.count <= 30 ? [s] : [String(s.prefix(30)), String(s.dropFirst(30).prefix(30))] }
}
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
    check("1 user_version", try? s.scalar("PRAGMA user_version"), "8")
    let tables = ((try? s.rows("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")) ?? []).compactMap { $0[0] }
    check("1 tables", tables.joined(separator: ","), WorldSchema.tableNames.sorted().joined(separator: ","))
    check("1 table count", String(tables.count), "26")
    check("1 migration_log", (try? s.rows("SELECT version, at FROM migration_log"))?.map { ($0[0] ?? "") + "@" + ($0[1] ?? "") }.joined(separator: ";"), "1@1780000000;2@1780000000;3@1780000000;4@1780000000;5@1780000000;6@1780000000;7@1780000000;8@1780000000")
    check("1 world.db mode", mode(home + "/world.db"), "600")
    check("1 world.lock mode", mode(home + "/world.lock"), "600")
    check("1 journal_mode", try? s.scalar("PRAGMA journal_mode"), "wal")
    check("1 foreign_keys", try? s.scalar("PRAGMA foreign_keys"), "1")
    check("1 quick_check", s.quickCheckResult, "ok")
    g("1 fresh", "tables=\(tables.joined(separator: ","))\nuser_version=8\nmigration_log=1@1780000000;2@1780000000;3@1780000000;4@1780000000;5@1780000000;6@1780000000;7@1780000000;8@1780000000\nmode=\(mode(home + "/world.db"))\njournal=wal")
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
    check("6a migration_log still eight rows", try? b.scalar("SELECT count(*) FROM migration_log"), "8")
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
    check("7 later user_version", try? again.scalar("PRAGMA user_version"), "8")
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

// MARK: 12 name and trait are written once (was: townsfolk character)
/// An entity row with a valid id, for the CHECK and trigger cases. `id` is the 12 hex digits after the e.
func entityInsert(_ s: WorldStore, _ id: String, name: String = "Orrin", kind: String = "miller", trait: String = "slow to anger", state: String = "here",
                  role: String = "figure", origin: String = "director") -> String? {
    fails(s, """
        INSERT INTO entity(id, origin, plugin, role, name, kind, look, trait, state, made_at, seen_at) VALUES (?, ?, 'core', ?, ?, ?, '{}', ?, ?, 100, 100)
        """, [.text("e" + id), .text(origin), .text(role), .text(name), .text(kind), .text(trait), .text(state)])
}
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    check("12 insert", entityInsert(s, "000000000001"), nil)
    let err = fails(s, "UPDATE entity SET name = ? WHERE id = 'e000000000001'", [.text("Baker")])
    check("12 name update refused", err, "name is written once")
    check("12 name kept", try? s.scalar("SELECT name FROM entity WHERE id = 'e000000000001'"), "Orrin")
    check("12 same name allowed", fails(s, "UPDATE entity SET name = ? WHERE id = 'e000000000001'", [.text("Orrin")]), nil)
    let terr = fails(s, "UPDATE entity SET trait = ? WHERE id = 'e000000000001'", [.text("quick to anger")])
    check("12 trait update refused", terr, "trait is written once")
    check("12 same trait allowed", fails(s, "UPDATE entity SET trait = ? WHERE id = 'e000000000001'", [.text("slow to anger")]), nil)
    check("12 seen_at update ok", fails(s, "UPDATE entity SET seen_at = ? WHERE id = 'e000000000001'", [.int(200)]), nil)
    check("12 seen_at kept", try? s.scalar("SELECT seen_at FROM entity WHERE id = 'e000000000001'"), "200")
    g("12 name and trait once", "update name=\(err ?? "nil")\nupdate trait=\(terr ?? "nil")\nseen_at update=ok")
    s.close()
}

// MARK: 13 local name (now keyed by an entity)
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    check("13 entity", entityInsert(s, "000000000001"), nil)
    func put(_ name: String) -> String? { fails(s, "INSERT OR REPLACE INTO local_name(entity_id, name) VALUES (?, ?)", [.text("e000000000001"), .text(name)]) }
    yes("13 empty rejected", put("") != nil)
    yes("13 33 chars rejected", put(String(repeating: "a", count: 33)) != nil)
    check("13 32 chars ok", put(String(repeating: "a", count: 32)), nil)
    check("13 one row", try? s.scalar("SELECT count(*) FROM local_name"), "1")
    yes("13 unknown entity rejected by FK", fails(s, "INSERT INTO local_name(entity_id, name) VALUES ('e0000000000ff', 'x')") != nil)
    check("13 raw delete of the entity", fails(s, "DELETE FROM entity WHERE id = 'e000000000001'"), nil)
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
    check("4 user_version", try? s.scalar("PRAGMA user_version"), "8")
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
/// A sample row for the backup cases: an entity whose trait is the tag (so "f1", "old" and "new" read back as they did) and whose name is the
/// tag with digits turned into letters (names are letters only) and a capital, id = e + the tag's hex bytes padded to 12 digits.
func addFolk(_ s: WorldStore, _ tag: String) {
    let hex = tag.utf8.map { String(format: "%02x", $0) }.joined()
    let name = "N" + String(tag.unicodeScalars.map { $0.value >= 0x30 && $0.value <= 0x39 ? Character(UnicodeScalar($0.value + 0x31)!) : Character($0) })
    try? s.execute("""
        INSERT INTO entity(id, origin, plugin, role, name, kind, look, trait, state, made_at, seen_at) VALUES (?, 'local', 'core', 'figure', ?, 'miller', '{}', ?, 'here', 1, 1)
        """, [.text("e" + hex.padding(toLength: 12, withPad: "0", startingAt: 0)), .text(name), .text(tag)])
}
/// The same sample row as it was before migration 5, for a database that is still below version 5.
func addLegacyFolk(_ s: WorldStore, _ id: String) {
    try? s.execute("INSERT INTO townsfolk(id, character, first_seen, last_seen) VALUES (?, ?, ?, ?)", [.text(id), .text("miller"), .int(1), .int(1)])
}
func folk(_ s: WorldStore) -> String { ((try? s.rows("SELECT trait FROM entity ORDER BY trait")) ?? []).compactMap { $0[0] }.joined(separator: ",") }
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
        if sqlite3_prepare_v2(h, "SELECT trait FROM entity", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW { rowsSeen = String(cString: sqlite3_column_text(st, 0)) }
        sqlite3_finalize(st)
        sqlite3_close(h)
    }
    check("16 backup user_version", ver, "8")
    check("16 backup entity row", rowsSeen, "f1")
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
let oldMigrations = Array(WorldSchema.migrations.prefix(3))   // a version 3 database: townsfolk still exists
let dayC = "20260530"   // two days after the fixed clock
do {
    let home = freshHome()
    let a = WorldStore(home: home, now: clock, migrations: oldMigrations, log: { _ in })
    _ = a.open()
    addLegacyFolk(a, "f1")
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
    addLegacyFolk(a, "f1")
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
    check("20 user_version", try? s.scalar("PRAGMA user_version"), "8")
    check("20 empty entity", try? s.scalar("SELECT count(*) FROM entity"), "0")
    check("20 log line", lines.joined(separator: ";"), "Jeb's world could not be restored, so it starts fresh")
    check("20 world.db mode", mode(home + "/world.db"), "600")
    g("20 fresh", "recovery=\(describe(s.lastRecovery))\nuser_version=2\nentity=0\nlog=\(lines.joined(separator: ";"))")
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
    check("W-M2 user_version", try? s.scalar("PRAGMA user_version"), "8")
    let t = ((try? s.rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('connector','connector_value','observed_seq') ORDER BY name")) ?? []).compactMap { $0[0] }
    check("W-M2 tables", t.joined(separator: ","), "connector,connector_value,observed_seq")
    check("W-M2 migration_log", (try? s.rows("SELECT version, at FROM migration_log ORDER BY version"))?.map { ($0[0] ?? "") + "@" + ($0[1] ?? "") }.joined(separator: ";"), "1@1780000000;2@1780000000;3@1780000000;4@1780000000;5@1780000000;6@1780000000;7@1780000000;8@1780000000")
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
    g("W-M2 fresh", "user_version=8\ntables=\(t.joined(separator: ","))\ntext into INTEGER=\(textInt != nil ? "rejected" : "ok")\nbad via=\(badVia != nil ? "rejected" : "ok")\nbad source=\(badSource != nil ? "rejected" : "ok")\nnegative numbers=\(negN != nil && negAt != nil && negFresh != nil && negChanged != nil ? "rejected" : "ok")")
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
    check("W-M2u version", try? s.scalar("PRAGMA user_version"), "8")
    let facts = (try? s.rows("SELECT plugin, kind, at, e1, n FROM raw_fact"))?.map { $0.map { $0 ?? "nil" }.joined(separator: "|") }.joined(separator: ";")
    let jobs = (try? s.rows("SELECT plugin, job, crashes FROM job_state"))?.map { $0.map { $0 ?? "nil" }.joined(separator: "|") }.joined(separator: ";")
    check("W-M2u raw_fact intact", facts, "sim|presence|1779999000|away|2")
    check("W-M2u job_state intact", jobs, "sim|presence|3")
    check("W-M2u new tables", try? s.scalar("SELECT count(*) FROM sqlite_master WHERE name IN ('connector','connector_value','observed_seq')"), "3")
    check("W-M2u log", (try? s.rows("SELECT version, at FROM migration_log ORDER BY version"))?.map { ($0[0] ?? "") + "@" + ($0[1] ?? "") }.joined(separator: ";"), "1@1780000000;2@1790000000;3@1790000000;4@1790000000;5@1790000000;6@1790000000;7@1790000000;8@1790000000")
    g("W-M2u v1 to v5", "version=8\nraw_fact=\(facts ?? "nil")\njob_state=\(jobs ?? "nil")\nmigration_log=1@1780000000;2@1790000000;3@1790000000;4@1790000000;5@1790000000;6@1790000000;7@1790000000;8@1790000000")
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
    check("WS1 version", try? s.scalar("PRAGMA user_version"), "8")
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
    try? v2.execute("INSERT INTO local_name(folk_id, name) VALUES ('t1', 'Jebbie')")
    check("WS2 v2 version", try? v2.scalar("PRAGMA user_version"), "2")
    v2.close()
    let s = WorldStore(home: home, now: { Date(timeIntervalSince1970: 1_790_000_000) })
    check("WS2 reopen", describe(s.open()), "ready")
    check("WS2 version", try? s.scalar("PRAGMA user_version"), "8")
    check("WS2 v2 rows intact", try? s.scalar("SELECT (SELECT count(*) FROM connector) || '|' || (SELECT trait FROM entity WHERE name = 'Jebbie')"), "1|jeb")
    check("WS2 slack_name exists and empty", try? s.scalar("SELECT count(*) FROM slack_name"), "0")
    check("WS2 log", try? s.scalar("SELECT at FROM migration_log WHERE version = 3"), "1790000000")
    g("WS2 v2 to v5", "version=8\nrows kept=1|jeb\nslack_name=0")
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
    check("WS7 version", try? s.scalar("PRAGMA user_version"), "8")
    let rows = ((try? s.rows("SELECT id, named_at, checked_at FROM slack_name ORDER BY id")) ?? []).map { $0.map { $0 ?? "nil" }.joined(separator: "|") }
    check("WS7 checked_at is backfilled from named_at", rows.joined(separator: " ; "), "\(chan)|1500|1500 ; \(person)|2500|2500")
    check("WS7 log", try? s.scalar("SELECT at FROM migration_log WHERE version = 4"), "1790000000")
    g("WS7 v3 to v4", "version=8\nrows=\(rows.joined(separator: " ; "))")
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

/// Entity and interpretation row counts inside a packed backup, "?" when it cannot be read.
func probeStory(_ file: String, tmp: String) -> String {
    let raw = (try? (NSData(contentsOfFile: file) ?? NSData()).decompressed(using: .lzma) as Data) ?? Data()
    fm.createFile(atPath: tmp, contents: raw)
    var h: OpaquePointer?
    var out = "?"
    if sqlite3_open_v2(tmp, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let h {
        var st: OpaquePointer?
        if sqlite3_prepare_v2(h, "SELECT (SELECT count(*) FROM entity) || ',' || (SELECT count(*) FROM interpretation)", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW { out = String(cString: sqlite3_column_text(st, 0)) }
        sqlite3_finalize(st)
        sqlite3_close(h)
    }
    return out
}
// MARK: story tables (migration 5, StoryStore, World.newWorld)
func count(_ s: WorldStore, _ table: String) -> String { (try? s.scalar("SELECT count(*) FROM \(table)")) ?? "nil" }
func rowsText(_ s: WorldStore, _ sql: String) -> String {
    ((try? s.rows(sql)) ?? []).map { $0.map { $0 ?? "nil" }.joined(separator: "|") }.joined(separator: ";")
}
let storyTableNames = ["story_meta", "entity", "entity_current", "local_name", "current", "interpretation", "plant", "story_beat", "story_beat_who", "story_log",
                       "story_thread", "story_ask", "story_want", "entity_archive"]

// W-M5 a v4 database with townsfolk and local_name rows migrates to 5
do {
    let home = freshHome()
    let v4 = WorldStore(home: home, now: clock, migrations: Array(WorldSchema.migrations.prefix(4)))
    _ = v4.open()
    func folkRow(_ id: String, _ character: String, _ first: Int, _ last: Int, dormant: Int = 0, name: String?) {
        try? v4.execute("INSERT INTO townsfolk(id, character, first_seen, last_seen, dormant) VALUES (?, ?, ?, ?, ?)", [.text(id), .text(character), .int(Int64(first)), .int(Int64(last)), .int(Int64(dormant))])
        if let name { try? v4.execute("INSERT INTO local_name(folk_id, name) VALUES (?, ?)", [.text(id), .text(name)]) }
    }
    folkRow("t1", "Miller", 100, 150, name: "Orrin")
    folkRow("t2", "baker", 200, 250, dormant: 1, name: "Wanda May")
    folkRow("t3", "smith", 300, 350, name: nil)            // no local name: skipped
    folkRow("t4", "x", 400, 450, name: "9bad")             // name does not fit: skipped
    folkRow("t5", "Old Farmer!", 500, 550, name: "orrin")  // same name as t1 ignoring case: skipped
    folkRow("t6", "1234", 600, 650, name: "Ada")           // no letters for a kind: neighbor
    check("W-M5 v4 version", try? v4.scalar("PRAGMA user_version"), "4")
    v4.close()
    var lines: [String] = []
    let s = WorldStore(home: home, now: { Date(timeIntervalSince1970: 1_790_000_000) }, migrations: Array(WorldSchema.migrations.prefix(5)), log: { lines.append($0) })   // 4 to 5 only: migrations 6 and 7 have their own cases (W-M6, W-M7)
    check("W-M5 reopen", describe(s.open()), "ready")
    check("W-M5 version", try? s.scalar("PRAGMA user_version"), "5")
    let tables = ((try? s.rows("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")) ?? []).compactMap { $0[0] }
    check("W-M5 tables", tables.joined(separator: ","), WorldSchema.tableNames.filter { $0 != "current_share" && $0 != "story_beat_who" && $0 != "entity_sprite" }.sorted().joined(separator: ","))
    check("W-M5 townsfolk gone", try? s.scalar("SELECT count(*) FROM sqlite_master WHERE name = 'townsfolk' OR name = 'townsfolk_character_once'"), "0")
    check("W-M5 old local_name gone, new one empty", try? s.scalar("SELECT group_concat(name, ',') FROM pragma_table_info('local_name')"), "entity_id,name")
    check("W-M5 local_name rows", count(s, "local_name"), "0")
    let ents = rowsText(s, "SELECT length(id), origin, plugin, role, name, kind, look, trait, state, anchor, days_seen, made_at, seen_at, gone_at FROM entity ORDER BY made_at")
    check("W-M5 entities", ents, """
        13|legacy|core|figure|Orrin|miller|{"source":"stock","grammar_v":1,"bible_v":1}|Miller|here|0|0|100|150|nil;\
        13|legacy|core|figure|Wanda May|baker|{"source":"stock","grammar_v":1,"bible_v":1}|baker|dormant|0|0|200|250|nil;\
        13|legacy|core|figure|Ada|neighbor|{"source":"stock","grammar_v":1,"bible_v":1}|1234|here|0|0|600|650|nil
        """)
    check("W-M5 ids are e plus hex", try? s.scalar("SELECT count(*) FROM entity WHERE substr(id, 1, 1) = 'e' AND substr(id, 2) NOT GLOB '*[^0-9a-f]*'"), "3")
    check("W-M5 skips logged by id only", lines.joined(separator: ";"),
          "migration 5 skipped legacy townsfolk t3: no usable name;migration 5 skipped legacy townsfolk t4: no usable name;migration 5 skipped legacy townsfolk t5: no usable name")
    check("W-M5 meta", rowsText(s, "SELECT k, v FROM story_meta WHERE k <> 'world_seed' ORDER BY k"), "bible_v|1;grammar_v|1;theme|appalachian;world_epoch|1")
    yes("W-M5 world_seed is a 64-bit number", UInt64((try? s.scalar("SELECT v FROM story_meta WHERE k = 'world_seed'")) ?? "") != nil)
    check("W-M5 log", try? s.scalar("SELECT at FROM migration_log WHERE version = 5"), "1790000000")
    g("W-M5 v4 to v5", "version=5\ntables=\(tables.joined(separator: ","))\nold tables gone=yes\nentities=3 (legacy, core, figure)\n\(ents.replacingOccurrences(of: ";", with: "\n"))\nskipped=3 (logged by id)\nmeta=\(rowsText(s, "SELECT k, v FROM story_meta WHERE k <> 'world_seed' ORDER BY k"))")
    s.close()
}

// W-M5b the CHECKs reject bad values
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    var seen: [String] = []
    func bad(_ label: String, _ error: String?) { yes("W-M5b \(label)", error != nil); seen.append("\(label)=\(error != nil ? "rejected" : "ACCEPTED")") }
    check("W-M5b good row", entityInsert(s, "000000000001"), nil)
    bad("role", entityInsert(s, "000000000002", name: "Ada", role: "robot"))
    bad("origin", entityInsert(s, "000000000002", name: "Ada", origin: "robot"))
    bad("state", entityInsert(s, "000000000002", name: "Ada", state: "asleep"))
    bad("id shape", entityInsert(s, "00000000000G", name: "Ada"))
    bad("id length", entityInsert(s, "0000000002", name: "Ada"))
    bad("name starts with a digit", entityInsert(s, "000000000002", name: "9bad"))
    bad("name too short", entityInsert(s, "000000000002", name: "A"))
    bad("name too long", entityInsert(s, "000000000002", name: "Abcdefghijklmnopqrstuvwxy"))
    bad("name with an at sign", entityInsert(s, "000000000002", name: "Ada@home"))
    bad("name with a digit", entityInsert(s, "000000000002", name: "Ada2"))
    check("W-M5b name with space, dot, quote, hyphen ok", entityInsert(s, "000000000003", name: "Mary-Jo O'Neil Jr."), nil)
    bad("kind uppercase", entityInsert(s, "000000000004", name: "Bea", kind: "Miller"))
    bad("kind empty", entityInsert(s, "000000000004", name: "Bea", kind: ""))
    bad("kind 17 chars", entityInsert(s, "000000000004", name: "Bea", kind: "abcdefghijklmnopq"))
    bad("kind with a digit", entityInsert(s, "000000000004", name: "Bea", kind: "miller2"))
    bad("trait empty", entityInsert(s, "000000000004", name: "Bea", trait: ""))
    bad("trait 49 chars", entityInsert(s, "000000000004", name: "Bea", trait: String(repeating: "t", count: 49)))
    bad("current kind", fails(s, "INSERT INTO current(id, kind, strength_milli, half_life_s, born_at, fed_at) VALUES ('c1', 'Bad Kind', 5, 10, 1, 1)"))
    bad("current strength over 1000", fails(s, "INSERT INTO current(id, kind, strength_milli, half_life_s, born_at, fed_at) VALUES ('c1', 'busy', 1001, 10, 1, 1)"))
    check("W-M5b current kind with underscore ok", fails(s, "INSERT INTO current(id, kind, strength_milli, half_life_s, born_at, fed_at) VALUES ('c1', 'busy_week', 1000, 10, 1, 1)"), nil)
    bad("text into INTEGER", fails(s, "INSERT INTO story_log(day, at, summary) VALUES ('2026-05-28', 'soon', 'x')"))
    // the Swift side refuses the same things before SQL, plus the charset rule
    let story = StoryStore(store: s)
    func throwsError(_ body: () throws -> String) -> Bool { (try? body()) == nil }
    yes("W-M5b swift name", throwsError { try story.insertEntity(origin: "director", role: "figure", name: "Ada@", kind: "miller", trait: "kind", now: fixedNow) })
    yes("W-M5b swift kind", throwsError { try story.insertEntity(origin: "director", role: "figure", name: "Ada", kind: "Miller", trait: "kind", now: fixedNow) })
    yes("W-M5b swift trait charset", throwsError { try story.insertEntity(origin: "director", role: "figure", name: "Ada", kind: "miller", trait: "see http://x.example", now: fixedNow) })
    yes("W-M5b swift trait backtick", throwsError { try story.insertEntity(origin: "director", role: "figure", name: "Ada", kind: "miller", trait: "has `tick`", now: fixedNow) })
    yes("W-M5b swift role", throwsError { try story.insertEntity(origin: "director", role: "robot", name: "Ada", kind: "miller", trait: "kind", now: fixedNow) })
    check("W-M5b swift good insert", (try? story.insertEntity(origin: "director", role: "figure", name: "Ada", kind: "miller", trait: "kind", now: fixedNow)) == nil ? "failed" : "ok", "ok")
    g("W-M5b checks", seen.joined(separator: "\n"))
    s.close()
}

// W-E1 name and trait are written once (entity), same value allowed
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    let story = StoryStore(store: s)
    let id = (try? story.insertEntity(origin: "director", role: "figure", name: "Orrin", kind: "miller", trait: "slow to anger", now: fixedNow)) ?? "none"
    let nameErr = fails(s, "UPDATE entity SET name = 'Wade' WHERE id = ?", [.text(id)])
    let traitErr = fails(s, "UPDATE entity SET trait = 'quick' WHERE id = ?", [.text(id)])
    check("W-E1 name aborted", nameErr, "name is written once")
    check("W-E1 trait aborted", traitErr, "trait is written once")
    check("W-E1 values kept", try? s.scalar("SELECT name || '/' || trait FROM entity WHERE id = ?", [.text(id)]), "Orrin/slow to anger")
    check("W-E1 same name allowed", fails(s, "UPDATE entity SET name = 'Orrin', trait = 'slow to anger' WHERE id = ?", [.text(id)]), nil)
    check("W-E1 other columns update", fails(s, "UPDATE entity SET days_seen = 3 WHERE id = ?", [.text(id)]), nil)
    g("W-E1 write once", "name update=\(nameErr ?? "nil")\ntrait update=\(traitErr ?? "nil")\nvalues kept=yes\nsame value=allowed")
    s.close()
}

// W-E2 unique ignoring case among live rows; a gone row frees the name
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    let story = StoryStore(store: s)
    let first = try? story.insertEntity(origin: "director", role: "figure", name: "Orrin", kind: "miller", trait: "a", now: fixedNow)
    check("W-E2 exact duplicate refused", (try? story.insertEntity(origin: "director", role: "figure", name: "Orrin", kind: "miller", trait: "b", now: fixedNow)) == nil ? "refused" : "ok", "refused")
    check("W-E2 other case refused", (try? story.insertEntity(origin: "director", role: "place", name: "ORRIN", kind: "mill", trait: "b", now: fixedNow)) == nil ? "refused" : "ok", "refused")
    check("W-E2 live rows", count(s, "entity"), "1")
    try? story.setState(first ?? "", "gone", now: fixedNow)
    check("W-E2 gone frees the name", (try? story.insertEntity(origin: "director", role: "figure", name: "orrin", kind: "miller", trait: "c", now: fixedNow)) == nil ? "refused" : "ok", "ok")
    check("W-E2 two rows, one live", rowsText(s, "SELECT name, state FROM entity ORDER BY state"), "Orrin|gone;orrin|new")
    check("W-E2 a second live one is refused again", (try? story.insertEntity(origin: "director", role: "figure", name: "ORRIN", kind: "miller", trait: "d", now: fixedNow)) == nil ? "refused" : "ok", "refused")
    g("W-E2 unique", "same name=refused\nother case=refused\nafter gone=ok\nrows=Orrin|gone;orrin|new")
    s.close()
}

// W-E3 state transitions are written
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    let story = StoryStore(store: s)
    let id = (try? story.insertEntity(origin: "local", role: "figure", name: "Orrin", kind: "miller", trait: "a", now: at(1000))) ?? "none"
    var trail: [String] = []
    func note() { let e = story.entity(id); trail.append("\(e?.state ?? "nil")@\(e?.seenAt ?? -1)/\(e?.goneAt.map(String.init) ?? "nil")") }
    note()
    for (state, t) in [("here", 2000), ("dormant", 3000), ("here", 4000), ("leaving", 5000), ("gone", 6000)] {
        try? story.setState(id, state, now: at(t)); note()
    }
    check("W-E3 trail", trail.joined(separator: " "), "new@1000/nil here@2000/nil dormant@3000/nil here@4000/nil leaving@5000/nil gone@6000/6000")
    check("W-E3 gone stays gone", (try? story.setState(id, "here", now: at(7000))) == nil ? "refused" : "ok", "refused")
    check("W-E3 bad state refused", (try? story.setState(id, "asleep", now: at(7000))) == nil ? "refused" : "ok", "refused")
    check("W-E3 live list is empty", String(story.liveEntities().count), "0")
    g("W-E3 states", trail.joined(separator: "\n"))
    s.close()
}

// W-E4 entity_current round trip
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    let story = StoryStore(store: s)
    let e = (try? story.insertEntity(origin: "director", role: "figure", name: "Orrin", kind: "miller", trait: "a", now: fixedNow)) ?? "none"
    let c1 = (try? story.insertCurrent(kind: "busy", strengthMilli: 800, halfLifeSeconds: 86_400, now: fixedNow)) ?? "none"
    let c2 = (try? story.insertCurrent(kind: "quiet_week", strengthMilli: 300, halfLifeSeconds: 3600, now: fixedNow)) ?? "none"
    check("W-E4 link one", (try? story.link(entity: e, current: c1, weight: 700, since: at(10))) == nil ? "failed" : "ok", "ok")
    check("W-E4 link two", (try? story.link(entity: e, current: c2, weight: 200, since: at(20))) == nil ? "failed" : "ok", "ok")
    check("W-E4 relink replaces", (try? story.link(entity: e, current: c1, weight: 900, since: at(30))) == nil ? "failed" : "ok", "ok")
    let links = story.links(of: e).map { "\($0.weight)@\($0.since)" }.sorted()
    check("W-E4 links read back", links.joined(separator: ","), "200@20,900@30")
    check("W-E4 weight over 1000 refused", (try? story.link(entity: e, current: c1, weight: 1001, since: at(40))) == nil ? "refused" : "ok", "refused")
    check("W-E4 unknown current refused by FK", (try? story.link(entity: e, current: "cffffffffffff", weight: 1, since: at(40))) == nil ? "refused" : "ok", "refused")
    check("W-E4 bad current kind refused", (try? story.insertCurrent(kind: "Busy", strengthMilli: 1, halfLifeSeconds: 1, now: fixedNow)) == nil ? "refused" : "ok", "refused")
    try? s.execute("DELETE FROM current WHERE id = ?", [.text(c2)])
    check("W-E4 deleting a current removes its links", String(story.links(of: e).count), "1")
    try? s.execute("DELETE FROM entity WHERE id = ?", [.text(e)])
    check("W-E4 deleting the entity removes the rest", count(s, "entity_current"), "0")
    g("W-E4 entity_current", "links=200@20,900@30\nheavy weight=refused\ncascades=both ways")
    s.close()
}

// W-E5 one open thread
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    let story = StoryStore(store: s)
    let t1 = try? story.openThread(title: "the honey run", now: at(100))
    check("W-E5 first opens", story.openThread()?.title, "the honey run")
    check("W-E5 second refused", (try? story.openThread(title: "the road work", now: at(200))) == nil ? "refused" : "ok", "refused")
    check("W-E5 still one open", rowsText(s, "SELECT count(*) FROM story_thread WHERE state = 'open'"), "1")
    try? story.closeThread(t1 ?? "", now: at(300))
    check("W-E5 closed", rowsText(s, "SELECT state, closed FROM story_thread"), "closed|300")
    check("W-E5 none open", story.openThread()?.title, nil)
    check("W-E5 open again after close", (try? story.openThread(title: "the road work", now: at(400))) == nil ? "refused" : "ok", "ok")
    check("W-E5 two rows, one open", rowsText(s, "SELECT state FROM story_thread ORDER BY opened"), "closed;open")
    check("W-E5 raw second open refused", fails(s, "INSERT INTO story_thread(id, title, opened, state) VALUES ('t9', 'x', 1, 'open')") == nil ? "ok" : "refused", "refused")
    g("W-E5 one open thread", "second open=refused\nafter close=ok\nrows=closed;open")
    s.close()
}

// W-E6 interpretation and plant inserts
do {
    let s = WorldStore(home: freshHome(), now: clock)
    _ = s.open()
    let story = StoryStore(store: s)
    let c = (try? story.insertCurrent(kind: "busy", strengthMilli: 500, halfLifeSeconds: 100, now: fixedNow)) ?? "none"
    let e = (try? story.insertEntity(origin: "director", role: "figure", name: "Orrin", kind: "miller", trait: "a", now: fixedNow)) ?? "none"
    let i = try? story.insertInterpretation(current: c, entity: e, gist: "a busy stretch, so honey for the road", author: "haiku", at: at(1000))
    check("W-E6 interpretation expires in 14 days", rowsText(s, "SELECT at, expires_at, author FROM interpretation WHERE id = '\(i ?? "")'"), "1000|1210600|haiku")
    check("W-E6 gist 49 chars refused", (try? story.insertInterpretation(current: c, gist: String(repeating: "g", count: 49), author: "local", at: at(1000))) == nil ? "refused" : "ok", "refused")
    check("W-E6 gist with a backtick refused", (try? story.insertInterpretation(current: c, gist: "a `quoted` gist", author: "local", at: at(1000))) == nil ? "refused" : "ok", "refused")
    check("W-E6 bad author refused", (try? story.insertInterpretation(current: c, gist: "fine", author: "robot", at: at(1000))) == nil ? "refused" : "ok", "refused")
    check("W-E6 raw wrong expiry refused", fails(s, "INSERT INTO interpretation(id, current_id, gist, author, at, expires_at) VALUES ('i9', ?, 'x', 'local', 1000, 2000)", [.text(c)]) == nil ? "ok" : "refused", "refused")
    func plant(_ payload: String, from: Int = 0, to: Int, kind: String = "weather") -> String? {
        try? story.insertPlant(author: "haiku", kind: kind, target: e, payload: payload, dueFrom: at(from), dueTo: at(to), now: at(0))
    }
    let day = 86_400
    yes("W-E6 plant window of 1 day", plant("{\"a\":1}", to: day) != nil)
    yes("W-E6 plant window of 3 days", plant("{\"a\":1}", to: 3 * day) != nil)
    yes("W-E6 plant window under 1 day refused", plant("{\"a\":1}", to: day - 1) == nil)
    yes("W-E6 plant window over 3 days refused", plant("{\"a\":1}", to: 3 * day + 1) == nil)
    let max = "{\"k\":\"" + String(repeating: "a", count: 248) + "\"}"
    check("W-E6 max payload is 256 bytes", String(max.utf8.count), "256")
    yes("W-E6 plant payload of 256 bytes", plant(max, to: day) != nil)
    yes("W-E6 plant payload of 257 bytes refused", plant("{\"k\":\"" + String(repeating: "a", count: 249) + "\"}", to: day) == nil)
    yes("W-E6 plant payload not JSON refused", plant("not json", to: day) == nil)
    yes("W-E6 plant bad kind refused", plant("{}", to: day, kind: "Bad") == nil)
    check("W-E6 raw oversize payload refused", fails(s, "INSERT INTO plant(id, author, made_at, due_from, due_to, kind, payload) VALUES ('p9', 'local', 0, 0, 86400, 'weather', ?)", [.text(String(repeating: "x", count: 257))]) == nil ? "ok" : "refused", "refused")
    check("W-E6 raw short window refused", fails(s, "INSERT INTO plant(id, author, made_at, due_from, due_to, kind, payload) VALUES ('p9', 'local', 0, 0, 100, 'weather', '{}')") == nil ? "ok" : "refused", "refused")
    check("W-E6 plants stored hidden", rowsText(s, "SELECT state, count(*) FROM plant GROUP BY state"), "hidden|3")
    g("W-E6 interpretation and plant", "interpretation expires=at+14d\ngist 49=refused\nplant window 1d=ok 3d=ok <1d=refused >3d=refused\npayload 256=ok 257=refused\nnot json=refused\nstored=hidden|3")
    s.close()
}

// W-E7 a database newer than version 8 is left alone
do {
    let home = freshHome()
    let prep = WorldStore(home: home, now: clock, migrations: [])
    _ = prep.open()
    try? prep.execute("PRAGMA user_version = 9")
    prep.close()
    let s = WorldStore(home: home, now: clock)
    check("W-E7 outcome", describe(s.open()), "tooNew(9)")
    check("W-E7 user_version unchanged", try? s.scalar("PRAGMA user_version"), "9")
    check("W-E7 no tables made", try? s.scalar("SELECT count(*) FROM sqlite_master WHERE type = 'table'"), "0")
    check("W-E7 not writable", s.isWritable ? "writable" : "read-only", "read-only")
    g("W-E7 newer than 8", "outcome=tooNew(9)\nuser_version=9\ntables=0\nwrites=rejected")
    s.close()
}

// W-M6 a v5 database with a current and entity rows migrates to 6: the share table and the two columns appear, the rows stay
do {
    let home = freshHome()
    let v5 = WorldStore(home: home, now: clock, migrations: Array(WorldSchema.migrations.prefix(5)))
    _ = v5.open()
    check("W-M6 v5 version", try? v5.scalar("PRAGMA user_version"), "5")
    check("W-M6 v5 has no current_share", try? v5.scalar("SELECT count(*) FROM sqlite_master WHERE name = 'current_share'"), "0")
    let story5 = StoryStore(store: v5)
    let e = (try? story5.insertEntity(origin: "director", role: "figure", name: "Orrin", kind: "miller", trait: "slow", now: fixedNow)) ?? "none"
    let c = (try? story5.insertCurrent(kind: "busy", strengthMilli: 800, halfLifeSeconds: 7200, now: fixedNow)) ?? "none"
    try? story5.link(entity: e, current: c, weight: 400, since: fixedNow)
    v5.close()
    var lines: [String] = []
    let s = WorldStore(home: home, now: { Date(timeIntervalSince1970: 1_790_000_000) }, migrations: Array(WorldSchema.migrations.prefix(6)), log: { lines.append($0) })
    check("W-M6 reopen", describe(s.open()), "ready")
    check("W-M6 version", try? s.scalar("PRAGMA user_version"), "6")
    check("W-M6 log", try? s.scalar("SELECT at FROM migration_log WHERE version = 6"), "1790000000")
    let tables = ((try? s.rows("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")) ?? []).compactMap { $0[0] }
    check("W-M6 tables", tables.joined(separator: ","), WorldSchema.tableNames.filter { $0 != "story_beat_who" && $0 != "entity_sprite" }.sorted().joined(separator: ","))
    check("W-M6 share table columns", try? s.scalar("SELECT group_concat(name, ',') FROM pragma_table_info('current_share')"), "current_id,source,milli")
    check("W-M6 current columns", try? s.scalar("SELECT group_concat(name, ',') FROM pragma_table_info('current')"), "id,kind,strength_milli,half_life_s,born_at,fed_at,faded_at,as_of,read_milli")
    check("W-M6 old rows kept, new columns at 0", rowsText(s, "SELECT id = '\(c)', kind, strength_milli, as_of, read_milli FROM current"), "1|busy|800|0|0")
    check("W-M6 entity and link kept", "\(count(s, "entity")),\(count(s, "entity_current"))", "1,1")
    check("W-M6 share CHECKs: a bad source and a share over 1000 are refused", "\(fails(s, "INSERT INTO current_share(current_id, source, milli) VALUES ('\(c)', 'email', 5)") != nil),\(fails(s, "INSERT INTO current_share(current_id, source, milli) VALUES ('\(c)', 'slack', 1001)") != nil)", "true,true")
    check("W-M6 read_milli over 1000 refused", fails(s, "UPDATE current SET read_milli = 1001") != nil ? "refused" : "ok", "refused")
    check("W-M6 a share goes with its current", { try? s.execute("INSERT INTO current_share(current_id, source, milli) VALUES (?, 'slack', 900)", [.text(c)]); try? s.execute("DELETE FROM current WHERE id = ?", [.text(c)]); return count(s, "current_share") }(), "0")
    check("W-M6 no migration problems logged", lines.filter { $0.contains("fail") }.joined(), "")
    g("W-M6 v5 to v6", "version=6\ntables=\(tables.joined(separator: ","))\ncurrent columns=as_of,read_milli added, existing rows at 0\nrows kept=1 entity, 1 current, 1 link\nshare CHECKs=bad source and over 1000 refused")
    s.close()
}

// W-M7 a v6 database with a beat holding who1 and who2 migrates to 7: both names land in story_beat_who in order, and the old columns stay
do {
    let home = freshHome()
    let v6 = WorldStore(home: home, now: clock, migrations: Array(WorldSchema.migrations.prefix(6)))
    _ = v6.open()
    check("W-M7 v6 version", try? v6.scalar("PRAGMA user_version"), "6")
    check("W-M7 v6 has no story_beat_who", try? v6.scalar("SELECT count(*) FROM sqlite_master WHERE name = 'story_beat_who'"), "0")
    let story6 = StoryStore(store: v6)
    let a = (try? story6.insertEntity(origin: "director", role: "figure", name: "Orrin", kind: "miller", trait: "slow", now: fixedNow)) ?? "none"
    let b = (try? story6.insertEntity(origin: "director", role: "place", name: "Spring", kind: "spring", trait: "cool", now: fixedNow)) ?? "none"
    for (id, w1, w2) in [("b0000000000b1", "'\(a)'", "'\(b)'"), ("b0000000000b2", "'\(b)'", "NULL"), ("b0000000000b3", "NULL", "NULL"), ("b0000000000b4", "'\(a)'", "'\(a)'")] {
        try? v6.execute("INSERT INTO story_beat(id, day, at, dur_s, kind, who1, who2, line, short, author) VALUES ('\(id)', '2026-05-28', 1, 10, 'meet', \(w1), \(w2), 'Orrin waves.', 'Hi', 'local')")
    }
    v6.close()
    var lines: [String] = []
    let s = WorldStore(home: home, now: { Date(timeIntervalSince1970: 1_800_000_000) }, log: { lines.append($0) })
    check("W-M7 reopen", describe(s.open()), "ready")
    check("W-M7 version", try? s.scalar("PRAGMA user_version"), "8")
    check("W-M7 log", try? s.scalar("SELECT at FROM migration_log WHERE version = 7"), "1800000000")
    check("W-M7 columns", try? s.scalar("SELECT group_concat(name, ',') FROM pragma_table_info('story_beat_who')"), "beat_id,ord,entity_id")
    check("W-M7 who1 and who2 are copied in order, once each", rowsText(s, "SELECT beat_id, ord, entity_id = '\(a)', entity_id = '\(b)' FROM story_beat_who ORDER BY beat_id, ord"),
          "b0000000000b1|0|1|0;b0000000000b1|1|0|1;b0000000000b2|0|0|1;b0000000000b4|0|1|0")
    check("W-M7 the old columns stay", try? s.scalar("SELECT count(*) FROM pragma_table_info('story_beat') WHERE name IN ('who1', 'who2')"), "2")
    check("W-M7 the same entity twice in a beat is refused", fails(s, "INSERT INTO story_beat_who(beat_id, ord, entity_id) VALUES ('b0000000000b1', 2, '\(a)')") != nil ? "refused" : "ok", "refused")
    check("W-M7 a negative position and an unknown entity are refused", "\(fails(s, "INSERT INTO story_beat_who(beat_id, ord, entity_id) VALUES ('b0000000000b3', -1, '\(a)')") != nil),\(fails(s, "INSERT INTO story_beat_who(beat_id, ord, entity_id) VALUES ('b0000000000b3', 0, 'e0000000000zz')") != nil)", "true,true")
    check("W-M7 who rows go with their beat", { try? s.execute("DELETE FROM story_beat WHERE id = 'b0000000000b1'"); return count(s, "story_beat_who") }(), "2")
    check("W-M7 no migration problems logged", lines.filter { $0.contains("fail") }.joined(), "")
    g("W-M7 v6 to v7", "version=8\nstory_beat_who=beat_id, ord, entity_id; primary key (beat_id, ord), unique (beat_id, entity_id), ord >= 0, cascade with the beat\nwho1 then who2 copied as ord 0 and 1; a repeated who2 and empty columns skipped\nwho1 and who2 stay, unread")
    s.close()
}

// CA7 WorldCanon writes and reads canon back; nameTaken answers from slack_name and live entities, ignoring case
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    let canon = WorldCanon(story: w.story)
    let t = fixedNow
    let day: TimeInterval = 86_400
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let engine = Canon(store: canon, seed: 5, theme: .appalachian, calendar: cal)

    // entities, through Canon so the name, id and lifecycle rules run on the real tables
    let a = engine.create(role: .figure, kind: "miller", trait: "slow to anger", look: "apron", now: t)
    yes("CA7 an entity is made with an id and a name from the generator", a.map { $0.id.hasPrefix("e") && $0.id.count == 13 && StoryText.isEntityName($0.name) } ?? false)
    let ent = a!
    check("CA7 stored new", rowsText(w.store, "SELECT role, kind, trait, state, anchor, days_seen, made_at, seen_at FROM entity WHERE id = '\(ent.id)'"), "figure|miller|slow to anger|new|0|0|\(Int(t.timeIntervalSince1970))|\(Int(t.timeIntervalSince1970))")
    check("CA7 the look is stored as JSON and read back as the look", "\(rowsText(w.store, "SELECT look FROM entity WHERE id = '\(ent.id)'"))|\(canon.loadEntities().first?.look ?? "?")", "{\"bible_v\":1,\"grammar_v\":1,\"source\":\"apron\"}|apron")
    // CA7' a kit entity: the stored look is the kit's grammar 2 JSON as is, and it reads back the same
    let tinkerKit = Kit(form: "person", size: "m", main: "denim", trim: "wood", parts: ["build": "stocky", "hat": "brim"])
    let kitEnt = engine.create(role: .figure, kind: "tinker", trait: "mends pots", kit: tinkerKit, now: t)!
    let storedKit = rowsText(w.store, "SELECT look FROM entity WHERE id = '\(kitEnt.id)'")
    check("CA7' a kit entity's stored look is the kit's grammar 2 JSON, unwrapped", storedKit, KitLook.encode(tinkerKit))
    check("CA7' the stored look reads back as the same kit", "\(canon.loadEntities().first { $0.id == kitEnt.id }?.look == KitLook.encode(tinkerKit))|\(engine.kit(of: kitEnt) == tinkerKit)", "true|true")
    check("CA7' the look is within the column's 2 to 512 characters", rowsText(w.store, "SELECT length(look) BETWEEN 2 AND 512 FROM entity WHERE id = '\(kitEnt.id)'"), "1")
    // CA9 a grammar 1 row (a wrapped stock id) reads as the upgraded kit, and the stored bytes stay as they were
    let oldLook = "{\"bible_v\":1,\"grammar_v\":1,\"source\":\"revenuer\"}"
    _ = try? w.story.insertEntity(origin: "local", role: "figure", name: "Old Timer", kind: "revenuer", trait: "stern", look: oldLook, id: "e00000000009a", now: t)
    let oldRead = canon.loadEntities().first { $0.id == "e00000000009a" }!
    check("CA9 a grammar 1 row reads as its stock id and upgrades to the stock kit", "\(oldRead.look)|\(engine.kit(of: oldRead) == KitUpgrade.fromGrammar1("revenuer"))", "revenuer|true")
    check("CA9 the stored row is not rewritten by a read or a save", rowsText(w.store, "SELECT look FROM entity WHERE id = 'e00000000009a'"), oldLook)
    _ = canon.saveEntity(oldRead)
    check("CA9 saving the entity again leaves the stored bytes alone", rowsText(w.store, "SELECT look FROM entity WHERE id = 'e00000000009a'"), oldLook)
    engine.see(ent.id, now: t)
    engine.see(ent.id, now: t + day)
    check("CA7 seen on two days: here, an anchor, 2 days, seen_at moved", rowsText(w.store, "SELECT state, anchor, days_seen, seen_at FROM entity WHERE id = '\(ent.id)'"), "here|1|2|\(Int(t.timeIntervalSince1970) + 86_400)")
    engine.sweep(now: t + day + 3 * day)
    check("CA7 an anchor unseen 3 days is dormant in the table", rowsText(w.store, "SELECT state, anchor FROM entity WHERE id = '\(ent.id)'"), "dormant|1")
    func farewell(_ id: String, at: Date) {   // a leaver goes only once one is planned
        engine.saveBeat(StoryBeat(id: engine.newBeatID(), day: dateKey(of: at, calendar: cal), at: at, duration: 90, kind: .farewell, who: [id], cue: .road, line: "They tip a hat and go.", short: "A hat tips.", author: .local))
    }
    let b = engine.create(role: .place, kind: "hill", trait: "windy", look: "bare", now: t)!
    engine.see(b.id, now: t)
    engine.sweep(now: t + 3 * day)
    farewell(b.id, at: t + 3 * day)
    engine.sweep(now: t + 4 * day)
    check("CA7 a non-anchor with its farewell planned goes leaving then gone, gone_at written", rowsText(w.store, "SELECT state, gone_at FROM entity WHERE id = '\(b.id)'"), "gone|\(Int(t.timeIntervalSince1970) + 4 * 86_400)")
    check("CA7 loadEntities reads both back with their lifecycle", canon.loadEntities().filter { $0.id == ent.id || $0.id == b.id }.map { "\($0.role.rawValue):\($0.state.rawValue):\($0.daysSeen):\($0.goneAt != nil)" }.sorted().joined(separator: ","), "figure:dormant:2:false,place:gone:1:true")

    // W-P1 an add-on's plugin and origin are kept; the default is core
    let addon = engine.create(role: .figure, kind: "tinker", trait: "mends pots", kit: nil, origin: .addon, plugin: "fixture", now: t)
    let plain = engine.create(role: .figure, kind: "miller", trait: "slow", kit: nil, now: t)
    func owner(_ id: String?) -> String { canon.loadEntities().first { $0.id == id }.map { "\($0.origin.rawValue)|\($0.plugin)" } ?? "none" }
    check("W-P1 an add-on entity loads back with its plugin and origin", owner(addon?.id), "addon|fixture")
    check("W-P1 an entity saved with the defaults loads as core", owner(plain?.id), "director|core")

    // currents, shares, read_milli and as_of
    let cur = Currents(seed: 3)
    cur.feed(Signal(kind: .connector, source: .slack, count: 2, at: t))
    cur.feed(Signal(kind: .lateNight, source: .sessions, count: 1, at: t + 600))
    cur.feed(Signal(kind: .connector, source: .workday, count: 1, at: t + 900))
    let busy = cur.live(now: t + 900).first { $0.kind == .busy }!
    cur.markRead(id: busy.id, at: t + 900)
    cur.link(entity: ent.id, current: busy.id, weightMilli: 700)
    let exported = cur.export()
    canon.saveCurrents(exported)
    let loaded = canon.loadCurrents()
    check("CA7 currents round trip: the export comes back equal, the dump is the same bytes", loaded == exported ? "equal" : "differs", "equal")
    let again = Currents(seed: 3)
    again.restore(loaded!)
    check("CA7 a restore from the rows dumps the same bytes", again.dump(now: t + 1200) == cur.dump(now: t + 1200) ? "same" : "differs", "same")
    check("CA7 shares rows are enum-only (current_id, source, milli)", rowsText(w.store, "SELECT source, milli FROM current_share WHERE current_id = '\(cur.live(now: t).first { $0.kind == .chatter }!.id)' ORDER BY source"), exported.currents.first { $0.id == cur.live(now: t).first { $0.kind == .chatter }!.id }!.shares.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)|\($0.value)" }.joined(separator: ";"))
    check("CA7 as_of and read_milli are stored", rowsText(w.store, "SELECT as_of, read_milli FROM current WHERE id = '\(busy.id)'"), "\(Int(busy.asOf.timeIntervalSince1970))|\(cur.current(busy.id)!.readMilli)")
    check("CA7 the id counter is kept in story_meta", try? w.store.scalar("SELECT v FROM story_meta WHERE k = 'currents_seq'"), String(exported.sequence))
    check("CA7 the private link is saved", rowsText(w.store, "SELECT entity_id = '\(ent.id)', weight FROM entity_current"), "1|700")

    // interpretations: kept after their current is dropped from the sim
    let gist = engine.interpret(current: busy.id, entity: ent.id, gist: "busy, so honey for the road", author: .haiku, now: t)
    check("CA7 interpretation stored with expiry at + 14 days", rowsText(w.store, "SELECT gist, author, at, expires_at FROM interpretation WHERE id = '\(gist?.id ?? "")'"), "busy, so honey for the road|haiku|\(Int(t.timeIntervalSince1970))|\(Int(t.timeIntervalSince1970) + 14 * 86_400)")
    check("CA7 live gists read back, expired one not", "\(engine.liveGists(now: t + 14 * day - 1).count),\(engine.liveGists(now: t + 14 * day).count)", "1,0")
    cur.restore(CurrentsExport(currents: [], links: [], sequence: exported.sequence))
    canon.saveCurrents(cur.export())
    check("CA7 a current that dropped out is deleted, except the one a gist still refers to", rowsText(w.store, "SELECT count(*), sum(id = '\(busy.id)') FROM current"), "1|1")

    // plants
    let target = engine.create(role: .thing, kind: "fiddle", trait: "old", look: "worn", now: t)!
    engine.see(target.id, now: t)
    let plant = engine.plant(author: .local, kind: "weather", target: target.id, payload: "{\"mood\":\"rain\"}", dueFrom: t + day, dueTo: t + 3 * day, now: t)!
    check("CA7 plant stored hidden", rowsText(w.store, "SELECT author, kind, payload, state, due_from, due_to FROM plant WHERE id = '\(plant.id)'"), "local|weather|{\"mood\":\"rain\"}|hidden|\(Int(t.timeIntervalSince1970) + 86_400)|\(Int(t.timeIntervalSince1970) + 3 * 86_400)")
    engine.sweep(now: t + 3 * day)
    check("CA7 the sweep sprouted it in the table", rowsText(w.store, "SELECT state FROM plant WHERE id = '\(plant.id)'"), "sprouted")
    let doomed = engine.create(role: .figure, kind: "tinker", trait: "restless", look: "cap", now: t + 10 * day)!
    engine.see(doomed.id, now: t + 10 * day)
    let p2 = engine.plant(author: .haiku, kind: "mood", target: doomed.id, payload: "{}", dueFrom: t + 20 * day, dueTo: t + 21 * day, now: t + 10 * day)!
    engine.sweep(now: t + 13 * day); farewell(doomed.id, at: t + 13 * day); engine.sweep(now: t + 14 * day)
    check("CA7 a plant whose target went gone is dropped in the table", rowsText(w.store, "SELECT state FROM plant WHERE id = '\(p2.id)'"), "dropped")
    check("CA7 inspect without spoilers has no plants; with spoilers it reads both", "\(engine.inspect(spoilers: false).plants.count),\(engine.inspect(spoilers: true).plants.count)", "0,2")

    // nameTaken
    let slackName = "Quill Hollow"
    w.syncSlackNames(picks: [(chan, "channel")], names: [chan: slackName], now: at(1000))
    check("CA7 nameTaken: a Slack name in different case", "\(canon.nameTaken("qUILL hOLLOW")),\(canon.nameTaken(slackName)),\(canon.nameTaken("Quill Gap"))", "true,true,false")
    check("CA7 nameTaken: a live entity name in different case, a gone one free", "\(canon.nameTaken(ent.name.uppercased())),\(canon.nameTaken(b.name)),\(canon.nameTaken(doomed.name.lowercased()))", "true,false,false")
    w.syncSlackNames(picks: [], names: [:], now: at(2000))   // unpicked: the row is kept with left_at set, so the name stays taken
    check("CA7 nameTaken: a Slack row that was unpicked still counts", "\(canon.nameTaken(slackName.lowercased()))", "true")
    check("CA7 the generator never lands on a stored Slack name: the engine skips it", engine.entities().allSatisfy { $0.name.lowercased() != slackName.lowercased() } ? "clear" : "clash", "clear")
    g("CA7 canon rows", "entities=figure dormant anchor 2 days; place gone with gone_at; thing and tinker made\ncurrents=export equals load, dump same bytes after restore; shares stored per source; as_of, read_milli, link, currents_seq stored\ninterpretation=expires at+14d; current kept while a gist refers to it\nplants=hidden, sprouted by sweep, dropped when target gone; inspect hides them without spoilers\nnameTaken=slack name any case yes (also after unpick), live entity yes, gone entity no")

    // CA8 beats: saved with their entities and cue, read back by day, a state change updates the row, a bad one is refused
    let beatDay = "2026-05-28"
    let beatAt = t + 3600
    let who2 = engine.create(role: .place, kind: "spring", trait: "cool and clear", look: "hand-work", now: t)!
    let beat = StoryBeat(id: "b0000000000a1", day: beatDay, at: beatAt, duration: 90, kind: .meet, who: [ent.id, who2.id], cue: .arrive, line: "Jeb met the miller by the spring.", short: "Jeb meets the miller.", author: .local)
    let early = StoryBeat(id: "b0000000000a0", day: beatDay, at: beatAt - 1200, duration: 90, kind: .moment, who: [], cue: .road, line: "A cart rattled past.", short: "A cart rattles past.", author: .local)
    check("CA8 saveBeat takes a new beat and the row holds its day, time, kind, entities, cue and state", "\(canon.saveBeat(beat))|" + rowsText(w.store, "SELECT id, day, at, dur_s, kind, who1 IS NULL AND who2 IS NULL, (SELECT group_concat(entity_id) FROM (SELECT entity_id FROM story_beat_who WHERE beat_id = story_beat.id ORDER BY ord)) = '\(ent.id),\(who2.id)', cue, line, short, author, state FROM story_beat WHERE id = 'b0000000000a1'"),
          "true|b0000000000a1|\(beatDay)|\(Int(beatAt.timeIntervalSince1970))|90|meet|1|1|arrive|Jeb met the miller by the spring.|Jeb meets the miller.|local|planned")
    _ = canon.saveBeat(early)
    check("CA8 loadBeats(day:) reads the day's beats by time then id, with their entities and cue", canon.loadBeats(day: beatDay).map { "\($0.id):\($0.kind.rawValue):\($0.cue.text):\($0.who.count):\($0.state.rawValue)" }.joined(separator: ","), "b0000000000a0:moment:road:0:planned,b0000000000a1:meet:arrive:2:planned")
    check("CA8 loadBeats equals the beat saved", canon.loadBeats(day: beatDay).last == beat ? "equal" : "differs", "equal")
    var shown = beat
    shown.state = .shown
    check("CA8 saving a known beat updates its state, the rest of the row is untouched", "\(canon.saveBeat(shown))|" + rowsText(w.store, "SELECT state, line, count(*) FROM story_beat WHERE id = 'b0000000000a1'"), "true|shown|Jeb met the miller by the spring.|1")
    check("CA8 another day has none, and an unknown entity or a too long line is refused", "\(canon.loadBeats(day: "2026-05-29").count)|\(canon.saveBeat(StoryBeat(id: "b0000000000a2", day: beatDay, at: beatAt, duration: 90, kind: .meet, who: ["e0000000000zz"], cue: .road, line: "x", short: "x", author: .local)))|\(canon.saveBeat(StoryBeat(id: "b0000000000a3", day: beatDay, at: beatAt, duration: 90, kind: .meet, who: [], cue: .road, line: String(repeating: "a", count: 141), short: "x", author: .local)))|\(rowsText(w.store, "SELECT count(*) FROM story_beat WHERE kind != 'farewell'"))", "0|false|false|2")
    var five: [String] = []
    for i in 0..<5 { if let e = engine.create(role: .figure, kind: "miller", trait: "trait \(i)", look: "apron", now: t) { five.append(e.id) } }
    let wide = StoryBeat(id: "b0000000000a7", day: "2026-05-30", at: beatAt + 300, duration: 90, kind: .setpiece, who: five, cue: .road, line: "Five met on the lane.", short: "Five meet.", author: .haiku)
    check("CA8 a beat naming 5 entities is saved and read back in order", "\(five.count)|\(canon.saveBeat(wide))|" + (canon.loadBeats(day: "2026-05-30").first { $0.id == "b0000000000a7" }?.who == five ? "same" : "differs") + "|" + rowsText(w.store, "SELECT count(*), max(ord) FROM story_beat_who WHERE beat_id = 'b0000000000a7'") + "|" + rowsText(w.store, "SELECT who1 IS NULL, who2 IS NULL FROM story_beat WHERE id = 'b0000000000a7'"), "5|true|same|5|4|1|1")
    let crowded = StoryBeat(id: "b0000000000a4", day: beatDay, at: beatAt + 600, duration: 90, kind: .setpiece, who: [], cue: .road, line: "Folks gathered on the lane.", short: "Folks gather.", author: .haiku, crowd: 3)
    check("CA8 a beat's crowd is saved and read back (3 for a crowd, 0 by default)", "\(canon.saveBeat(crowded))|" + canon.loadBeats(day: beatDay).map { "\($0.id):\($0.crowd)" }.joined(separator: ",") + "|" + rowsText(w.store, "SELECT crowd FROM story_beat WHERE id = 'b0000000000a4'"), "true|b0000000000a0:0,b0000000000a1:0,b0000000000a4:3|3")
    let freeBeat = StoryBeat(id: "b0000000000a5", day: beatDay, at: beatAt + 1200, duration: 90, kind: .moment, who: [], cue: Cue("by the creek"), line: "Folks sat by the creek.", short: "Folks sit.", author: .local)
    _ = canon.saveBeat(freeBeat)
    _ = fails(w.store, "INSERT INTO story_beat(id, day, at, dur_s, kind, cue, line, short, author, state, crowd) VALUES ('b0000000000a6', '\(beatDay)', \(Int64(beatAt.timeIntervalSince1970) + 1800), 90, 'moment', 'camp', 'Folks sat at camp.', 'Folks sit.', 'local', 'planned', 0)")
    let freeRead = canon.loadBeats(day: beatDay).filter { $0.id == "b0000000000a5" || $0.id == "b0000000000a6" }
    check("CA8 a free cue round-trips as text, and an old camp row reads back as a stay cue", freeRead.map { "\($0.cue.text):\($0.cue.slot)" }.joined(separator: ","), "by the creek:stay,camp:stay")
    g("CA8 beat rows", "saved=new beat inserted with its entity ids in order in story_beat_who (who1 and who2 left empty), cue as text, state planned; read back equal, by day, ordered by time then id\nstate=a known beat only changes state\nrefused=unknown entity (foreign key), line over 140")
    w.close()
}

// W-N1 New world
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    let story = w.story
    let e1 = (try? story.insertEntity(origin: "director", role: "figure", name: "Orrin", kind: "miller", trait: "a", now: fixedNow)) ?? "none"
    let e2 = (try? story.insertEntity(origin: "director", role: "place", name: "Honey Hill", kind: "hill", trait: "b", now: fixedNow)) ?? "none"
    let c = (try? story.insertCurrent(kind: "busy", strengthMilli: 500, halfLifeSeconds: 100, now: fixedNow)) ?? "none"
    try? w.store.execute("INSERT INTO current_share(current_id, source, milli) VALUES (?, 'slack', 500)", [.text(c)])
    try? story.link(entity: e1, current: c, weight: 5, since: fixedNow)
    _ = try? story.insertInterpretation(current: c, entity: e1, gist: "busy", author: "local", at: fixedNow)
    _ = try? story.insertPlant(author: "local", kind: "weather", target: e2, payload: "{}", dueFrom: at(1_780_000_000), dueTo: at(1_780_086_400), now: fixedNow)
    _ = try? story.openThread(title: "the honey run", now: fixedNow)
    let st = w.store
    try? st.execute("INSERT INTO local_name(entity_id, name) VALUES (?, 'Orrin the Miller')", [.text(e1)])
    try? st.execute("INSERT INTO story_beat(id, day, at, dur_s, kind, who1, line, short, author) VALUES ('b1', '2026-05-28', 1, 10, 'meet', ?, 'Orrin waves.', 'Hi', 'local')", [.text(e1)])
    try? st.execute("INSERT INTO story_beat_who(beat_id, ord, entity_id) VALUES ('b1', 0, ?)", [.text(e1)])
    try? st.execute("INSERT INTO story_log(day, at, summary) VALUES ('2026-05-28', 1, 'a quiet day')")
    try? st.execute("INSERT INTO story_ask(id, day, slot, made_at) VALUES ('a1', '2026-05-28', 'am', 1)")
    try? st.execute("INSERT INTO story_want(kind, note, first_at, last_at) VALUES ('prop', 'a honey jar', 1, 1)")
    try? st.execute("INSERT INTO entity_archive(day, role, n, summary) VALUES ('2026-05-01', 'figure', 2, 'two came and went')")
    w.syncSlackNames(picks: [(chan, "channel")], names: [chan: "general-example"], now: at(1000))
    try? st.execute("INSERT INTO raw_fact(plugin, kind, at) VALUES ('sim', 'presence', 5)")
    try? st.execute("INSERT INTO chronicle_day(day, kind, e1, n) VALUES ('2026-05-01', 'sim.presence', 'x', 3)")
    try? st.execute("INSERT INTO connector(plugin, via, state, fresh_at, changed_at) VALUES ('slack', 'host', 'x', 1, 1)")
    w.save(plugin: "sim", job: "presence", JobRecord(lastRun: nil, lastOutcome: nil, crashes: 2, parked: false, version: nil))
    w.flush()
    let seedBefore = try? st.scalar("SELECT v FROM story_meta WHERE k = 'world_seed'")
    let cleared = ["entity", "entity_current", "local_name", "current", "interpretation", "plant", "story_beat_who", "story_beat", "story_log", "story_thread", "story_ask", "story_want", "entity_archive", "current_share"]
    check("W-N1 story filled", cleared.map { count(st, $0) }.joined(separator: ","), "2,1,1,1,1,1,1,1,1,1,1,1,1,1")
    check("W-N1 epoch before", String(w.worldEpoch), "1")
    let result = w.newWorld()
    check("W-N1 result", "\(result)", "done(epoch: 2, backup: \"world-\(dayA).db.lzma\")")
    check("W-N1 story tables empty", cleared.map { count(st, $0) }.joined(separator: ","), "0,0,0,0,0,0,0,0,0,0,0,0,0,0")
    check("W-N1 epoch incremented", String(w.worldEpoch), "2")
    check("W-N1 other meta kept", rowsText(st, "SELECT k, v FROM story_meta WHERE k <> 'world_seed' ORDER BY k"), "bible_v|1;grammar_v|1;theme|appalachian;world_epoch|2")
    check("W-N1 seed kept", try? st.scalar("SELECT v FROM story_meta WHERE k = 'world_seed'"), seedBefore ?? "?")
    check("W-N1 slack names kept", w.slackNames().values.sorted().joined(separator: ","), "general-example")
    check("W-N1 facts kept", "\(count(st, "raw_fact")),\(count(st, "chronicle_day"))", "1,1")
    check("W-N1 connectors and jobs kept", "\(count(st, "connector")),\(count(st, "job_state"))", "1,1")
    check("W-N1 backup file", backupNames(home), "world-\(dayA).db.lzma")
    let probe = probeStory("\(home)/backups/world-\(dayA).db.lzma", tmp: home + "/probe.db")
    check("W-N1 backup holds the old story", probe, "2,1")
    let again = w.newWorld()
    check("W-N1 again bumps again", "\(again)", "done(epoch: 3, backup: \"world-\(dayA).db.lzma\")")
    g("W-N1 new world", "result=done(epoch: 2)\nstory tables=empty\nslack_name, raw_fact, chronicle_day, connector, job_state=kept\nseed=kept\nbackup=world-\(dayA).db.lzma holding entity,interpretation rows=\(probe)\nsecond call=epoch 3")
    w.close()
    // a backup that cannot be written stops it: nothing is cleared
    let home2 = freshHome()
    let w2 = World(home: home2, now: clock)
    _ = w2.open()
    _ = try? w2.story.insertEntity(origin: "director", role: "figure", name: "Orrin", kind: "miller", trait: "a", now: fixedNow)
    fm.createFile(atPath: home2 + "/backups", contents: Data("not a folder".utf8))
    let stopped = w2.newWorld()
    yes("W-N1 no backup, no clearing", { if case .notDone(let r) = stopped { return r.hasPrefix("backup failed") }; return false }())
    check("W-N1 entity kept", count(w2.store, "entity"), "1")
    check("W-N1 epoch unchanged", String(w2.worldEpoch), "1")
    w2.close()
    // a read-only world does nothing
    let home3 = freshHome()
    let prep = WorldStore(home: home3, now: clock, migrations: [])
    _ = prep.open(); try? prep.execute("PRAGMA user_version = 99"); prep.close()
    let w3 = World(home: home3, now: clock)
    _ = w3.open()
    yes("W-N1 read-only world refused", { if case .notDone = w3.newWorld() { return true }; return false }())
    w3.close()
    g("W-N1 refused", "backup cannot be written=notDone, story kept, epoch 1\nread-only world=notDone")
}

// W-N2: after New world the sim is attached again, so the currents it held in memory are not saved back into the new world
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    let sim = Sim(clock: ManualSimClock(now: fixedNow), config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: WorldFit())
    func kinds() -> String { w.flush(); return rowsText(w.store, "SELECT kind FROM current ORDER BY kind") }
    yes("W-N2 attached", w.attachCanon(to: sim))
    sim.ingest(.signal(Signal(kind: .quiet, source: .sessions, count: 1, at: fixedNow)))
    check("W-N2 the old current is saved", kinds(), "quiet")
    _ = w.newWorld()
    w.attachCanon(to: sim)
    sim.ingest(.signal(Signal(kind: .busyStretch, source: .sessions, count: 1, at: fixedNow)))
    check("W-N2 only the new current after New world", kinds(), "busy")
    w.close()
}

// W-T1 to W-T3: the story's storage bounds (chunk 3.12), all through World.thin
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    let st = w.store, story = w.story
    func ago(_ days: Double, _ extra: Double = 0) -> Date { fixedNow.addingTimeInterval(-days * day + extra) }
    func made(_ n: Int, _ name: String, role: String = "figure", gone: Date?) -> String {
        let id = String(format: "e%012x", n)
        _ = try? story.insertEntity(origin: "local", role: role, name: name, kind: "peddler", trait: "a", id: id, now: ago(200))
        if let gone { try? story.setState(id, "gone", now: gone) }
        return id
    }
    func beat(_ id: String, at: Date, who: [String], place: String? = nil, state: String = "shown") {
        try? story.insertBeat(StoryBeatRow(id: id, day: "2026-01-01", at: Int64(at.timeIntervalSince1970), durS: 10, kind: "meet", who: who, cue: nil,
                                           line: "A wave.", short: "Hi", author: "local", state: state, crowd: 0, placeEntity: place))
    }
    func plant(_ id: String, _ state: String, due: Date, target: String?) {
        _ = try? story.insertPlant(author: "local", kind: "mood", target: target, payload: "{}", dueFrom: due.addingTimeInterval(-day), dueTo: due, id: id, now: ago(200))
        if state != "hidden" { try? story.setPlantState(id, state) }
    }
    // Orrin goes first on the day though his id sorts second.
    let orrin = made(2, "Orrin", gone: ago(91)), bess = made(1, "Bess", gone: ago(91, 60))
    _ = made(3, "Early", gone: ago(89)); _ = made(4, "Edge", gone: ago(90))
    let sleepy = made(5, "Sleepy", gone: nil); try? story.setState(sleepy, "dormant", now: ago(150))
    let held = made(6, "Held", gone: ago(91)), spot = made(7, "Spot", role: "place", gone: ago(91))
    let hidden = made(8, "Hidden", gone: ago(91)), gisted = made(9, "Gisted", gone: ago(91))
    try? st.execute("INSERT INTO local_name(entity_id, name) VALUES (?, 'Orrin the Miller')", [.text(orrin)])
    beat("b000000000001", at: ago(91), who: [orrin, bess], state: "planned")
    beat("b000000000002", at: ago(1), who: [held], place: spot)
    beat("b000000000003", at: ago(91), who: [], state: "dropped")
    beat("b000000000004", at: ago(90), who: [])
    plant("p000000000001", "sprouted", due: ago(91), target: orrin)
    plant("p000000000002", "dropped", due: ago(91), target: nil)
    plant("p000000000003", "hidden", due: ago(120), target: hidden)
    plant("p000000000004", "sprouted", due: ago(90), target: nil)
    let c = (try? story.insertCurrent(kind: "busy", strengthMilli: 500, halfLifeSeconds: 100, now: ago(1))) ?? "none"
    _ = try? story.insertInterpretation(current: c, entity: gisted, gist: "busy", author: "local", id: "i000000000001", at: ago(1))
    try? st.execute("UPDATE interpretation SET beat_id = 'b000000000003'")
    w.thin(now: fixedNow)
    let goneDay = WorldBackupFiles.utc(ago(91), "yyyy-MM-dd")
    let archive = { rowsText(st, "SELECT day, role, n, summary FROM entity_archive ORDER BY day, role") }
    check("W-T1 old gone entities become one archive row per day and role", archive(), "\(goneDay)|figure|2|Orrin, Bess")
    check("W-T1 the entities kept: 89 and 90 days, dormant and still referenced", rowsText(st, "SELECT name FROM entity ORDER BY id"), "Early,Edge,Sleepy,Held,Spot,Hidden,Gisted".replacingOccurrences(of: ",", with: ";"))
    check("W-T1 their private names go with them", count(st, "local_name"), "0")
    check("W-T1 old beats go unless an interpretation refers to one", rowsText(st, "SELECT id FROM story_beat ORDER BY id"), "b000000000002;b000000000003;b000000000004")
    check("W-T1 the old beat's cast rows go too", rowsText(st, "SELECT beat_id FROM story_beat_who"), "b000000000002")
    check("W-T1 old finished plants go, hidden and recent ones stay", rowsText(st, "SELECT id, target_entity FROM plant ORDER BY id"), "p000000000003|\(hidden);p000000000004|nil")
    check("W-T1 nothing was rejected", "\(w.rejectedWrites)", "0")
    let all = { ["entity", "entity_archive", "story_beat", "story_beat_who", "plant", "interpretation"].map { rowsText(st, "SELECT * FROM \($0) ORDER BY 1, 2") }.joined(separator: "/") }
    let before = all()
    w.thin(now: fixedNow)
    check("W-T1 a second run changes nothing", all(), before)
    _ = made(10, "Tansy", gone: ago(91, 120))
    w.thin(now: fixedNow)
    check("W-T1 a later archive into the same day and role adds to it", archive(), "\(goneDay)|figure|3|Orrin, Bess, Tansy")
    // the summary holds as many whole names as fit in 80 characters; n counts them all
    for (i, letter) in ["a", "b", "c", "d"].enumerated() { _ = made(20 + i, "L" + String(repeating: letter, count: 23), role: "thing", gone: ago(91, Double(i))) }
    w.thin(now: fixedNow)
    check("W-T1 whole names only, up to 80 characters", rowsText(st, "SELECT n, summary FROM entity_archive WHERE role = 'thing'"),
          "4|" + ["a", "b", "c"].map { "L" + String(repeating: $0, count: 23) }.joined(separator: ", "))
    w.close()
}
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    // the first ten share a time, so the order among them is the order they were written
    for i in 1...205 { try? w.story.insertLog(day: "2026-05-28", at: at(max(i, 10)), summary: "line \(i)") }
    w.thin(now: fixedNow)
    check("W-T2 the log keeps the newest 200", rowsText(w.store, "SELECT count(*) FROM story_log") + "|" + rowsText(w.store, "SELECT summary FROM story_log ORDER BY at, rowid LIMIT 2"), "200|line 6;line 7")
    w.close()
}
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    let c = (try? w.story.insertCurrent(kind: "busy", strengthMilli: 500, halfLifeSeconds: 100, now: fixedNow)) ?? "none"
    for (id, age) in [("i000000000001", 14 * day + 1), ("i000000000002", 14 * day), ("i000000000003", 14 * day - 1)] {
        _ = try? w.story.insertInterpretation(current: c, gist: "busy", author: "local", id: id, at: fixedNow.addingTimeInterval(-age))
    }
    for (id, age) in [("a000000000001", 30 * day + 1), ("a000000000002", 30 * day), ("a000000000003", 30 * day - 1)] {
        try? w.story.insertAsk(id: id, day: "2026-04-28", slot: "am", madeAt: fixedNow.addingTimeInterval(-age))
    }
    w.thin(now: fixedNow)
    check("W-T3 expired interpretations go", rowsText(w.store, "SELECT id FROM interpretation ORDER BY id"), "i000000000003")
    check("W-T3 asks older than 30 days go", rowsText(w.store, "SELECT id FROM story_ask ORDER BY id"), "a000000000002;a000000000003")
    w.close()
}

// CU5 the story-signals adapter reads counts only: no Slack name, e1 or raw_fact text reaches a signal or the currents' bytes
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    let marker = "ZZMARK7"
    try? w.store.execute("INSERT INTO slack_name(id, kind, name, saved_at, named_at) VALUES ('C0EXAMPLE05', 'channel', ?, 1000, 1500)", [.text("chan-" + marker)])
    try? w.store.execute("INSERT INTO slack_name(id, kind, name, saved_at, named_at) VALUES ('U0EXAMPLE06', 'person', ?, 1000, 1500)", [.text(marker + " Person")])
    for (day, kind, e1, n) in [("2026-06-17", "message", "C0EXAMPLE05", 4), ("2026-06-17", "message", marker + " Person", 2), ("2026-06-17", "mention", marker, 3), ("2026-06-10", "message", marker, 9)] {
        try? w.store.execute("INSERT INTO raw_day(day, plugin, kind, e1, count, sum) VALUES (?, 'slack', ?, ?, ?, 0) ON CONFLICT(day, plugin, kind, e1) DO NOTHING", [.text(day), .text(kind), .text(e1), .int(Int64(n))])
    }
    try? w.store.execute("INSERT INTO raw_day(day, plugin, kind, e1, count, sum) VALUES ('2026-06-17', 'sim', 'inbox', '', 5, 0)")
    try? w.store.execute("INSERT INTO raw_fact(plugin, kind, at, e1, e2, n) VALUES ('slack', 'message', 1780000000, ?, ?, 1)", [.text(marker), .text(marker)])
    let signals = w.withStory { StorySignals.connectorSignals($0, sinceDay: "2026-06-17", now: fixedNow) }
    check("CU5 one connector signal per slack kind since the day, counts only, the sim's rows skipped", signals.map { "\($0.kind.rawValue):\($0.source.rawValue):\($0.count)" }.joined(separator: ","), "connector:slack:3,connector:slack:6")
    check("CU5 the signal text holds no marker", "\(signals)".contains(marker) ? "marker" : "clean", "clean")
    let currents = Currents(seed: 5)
    for s in signals { currents.feed(s) }
    let dump = currents.dump(now: fixedNow)
    yes("CU5 the dump is not empty", !dump.isEmpty && dump.contains("chatter"))
    yes("CU5 the dump holds no marker, no name and no source id", !dump.contains(marker) && !dump.contains("C0EXAMPLE05") && !dump.contains("Person") && !dump.contains("message"))
    g("CU5 story signals", "signals=\(signals.count) from slack raw_day counts only\ndump=\n\(dump)")
    w.close()
}

// A2 and A5 (chunk 3.7) the ask writer: story-ask.json holds no Slack name, no local name and nothing ranked by an entity-current link; mode 0600, ttl, row
do {
    let home = freshHome()
    let w = World(home: home, now: clock)
    _ = w.open()
    let marker = "ZZASKMARK9"
    try? w.store.execute("INSERT INTO slack_name(id, kind, name, saved_at, named_at) VALUES ('U0EXAMPLE07', 'person', ?, 1000, 1500)", [.text(marker + " Slack")])
    try? w.store.execute("INSERT INTO raw_fact(plugin, kind, at, e1, e2, n) VALUES ('slack', 'message', 1780000000, ?, ?, 1)", [.text(marker), .text(marker)])
    let older = (try? w.story.insertEntity(origin: "local", role: "figure", name: "Orrin", kind: "peddler", trait: "sells honey", now: Date(timeIntervalSince1970: 1_779_990_000))) ?? "none"
    let newer = (try? w.story.insertEntity(origin: "local", role: "figure", name: "Ada", kind: "miller", trait: "grinds corn", now: fixedNow)) ?? "none"
    try? w.store.execute("INSERT INTO local_name(entity_id, name) VALUES (?, ?)", [.text(older), .text(marker + " Local")])
    let cur = (try? w.story.insertCurrent(kind: "busy", strengthMilli: 700, halfLifeSeconds: 7200, now: fixedNow)) ?? "none"
    try? w.story.link(entity: older, current: cur, weight: 1000, since: fixedNow)   // the older entity is tied hard to the strongest current
    _ = try? w.story.insertInterpretation(current: cur, gist: "a busy stretch, so honey for the road", author: "local", at: fixedNow)
    _ = try? w.story.openThread(title: "the honey run", now: fixedNow)
    try? w.store.execute("INSERT INTO story_log(day, at, summary) VALUES ('2026-05-27', 1779900000, 'Orrin sold a jar of honey')")
    let id = w.writeStoryAsk(slot: "am", now: fixedNow)
    let path = home + "/story-ask.json"
    let text = (fm.contents(atPath: path)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    yes("A2 an ask id comes back and the file exists", id != nil && !text.isEmpty)
    yes("A2 the file holds no Slack name, local name or raw fact marker", !text.contains(marker) && !text.contains("ZZ") && !text.contains("U0EXAMPLE07"))
    yes("A2 it does hold the story's own names, gist, thread and log row", text.contains("\"Orrin\"") && text.contains("\"Ada\"") && text.contains("a busy stretch, so honey for the road")
        && text.contains("\"thread\":\"the honey run\"") && text.contains("Orrin sold a jar of honey"))
    check("A2 the cast is ranked without the entity-current link (newest seen first)", ((json["cast"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }.joined(separator: ","), "\(newer),\(older)")
    check("A5 the ask is the ask id, day, slot and ttl", "\(json["id"] as? String ?? "")|\(json["day"] as? String ?? "")|\(json["slot"] as? String ?? "")|\(json["ttl"] as? Int ?? 0)|\(json["v"] as? Int ?? 0)", "\(id ?? "nil")|2026-05-28|am|720|1")
    check("A5 the file mode is 0600", mode(path), "600")
    check("A5 the story_ask row is written", rowsText(w.store, "SELECT id, day, slot, made_at, state, tries FROM story_ask"), "\(id ?? "nil")|2026-05-28|am|1780000000|written|1")
    check("A5 the bytes end with a newline and stay within 6144", text.hasSuffix("\n") ? String(text.utf8.count <= 6144) : "no newline", "true")
    check("A5 an unknown slot writes nothing", { () -> String in
        let before = rowsText(w.store, "SELECT count(*) FROM story_ask")
        return "\(w.writeStoryAsk(slot: "noon", now: fixedNow) == nil)|\(before == rowsText(w.store, "SELECT count(*) FROM story_ask"))"
    }(), "true|true")
    let second = w.writeStoryAsk(slot: "event", now: fixedNow.addingTimeInterval(60))
    yes("A5 a second ask gets its own id and replaces the file", second != nil && second != id && (fm.contents(atPath: path).flatMap { String(data: $0, encoding: .utf8) } ?? "").contains(second ?? "?"))
    // a dev time skip runs the sim ahead of the wall clock: the file's `at` is the wall stamp (the mod's clock), the day and the row sim time
    let skipped = fixedNow.addingTimeInterval(3 * 86_400)
    let third = w.writeStoryAsk(slot: "pm", now: skipped, stamp: fixedNow)
    let thirdJSON = (fm.contents(atPath: path)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
    check("A5b a stamped ask carries the wall stamp as `at`, the sim day as `day`", "\(thirdJSON["at"] as? Int ?? 0)|\(thirdJSON["day"] as? String ?? "")", "1780000000|2026-05-31")
    check("A5b its story_ask row keeps the sim time", rowsText(w.store, "SELECT made_at FROM story_ask WHERE id = '\(third ?? "nil")'"), "1780259200")
    w.close()
    // a read-only world writes no ask
    let home2 = freshHome()
    let prep = WorldStore(home: home2, now: clock, migrations: [])
    _ = prep.open(); try? prep.execute("PRAGMA user_version = 99"); prep.close()
    let ro = World(home: home2, now: clock)
    _ = ro.open()
    yes("A5 a read-only world writes no ask and no file", ro.writeStoryAsk(slot: "am", now: fixedNow) == nil && !fm.fileExists(atPath: home2 + "/story-ask.json"))
    ro.close()
}

// R1 to R4 and R8 (chunk 3.9) the reply intake: a `story` ring is parsed strictly, matched to a written ask row, applied once and written to the
// story tables. The reply parts come from the contract fixture's own bytes (mod/tests/fixtures/story-contract.ts).
func storyLiteral(_ name: String) -> String? {
    let path = (contractPath as NSString).deletingLastPathComponent + "/story-contract.ts"
    guard let text = fm.contents(atPath: path).flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
    let lines = text.components(separatedBy: "\n")
    guard let i = lines.firstIndex(where: { $0.hasPrefix("export const \(name) =") }) else { return nil }
    let rest = lines[i].dropFirst("export const \(name) =".count).trimmingCharacters(in: .whitespaces)
    let literal = rest.isEmpty ? lines[i + 1].trimmingCharacters(in: .whitespaces) : rest
    guard literal.hasPrefix("'"), literal.hasSuffix("'") else { return nil }
    return String(literal.dropFirst().dropLast())
}
do {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let reply = storyLiteral("STORY_REPLY_CONTRACT") ?? "", newcomer = storyLiteral("STORY_REPLY_NEWCOMER") ?? "", declined = storyLiteral("STORY_DECLINED_CONTRACT") ?? ""
    yes("R0 the fixture literals are found", !reply.isEmpty && !newcomer.isEmpty && !declined.isEmpty && storyLiteral("STORY_RING_CONTRACT") != nil)
    func ring(_ entries: [String]) -> Data { Data("{\"ring\":[\(entries.joined(separator: ","))],\"v\":1}".utf8) }

    /// A world with Orrin in the cast, an ask row for `id` (written at fixedNow), and the apply seam over the world's canon.
    func fresh(askState: String = "written") -> (w: World, apply: (DirectorReply, (String) -> Bool) -> ApplyResult) {
        let w = World(home: freshHome(), now: clock)
        _ = w.open()
        _ = try? w.story.insertEntity(origin: "local", role: "figure", name: "Orrin", kind: "peddler", trait: "sells honey", id: "e0123456789ab", now: fixedNow)
        try? w.story.insertAsk(id: "a0123456789ab", day: "2026-05-28", slot: "am", madeAt: fixedNow)
        if askState != "written" { try? w.story.setAskState("a0123456789ab", askState) }
        let currents = Currents(seed: 0x4A45_4253)
        currents.feed(Signal(kind: .busyStretch, source: .sessions, count: 3, at: fixedNow))
        w.canonStore.saveCurrents(currents.export())   // a gist refers to a saved current (the sim saves its currents on every signal)
        let canon = Canon(store: w.canonStore, seed: 0x4A45_4253, theme: .appalachian, calendar: utc)
        return (w, { r, hit in Director.apply(r, canon: canon, currents: currents, fit: WorldFit(), slackHit: hit, now: fixedNow) })
    }
    func rows(_ w: World, _ sql: String) -> String { rowsText(w.store, sql) }
    let at = fixedNow.addingTimeInterval(60)

    // R1b: the parse takes every shape the mod's check passes: a newcomer with no look, a plant with no payload and no target,
    // and the mod's list caps (8 wants, interpretations and plants; 12 departs). One past a cap is still refused.
    do {
        func shaped(wants: Int, departs: Int = 0) -> Data {
            let w = (0..<wants).map { _ in "\"more honey\"" }.joined(separator: ",")
            let d = (0..<departs).map { _ in "\"e0123456789ab\"" }.joined(separator: ",")
            return ring(["{\"beats\":[{\"cue\":\"road\",\"kind\":\"meet\",\"line\":\"A tinker waves.\",\"short\":\"A wave.\",\"who\":[\"n1\"]}],\"departs\":[\(d)],\"id\":\"a0123456789ab\",\"interpretations\":[],\"newcomers\":[{\"kind\":\"tinker\",\"ref\":\"n1\",\"role\":\"figure\",\"trait\":\"mends pots\"}],\"plants\":[{\"due_days\":2,\"kind\":\"rumor\"}],\"summary\":\"A tinker.\",\"thread\":null,\"v\":1,\"wants\":[\(w)]}"])
        }
        let ok = StoryReply.parse(shaped(wants: 8, departs: 12))
        if case .reply(let r)? = ok.first {
            check("R1b no look and no payload parse to the defaults", "\(r.newcomers.first?.kit == nil ? "" : "kit")|\(r.plants.first?.payload ?? "?")|\(r.wants.count)|\(r.departs.count)", "|{}|8|12")
        } else { yes("R1b the mod-valid reply parses", false) }
        check("R1b one past the wants cap is refused", "\(StoryReply.parse(shaped(wants: 9)).count)", "0")
    }

    // R1c: a beat names any number of entities, each once.
    do {
        let ids = (0..<5).map { "e012345678\(["9a", "9b", "9c", "9d", "9e"][$0])0" }.map { String($0.prefix(13)) }
        func withWho(_ list: [String]) -> Data { ring([reply.replacingOccurrences(of: "\"who\":[\"e0123456789ab\"]", with: "\"who\":[" + list.map { "\"\($0)\"" }.joined(separator: ",") + "]")]) }
        var five = 0
        if case .reply(let r)? = StoryReply.parse(withWho(ids)).first { five = r.beats.first?.who.count ?? 0 }
        check("R1c a beat naming 5 entities parses with all 5", "\(five)", "5")
        check("R1c a beat naming one entity twice is refused", "\(StoryReply.parse(withWho([ids[0], ids[0]])).count)", "0")
    }
    // R1: the contract reply lands in the story tables and the ask row is answered.
    do {
        let (w, apply) = fresh()
        let n = w.takeStoryReplies(ring([reply]), now: at, calendar: utc, apply: apply)
        check("R1 one reply was acted on", "\(n)", "1")
        check("R1 the beat is saved for Orrin, planned, by the model", rows(w, "SELECT day, kind, who1, who2, (SELECT group_concat(entity_id) FROM story_beat_who WHERE beat_id = story_beat.id), cue, line, short, state, author FROM story_beat"),
              "2026-05-28|meet|nil|nil|e0123456789ab|road|Orrin waves Jeb down to talk about the honey run.|Honey run, Jeb?|planned|haiku")
        check("R1 the gist is kept against the busy current", rows(w, "SELECT gist, author FROM interpretation"), "a busy stretch, so honey for the road|haiku")
        check("R1 the summary is in the log", rows(w, "SELECT day, summary FROM story_log"), "2026-05-28|Orrin asks about the honey run.")
        check("R1 the thread is open", rows(w, "SELECT title, state FROM story_thread"), "the honey run|open")
        check("R1 the ask row is answered", rows(w, "SELECT state, tries FROM story_ask"), "answered|1")
        g("story reply", "beats=\(rows(w, "SELECT kind, cue, short FROM story_beat"))\nlog=\(rows(w, "SELECT summary FROM story_log"))\nask=\(rows(w, "SELECT state FROM story_ask"))")
        // R8: the same ring again changes nothing.
        let before = ["story_beat", "interpretation", "story_log", "story_thread"].map { rows(w, "SELECT count(*) FROM \($0)") }
        let again = w.takeStoryReplies(ring([reply]), now: at, calendar: utc, apply: apply)
        check("R8 the same ring twice applies once", "\(again)|" + ["story_beat", "interpretation", "story_log", "story_thread"].map { rows(w, "SELECT count(*) FROM \($0)") }.joined(separator: ","), "0|" + before.joined(separator: ","))
        w.close()
    }
    // W-T5: a reply's wants are counted in story_want.
    do {
        let (w, apply) = fresh()
        func wanting(_ id: String, _ wants: [String]) -> Data {
            ring([reply.replacingOccurrences(of: "a0123456789ab", with: id).replacingOccurrences(of: "\"wants\":[]", with: "\"wants\":[" + wants.map { "\"\($0)\"" }.joined(separator: ",") + "]")])
        }
        let saved = { rows(w, "SELECT kind, note, n, first_at, last_at FROM story_want ORDER BY rowid") }
        let t = Int(at.timeIntervalSince1970)
        let first = wanting("a0123456789ab", ["more honey", "more honey"])
        _ = w.takeStoryReplies(first, now: at, calendar: utc, apply: apply)
        check("W-T5 a want is saved once though the reply names it twice", saved(), "art|more honey|1|\(t)|\(t)")
        _ = w.takeStoryReplies(first, now: at, calendar: utc, apply: apply)
        check("W-T5 the same ring taken twice counts once", saved(), "art|more honey|1|\(t)|\(t)")
        try? w.story.insertAsk(id: "a00000000000c", day: "2026-05-28", slot: "pm", madeAt: fixedNow)
        _ = w.takeStoryReplies(wanting("a00000000000c", ["more honey"]), now: at.addingTimeInterval(60), calendar: utc, apply: apply)
        check("W-T5 a repeat in a second reply adds one and moves last_at", saved(), "art|more honey|2|\(t)|\(t + 60)")
        try? w.store.execute("INSERT INTO slack_name(id, kind, name, saved_at, named_at) VALUES ('U0EXAMPLE08', 'person', 'Pike', 1000, 1500)")
        try? w.story.insertAsk(id: "a00000000000d", day: "2026-05-28", slot: "pm", madeAt: fixedNow)
        _ = w.takeStoryReplies(wanting("a00000000000d", ["a hat for Pike", "a red barn"]), now: at.addingTimeInterval(120), calendar: utc, apply: apply)
        check("W-T5 a want holding a stored Slack name is not saved", rows(w, "SELECT note FROM story_want ORDER BY rowid"), "more honey;a red barn")
        w.close()
    }
    // R1: a newcomer is named by the generator and the beat names the new id.
    do {
        let (w, apply) = fresh()
        _ = w.takeStoryReplies(ring([newcomer]), now: at, calendar: utc, apply: apply)
        let made = rows(w, "SELECT id, name, kind, origin, look FROM entity WHERE id <> 'e0123456789ab'")
        let parts = made.components(separatedBy: "|")
        yes("R1 a newcomer is one new entity, named by the generator, origin director", parts.count == 5 && parts[1] != "tinker" && !parts[1].isEmpty && parts[2] == "tinker" && parts[3] == "director" && parts[4] == "{\"b\":2,\"g\":2,\"kit\":{\"build\":\"stocky\",\"form\":\"person\",\"hat\":\"brim\",\"main\":\"denim\",\"rests\":\"ground\",\"size\":\"m\",\"trim\":\"wood\"},\"src\":\"kit\"}")
        check("R1 the beat's who is the new id", rows(w, "SELECT entity_id FROM story_beat_who"), parts[0])
        check("R1 the plant targets the new id", rows(w, "SELECT kind, target_entity, state FROM plant"), "mood|\(parts[0])|hidden")
        check("R1 a null thread leaves no open thread", rows(w, "SELECT count(*) FROM story_thread WHERE state = 'open'"), "0")
        w.close()
    }
    // R-kit: a reply's kit is kept as the newcomer's look; an invalid kit gives a derived one (the newcomer and the beat stand); a beat's place
    // lands in place_entity; a crowd is applied whole (no per-beat count).
    do {
        let (w, apply) = fresh()
        _ = w.takeStoryReplies(ring([newcomer.replacingOccurrences(of: "\"form\":\"person\"", with: "\"form\":\"dragon\"")]), now: at, calendar: utc, apply: apply)
        let looks = rows(w, "SELECT look FROM entity WHERE id <> 'e0123456789ab'")
        yes("R-kit an invalid kit keeps the newcomer and the beat, with a derived grammar 2 kit", looks.hasPrefix("{\"b\":2,\"g\":2,\"kit\":{") && !looks.contains("dragon") && rows(w, "SELECT count(*) FROM story_beat") == "1")
        yes("R-kit the derived kit is a kit the bible admits", looks.components(separatedBy: "\"kit\":").last.map { String($0.dropLast(",\"src\":\"kit\"}".count)) }.flatMap { Kit.parse($0) } != nil)
        w.close()
    }
    do {
        let (w, apply) = fresh()
        let two = "{\"beats\":[{\"cue\":\"arrive\",\"crowd\":9,\"kind\":\"moment\",\"line\":\"A tinker settles by the hill and folk gather.\",\"place\":\"n2\",\"short\":\"Folk gather.\",\"who\":[\"n1\"]}],\"departs\":[],\"id\":\"a0123456789ab\",\"interpretations\":[],\"newcomers\":[{\"kind\":\"tinker\",\"ref\":\"n1\",\"role\":\"figure\",\"trait\":\"mends pots\"},{\"kind\":\"hill\",\"kit\":{\"base\":\"mound\",\"form\":\"ground\",\"main\":\"green\",\"size\":\"l\",\"trim\":\"dirt\"},\"ref\":\"n2\",\"role\":\"place\",\"trait\":\"windy\"}],\"plants\":[],\"summary\":\"A tinker by the hill.\",\"thread\":null,\"v\":1,\"wants\":[]}"
        _ = w.takeStoryReplies(ring([two]), now: at, calendar: utc, apply: apply)
        let hill = rows(w, "SELECT id FROM entity WHERE role = 'place'")
        check("R-kit the beat's place lands in place_entity", rows(w, "SELECT place_entity = '\(hill)', cue FROM story_beat"), "1|arrive")
        check("R-kit a crowd of 9 is kept whole", rows(w, "SELECT crowd FROM story_beat"), "9")
        yes("R-kit the place entity keeps the reply's kit", rows(w, "SELECT look FROM entity WHERE id = '\(hill)'").contains("\"base\":\"mound\""))
        w.close()
    }
    // a free cue and a crowd of 40 are taken in; the cue is stored as text
    do {
        let (w, apply) = fresh()
        let free = newcomer.replacingOccurrences(of: "{\"cue\":\"arrive\",", with: "{\"cue\":\"by the creek\",\"crowd\":40,")
        check("R-cue a free cue and a crowd of 40 are accepted", "\(w.takeStoryReplies(ring([free]), now: at, calendar: utc, apply: apply))", "1")
        check("R-cue the beat holds the free cue as text and the crowd of 40", rows(w, "SELECT cue, crowd FROM story_beat"), "by the creek|40")
        w.close()
    }
    // a bad place or crowd rejects the entry, as any wrong field does
    for (name, bad) in [("a place of the wrong shape", "\"place\":\"N2\","), ("a negative crowd", "\"crowd\":-1,"), ("a crowd past 99", "\"crowd\":100,")] {
        let (w, apply) = fresh()
        let broken = newcomer.replacingOccurrences(of: "{\"cue\":\"arrive\",", with: "{\"cue\":\"arrive\"," + bad)
        check("R-kit \(name) is refused", "\(w.takeStoryReplies(ring([broken]), now: at, calendar: utc, apply: apply))", "0")
        w.close()
    }
    // R2: unknown, stale, answered, local and declined rows are ignored.
    do {
        let (w, apply) = fresh()
        let other = reply.replacingOccurrences(of: "a0123456789ab", with: "a0123456789ac")
        check("R2 an unknown id changes nothing", "\(w.takeStoryReplies(ring([other]), now: at, calendar: utc, apply: apply))|" + rows(w, "SELECT count(*) FROM story_beat") + "|" + rows(w, "SELECT state FROM story_ask"), "0|0|written")
        w.close()
        for state in ["local", "expired", "answered", "declined"] {
            let (w2, apply2) = fresh(askState: state)
            let n = w2.takeStoryReplies(ring([reply]), now: at, calendar: utc, apply: apply2)
            check("R2 a \(state) row is not applied and keeps its state", "\(n)|" + rows(w2, "SELECT count(*) FROM story_beat") + "|" + rows(w2, "SELECT state FROM story_ask"), "0|0|\(state)")
            w2.close()
        }
        let (w3, apply3) = fresh()
        check("R2 a reply after the 15-minute deadline is ignored", "\(w3.takeStoryReplies(ring([reply]), now: fixedNow.addingTimeInterval(901), calendar: utc, apply: apply3))|" + rows(w3, "SELECT state FROM story_ask"), "0|written")
        w3.close()
    }
    // A decline marks the row declined.
    do {
        let (w, apply) = fresh()
        try? w.story.insertAsk(id: "a00000000000c", day: "2026-05-28", slot: "pm", madeAt: fixedNow)
        check("R2 a decline marks its row declined and nothing else", "\(w.takeStoryReplies(ring([declined]), now: at, calendar: utc, apply: apply))|" + rows(w, "SELECT id, state FROM story_ask ORDER BY id"), "1|a00000000000c|declined;a0123456789ab|written")
        let mixed = w.takeStoryReplies(Data(storyLiteral("STORY_RING_CONTRACT")!.utf8), now: at, calendar: utc, apply: apply)
        check("R2 the contract ring: the decline is already done, the reply is applied", "\(mixed)|" + rows(w, "SELECT state FROM story_ask ORDER BY id"), "1|declined;answered")
        w.close()
    }
    // R3: a malformed or oversize ring gives no rows, the ask stays written, and the cadence takes the slot local at +15 minutes.
    do {
        let (w, apply) = fresh()
        let pad = String(repeating: "x", count: 17_000)
        let bad: [(String, Data)] = [
            ("not json", Data("{nope".utf8)),
            ("an unknown top key", Data("{\"ring\":[],\"v\":1,\"extra\":1}".utf8)),
            ("a wrong version", Data("{\"ring\":[],\"v\":2}".utf8)),
            ("a ring of four", ring([declined, declined, declined, declined])),
            ("an oversize value", Data("{\"pad\":\"\(pad)\",\"ring\":[\(reply)],\"v\":1}".utf8)),
            ("an unknown reply key", ring([reply.replacingOccurrences(of: "\"wants\":[]", with: "\"wants\":[],\"extra\":1")])),
            ("a wrong type", ring([reply.replacingOccurrences(of: "\"summary\":\"Orrin asks about the honey run.\"", with: "\"summary\":5")])),
            ("no beats", ring([reply.replacingOccurrences(of: "\"beats\":[{", with: "\"beats\":[],\"x\":[{").replacingOccurrences(of: "\"x\"", with: "\"x2\"")])),
            ("a bad ref", ring([newcomer.replacingOccurrences(of: "\"ref\":\"n1\"", with: "\"ref\":\"n10\"")])),
        ]
        for (name, data) in bad {
            let n = w.takeStoryReplies(data, now: at, calendar: utc, apply: apply)
            check("R3 \(name) gives nothing", "\(n)|" + rows(w, "SELECT count(*) FROM story_beat") + "|" + rows(w, "SELECT state FROM story_ask"), "0|0|written")
        }
        // One bad entry beside a good one: the good one stays.
        let one = w.takeStoryReplies(ring([reply.replacingOccurrences(of: "\"v\":1,\"wants\"", with: "\"v\":1,\"wants\""), "{\"id\":\"a0123456789ad\"}", reply]), now: at, calendar: utc, apply: apply)
        check("R3 a bad entry beside a good one leaves the good one", "\(one)|" + rows(w, "SELECT state FROM story_ask"), "1|answered")
        w.close()
        // After the deadline, the director says the slot goes local.
        var cal = utc; cal.timeZone = TimeZone(identifier: "UTC")!
        let ask = AskRecord(slot: "am", at: fixedNow, tries: 1, state: .written, id: "a0123456789ab")
        let inp = CadenceInput(now: fixedNow.addingTimeInterval(900), calendar: cal, hours: (0, 24), firstActivity: nil, lastActivity: nil, asks: [ask], triggers: [], creative: true)
        check("R3 the cadence plans the slot locally at +15 minutes", "\(Director.step(inp))", "\([DirectorAction.planLocal(slot: "am", markAskID: "a0123456789ab")])")
    }
    // R4: a stored Slack name in a reply text drops that part, the rest is kept.
    do {
        let (w, apply) = fresh()
        try? w.store.execute("INSERT INTO slack_name(id, kind, name, saved_at, named_at) VALUES ('U0EXAMPLE08', 'person', 'Jeb', 1000, 1500)")
        _ = w.takeStoryReplies(ring([reply]), now: at, calendar: utc, apply: apply)
        check("R4 a beat naming a stored Slack name is not saved, and the reply is still answered", rows(w, "SELECT count(*) FROM story_beat") + "|" + rows(w, "SELECT state FROM story_ask"), "0|answered")
        check("R4 the gist and summary with no such name are kept", rows(w, "SELECT count(*) FROM interpretation") + "|" + rows(w, "SELECT summary FROM story_log"), "1|Orrin asks about the honey run.")
        let hit = StoryReply.slackHit(names: ["Pike Jones", "!!!", ""])
        yes("R4 the check is whole words, any case, and ignores empty names", hit("pike jones waved") && !hit("a pikeman jonesed") && !hit("no names here!!!"))
        w.close()
    }
}

// SP (chunk 3.17): the drawn sprite in the world: migration 8, written once with its newcomer, gone with it, and never in an ask.
do {
    let home = freshHome()
    let v7 = WorldStore(home: home, now: clock, migrations: Array(WorldSchema.migrations.prefix(7)), log: { _ in })
    _ = v7.open()
    check("W-M8 v7 has no entity_sprite", try? v7.scalar("SELECT count(*) FROM sqlite_master WHERE name = 'entity_sprite'"), "0")
    v7.close()
    let s = WorldStore(home: home, now: clockAt(1_780_000_000 + 2 * 86_400), log: { _ in })
    check("W-M8 reopen", describe(s.open()), "ready")
    check("W-M8 version", try? s.scalar("PRAGMA user_version"), "8")
    check("W-M8 columns", try? s.scalar("SELECT group_concat(name, ',') FROM pragma_table_info('entity_sprite')"), "entity_id,w,h,frames,rows,made_at,hidden")
    check("W-M8 the key is the entity", try? s.scalar("SELECT group_concat(name, ',') FROM pragma_table_info('entity_sprite') WHERE pk > 0"), "entity_id")
    check("W-M8 a backup was made first", backupNames(home), "world-20260530.db.lzma")
    check("W-M8 the backup is of version 7", probeBackup(home + "/backups/world-20260530.db.lzma", tmp: home + "/probe.db").version, "7")
    s.close()
}
do {
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    let canon = WorldCanon(story: w.story)
    func entity(_ id: String, _ name: String) -> CanonEntity {
        CanonEntity(id: id, role: .figure, name: name, kind: "tinker", trait: "mends carts", look: "hand-work", origin: .director, state: .new, madeAt: fixedNow, seenAt: fixedNow)
    }
    let first = EntitySprite(w: 6, h: 6, frames: 1, rows: Array(repeating: "kkkkkk", count: 6))
    let second = EntitySprite(w: 6, h: 6, frames: 1, rows: Array(repeating: "wwwwww", count: 6))
    let e = entity("e0123456789ab", "Orrin")
    yes("SP3 an entity and its sprite are written", canon.saveEntity(e, sprite: first))
    check("SP3 the row", rowsText(w.store, "SELECT entity_id, w, h, frames, rows, made_at, hidden FROM entity_sprite"),
          "e0123456789ab|6|6|1|[\"kkkkkk\",\"kkkkkk\",\"kkkkkk\",\"kkkkkk\",\"kkkkkk\",\"kkkkkk\"]|1780000000|0")
    yes("SP3 a second write is refused", !canon.saveEntity(e, sprite: second))
    yes("SP3 the first is kept", canon.loadSprite(entity: e.id) == first)
    yes("SP3 the pixels cannot be rewritten", fails(w.store, "UPDATE entity_sprite SET rows = '[]' WHERE entity_id = 'e0123456789ab'") != nil)
    try? w.store.execute("UPDATE entity_sprite SET hidden = 1")
    yes("SP3 the hidden flag is read back", canon.loadSprite(entity: e.id)?.hidden == true)
    yes("SP4 the setter shows it again, the picture unchanged", canon.setSpriteHidden(entity: e.id, false) && canon.loadSprite(entity: e.id) == first)
    yes("SP4 the setter hides it, through the queued store too",
        w.canonStore.setSpriteHidden(entity: e.id, true) && canon.loadSprite(entity: e.id)?.hidden == true && w.canonStore.loadSprite(entity: e.id)?.hidden == true)
    yes("SP4 an entity with no sprite has nothing to hide", !canon.setSpriteHidden(entity: "e000000000000", true))
    yes("SP3 an entity whose sprite cannot be kept is not kept either",
        !canon.saveEntity(entity("e0123456789ac", "Ada"), sprite: EntitySprite(w: 40, h: 6, frames: 1, rows: first.rows)) && w.story.entity("e0123456789ac") == nil)
    // gone long ago and unreferenced: archived, and the sprite goes with it
    try? w.story.updateEntity(e.id, state: "gone", anchor: false, daysSeen: 1, seenAt: fixedNow, goneAt: fixedNow)
    w.thin(now: fixedNow.addingTimeInterval(Double(Limits.archiveAfterDays + 1) * 86_400))
    check("SP3 archiving the entity removes its sprite", "\(count(w.store, "entity"))|\(count(w.store, "entity_sprite"))", "0|0")
    _ = canon.saveEntity(entity("e0123456789ad", "Wanda"), sprite: first)
    _ = w.newWorld()
    check("SP3 a new world holds no sprite", count(w.store, "entity_sprite"), "0")
    w.close()
}
do {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let refs = SpriteCheck.References(font: [:], palette: [0, 0xFF00_0001], colours: ["ink": 1], stock: [])
    let good = "{\"h\":6,\"rows\":[" + Array(repeating: "\"kkkkkk\"", count: 6).joined(separator: ",") + "],\"w\":6}"
    let small = "{\"h\":5,\"rows\":[],\"w\":5}"
    // One reply whose newcomers draw `sprites` (nil for none), taken into a fresh world.
    func take(_ sprites: [String?]) -> World {
        let w = World(home: freshHome(), now: clock)
        _ = w.open()
        try? w.story.insertAsk(id: "a0123456789ab", day: "2026-05-28", slot: "am", madeAt: fixedNow)
        let canon = Canon(store: w.canonStore, seed: 0x4A45_4253, theme: .appalachian, calendar: utc)
        let newcomers = sprites.enumerated().map { i, sprite in
            "{\"kind\":\"tinker\",\"ref\":\"n\(i + 1)\",\"role\":\"figure\"\(sprite.map { ",\"sprite\":\($0)" } ?? ""),\"trait\":\"mends pots\"}"
        }.joined(separator: ",")
        let reply = "{\"beats\":[{\"cue\":\"road\",\"kind\":\"meet\",\"line\":\"A tinker waves.\",\"short\":\"A wave.\",\"who\":[\"n1\"]}],\"departs\":[],\"id\":\"a0123456789ab\",\"interpretations\":[],\"newcomers\":[\(newcomers)],\"plants\":[],\"summary\":\"A tinker.\",\"thread\":null,\"v\":1,\"wants\":[]}"
        _ = w.takeStoryReplies(Data("{\"ring\":[\(reply)],\"v\":1}".utf8), now: fixedNow.addingTimeInterval(60), calendar: utc) { r, hit in
            Director.apply(r, canon: canon, currents: Currents(seed: 0x4A45_4253), fit: WorldFit(), sprites: refs, slackHit: hit, now: fixedNow)
        }
        return w
    }
    // every newcomer: "kit" for one with a kit and "+sprite" for one with a sprite
    func kept(_ w: World) -> String {
        w.story.allEntities().map { e in (e.look.contains("\"kit\"") ? "kit" : "none") + (w.canonStore.loadSprite(entity: e.id) == nil ? "" : "+sprite") }.sorted().joined(separator: ",")
    }
    check("SP2 a reply's sprite is stored with its newcomer", kept(take([good])), "kit+sprite")
    check("SP2 a rejected sprite keeps the newcomer with its kit", kept(take([small])), "kit")
    check("SP2 a sprite that is not one keeps the newcomer too", kept(take(["7"])), "kit")
    check("SP2 only the first newcomer carrying a sprite keeps one", kept(take([nil, good, good])), "kit,kit,kit+sprite")
    check("SP2 a bad first sprite still takes the claim", kept(take([small, good])), "kit,kit")

    let w = take([good])
    _ = w.writeStoryAsk(slot: "pm", now: fixedNow.addingTimeInterval(3600))
    let ask = fm.contents(atPath: w.home + "/story-ask.json").flatMap { String(data: $0, encoding: .utf8) } ?? ""
    yes("SP5 the ask names the newcomer", ask.contains("\"tinker\""))
    yes("SP5 the ask holds no sprite rows", !ask.contains("kkkkkk") && !ask.contains("sprite") && !ask.contains("\"rows\""))
    w.close()
}

// R-on (chunk 3.17): a newcomer resting on another newcomer of the same reply is stored resting on that newcomer's id.
do {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let w = World(home: freshHome(), now: clock)
    _ = w.open()
    try? w.story.insertAsk(id: "a0123456789ab", day: "2026-05-28", slot: "am", madeAt: fixedNow)
    let canon = Canon(store: w.canonStore, seed: 0x4A45_4253, theme: .appalachian, calendar: utc)
    let reply = "{\"beats\":[{\"cue\":\"road\",\"kind\":\"meet\",\"line\":\"A tinker waves.\",\"short\":\"A wave.\",\"who\":[\"n1\"]}],\"departs\":[],\"id\":\"a0123456789ab\",\"interpretations\":[],\"newcomers\":[{\"kind\":\"tinker\",\"ref\":\"n1\",\"role\":\"figure\",\"trait\":\"mends pots\"},{\"kind\":\"kettle\",\"kit\":{\"form\":\"object\",\"main\":\"copper\",\"rests\":\"on:n1\",\"size\":\"s\",\"trim\":\"grey\"},\"ref\":\"n2\",\"role\":\"thing\",\"trait\":\"whistles\"}],\"plants\":[],\"summary\":\"A tinker.\",\"thread\":null,\"v\":1,\"wants\":[]}"
    _ = w.takeStoryReplies(Data("{\"ring\":[\(reply)],\"v\":1}".utf8), now: fixedNow.addingTimeInterval(60), calendar: utc) { r, hit in
        Director.apply(r, canon: canon, currents: Currents(seed: 0x4A45_4253), fit: WorldFit(), slackHit: hit, now: fixedNow)
    }
    let all = w.story.allEntities()
    let tinker = all.first { $0.kind == "tinker" }?.id ?? "no tinker"
    let kettle = all.first { $0.kind == "kettle" }
    check("R-on the stored look rests on the resolved id", kettle?.look ?? "no kettle",
          "{\"b\":2,\"g\":2,\"kit\":{\"form\":\"object\",\"main\":\"copper\",\"rests\":\"on:\(tinker)\",\"size\":\"s\",\"trim\":\"grey\"},\"src\":\"kit\"}")
    w.close()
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
