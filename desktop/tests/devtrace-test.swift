// P5: the dev trace (desktop/src/DevTrace.swift, compiled with -D JEB_DEV_BUILD by run-devtrace-test.sh).
// argv[1] is a temp folder; every home used here is under it. The installed home is only ever compared by path, never opened.
import Foundation
import SQLite3

var failed = 0
func check(_ name: String, _ ok: Bool) { print("\(ok ? "PASS" : "FAIL")  \(name)"); if !ok { failed += 1 } }
func mode(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? NSNumber)?.intValue ?? -1 }
func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
func rows(_ path: String, _ sql: String) -> [[String]] {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_close(db) }
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(st) }
    var out: [[String]] = []
    while sqlite3_step(st) == SQLITE_ROW {
        out.append((0..<sqlite3_column_count(st)).map { sqlite3_column_text(st, $0).map { String(cString: $0) } ?? "NULL" })
    }
    return out
}

let tmp = CommandLine.arguments[1]
let dev = ["JEB_DEV": "1"]
let t0 = Date(timeIntervalSince1970: 1_780_000_000)

// off unless JEB_DEV=1
let homeOff = tmp + "/off"
try? FileManager.default.createDirectory(atPath: homeOff, withIntermediateDirectories: true)
check("P5 without JEB_DEV the trace is off", DevTrace(home: homeOff, env: [:], now: { t0 }) == nil)
check("P5 JEB_DEV=0 is off too", DevTrace(home: homeOff, env: ["JEB_DEV": "0"], now: { t0 }) == nil)
check("P5 no database file is created while off", !exists(homeOff + "/dev-trace.db"))

// on: the file, its mode and a row
let home = tmp + "/on"
try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
var clockNow = t0
var trace = DevTrace(home: home, env: dev, now: { clockNow })
check("P5 JEB_DEV=1 opens the trace", trace != nil)
let file = home + "/dev-trace.db"
check("P5 the database is <home>/dev-trace.db", DevTrace.path(home: home) == file && exists(file))
check("P5 the database file is 0600", mode(file) == 0o600)
trace?.record("ask", askID: "a0123456789ab", slot: "am", json: "{\"tries\":1}")
check("P5 a row has ts from the given clock, kind, ask id, slot and json",
      rows(file, "SELECT ts, kind, ask_id, slot, json FROM ev") == [["1780000000", "ask", "a0123456789ab", "am", "{\"tries\":1}"]])
clockNow = t0.addingTimeInterval(90)
trace?.record("ring")
check("P5 a row with no ask or slot holds NULLs and takes the clock's later time", rows(file, "SELECT ts, kind, ask_id, slot FROM ev ORDER BY rowid DESC LIMIT 1") == [["1780000090", "ring", "NULL", "NULL"]])
trace?.record("take", at: t0.addingTimeInterval(500))
check("P5 an explicit time overrides the clock", rows(file, "SELECT ts FROM ev ORDER BY rowid DESC LIMIT 1") == [["1780000500"]])
trace?.record("big", json: String(repeating: "x", count: 5000))
check("P5 an oversize json is not stored whole", (rows(file, "SELECT length(json) FROM ev ORDER BY rowid DESC LIMIT 1").first?.first.flatMap { Int($0) } ?? 99999) < 600)

// pruning: 5200 inserts leave 5000 rows, the newest
trace = nil
let home2 = tmp + "/prune"
try? FileManager.default.createDirectory(atPath: home2, withIntermediateDirectories: true)
let t2 = DevTrace(home: home2, env: dev, now: { t0 })
for i in 1...5200 { t2?.record("n", json: "{\"i\":\(i)}") }
let file2 = home2 + "/dev-trace.db"
check("P5 5200 inserts leave 5000 rows", rows(file2, "SELECT count(*) FROM ev") == [["5000"]])
check("P5 the newest rows are the ones kept", rows(file2, "SELECT json FROM ev ORDER BY rowid LIMIT 1") == [["{\"i\":201}"]] && rows(file2, "SELECT json FROM ev ORDER BY rowid DESC LIMIT 1") == [["{\"i\":5200}"]])
// pruning on open: add rows past the cap behind the trace's back, then open
var raw: OpaquePointer?
if sqlite3_open_v2(file2, &raw, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK {
    sqlite3_exec(raw, "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 300) INSERT INTO ev(ts, kind, json) SELECT 1, 'z', '{}' FROM c", nil, nil, nil)
    sqlite3_close(raw)
}
check("P5 rows past the cap are there before the next open", rows(file2, "SELECT count(*) FROM ev") == [["5300"]])
_ = DevTrace(home: home2, env: dev, now: { t0 })
check("P5 opening again prunes to 5000", rows(file2, "SELECT count(*) FROM ev") == [["5000"]])

// the installed home is refused by path, and nothing is created there
let installed = tmp + "/fake/Library/Application Support/Jeb"
let oldInstalled = tmp + "/fake/.claude/jeb-desktop"
check("P5 the installed homes are both listed", DevTrace.installedHomes(userHome: tmp + "/fake") == [installed, oldInstalled])
check("P5 the installed home is refused", DevTrace(home: installed, env: dev, now: { t0 }, installed: [installed, oldInstalled]) == nil)
check("P5 the installed home with a trailing slash and dots is refused too",
      DevTrace(home: installed + "/", env: dev, now: { t0 }, installed: [installed, oldInstalled]) == nil
      && DevTrace(home: tmp + "/fake/Library/Application Support/x/../Jeb", env: dev, now: { t0 }, installed: [installed, oldInstalled]) == nil)
check("P5 the old installed home is refused", DevTrace(home: oldInstalled, env: dev, now: { t0 }, installed: [installed, oldInstalled]) == nil)
check("P5 nothing was created in or under the installed home", !exists(tmp + "/fake"))
check("P5 a home beside it is not refused", {
    let other = tmp + "/fake2"
    try? FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
    return DevTrace(home: other, env: dev, now: { t0 }, installed: [installed, oldInstalled]) != nil
}())
check("P5 a home that does not exist is not created", DevTrace(home: tmp + "/missing", env: dev, now: { t0 }) == nil && !exists(tmp + "/missing"))
exit(failed == 0 ? 0 : 1)
