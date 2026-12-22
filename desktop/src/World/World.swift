// The world API (docs/design/connectors.md, 3.13 and 3.14): the only thing the app uses, so no SQL appears outside desktop/src/World/.
// It owns a WorldStore and its own serial queue (not the connector host's). `record` and `save` are fire-and-forget so the host never blocks;
// `load` is synchronous and runs behind any pending write. Writes are refused (and counted) when the store is not writable (tooNew, closed).
// Time comes only from the injected clock. Foundation + SQLite3 only apart from the protocols in ConnectorHost.swift.
//
// world-status.json (home, 0600) is for doctor, which reads it and never SQLite. It holds enums, integers and dates only: no path, no free text,
// no error message. Bytes are deterministic (sorted keys, fixed date formats).
//
// world-view.json (home, 0600) is the mod's summary (connectors.md 3.8), built by hand from world.db with a fixed key order. It is removed on close, when the
// store is not writable, and when it would be empty or over 4096 bytes. Failures are silent.

import Foundation

final class World: RawFactSink, JobStateStore {
    static let rawDays = 30
    static let rawDayDays = 365
    static let backupEveryDays = 1

    let store: WorldStore
    /// The story tables' SQL (StoryStore.swift). Reach it through the entry points below, which run on the world queue.
    let story: StoryStore
    private let queue = DispatchQueue(label: "jeb.world.api")
    private let now: () -> Date
    private var outcome: WorldOpenOutcome?
    private var rejected = 0
    private var viewDirty = false
    private var lastViewWrite: Date?
    /// Called on the store queue when a migration starts or ends, after the "migrating" status file is written. Set before `open`.
    /// It must not call world or store methods.
    var onMigrating: ((Bool, Int, Int) -> Void)?

    var home: String { store.home }
    var statusPath: String { store.home + "/world-status.json" }
    var viewPath: String { store.home + "/world-view.json" }

    init(home: String, now: @escaping () -> Date = Date.init, migrations: [WorldMigration] = WorldSchema.migrations,
         sources: [ImportSource] = WorldImport.sources, log: @escaping (String) -> Void = WorldImport.defaultLog) {
        self.store = WorldStore(home: home, now: now, migrations: migrations, sources: sources, log: log)
        self.story = StoryStore(store: store)
        self.now = now
        store.onMigrating = { [weak self] running, from, to in
            guard let self else { return }
            if running { self.writeMigratingStatus(from: from, to: to) }
            self.onMigrating?(running, from, to)
        }
    }

    /// Whether a migration is running. Safe from any thread, including while `open` is still running.
    var migrationState: WorldMigrationState { store.migrationState }

    /// Waits for a running migration to end, up to `timeout` seconds. Returns true when none is running.
    @discardableResult
    func waitForMigration(timeout: TimeInterval) -> Bool { store.waitForMigration(timeout: timeout) }

    /// Opens the store, then writes the status file whatever the outcome, except for `.badHome`, `.oldHome` and `.busy`, where this process
    /// may not own the folder.
    static func open(home: String, now: @escaping () -> Date = Date.init, log: @escaping (String) -> Void = WorldImport.defaultLog) -> World {
        let world = World(home: home, now: now, log: log)
        _ = world.open()
        return world
    }

    @discardableResult
    func open() -> WorldOpenOutcome {
        queue.sync {
            let result = store.open()
            outcome = result
            switch result {
            case .badHome, .oldHome, .busy: break
            default: writeStatus(); removeView()
            }
            return result
        }
    }

    func close() {
        queue.sync {
            if homeIsOwned { removeView() }
            store.close()
        }
    }

    /// Waits for every queued write. For tests and shutdown.
    func flush() { queue.sync {} }

    /// How many writes were refused because the store was not writable.
    var rejectedWrites: Int { queue.sync { rejected } }

    // MARK: RawFactSink

    func record(_ fact: RawFact) {
        queue.async { [self] in
            do {
                try store.execute("INSERT INTO raw_fact(plugin, kind, at, e1, e2, n) VALUES (?, ?, ?, ?, ?, ?)",
                                  [.text(fact.plugin), .text(fact.kind), .int(Int64(fact.at.timeIntervalSince1970)),
                                   fact.e1.map { .text($0) } ?? .null, fact.e2.map { .text($0) } ?? .null, fact.n.map { .int(Int64($0)) } ?? .null])
            } catch { rejected += 1 }
        }
    }

    // MARK: JobStateStore

    func load(plugin: String, job: String) -> JobRecord? {
        queue.sync {
            guard let rows = try? store.rows("SELECT last_run, last_outcome, crashes, parked, version FROM job_state WHERE plugin = ? AND job = ?",
                                             [.text(plugin), .text(job)]), let r = rows.first else { return nil }
            return JobRecord(lastRun: r[0].flatMap { Int64($0) }.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                             lastOutcome: r[1].flatMap { JobOutcome(rawValue: $0) },
                             crashes: r[2].flatMap { Int($0) } ?? 0,
                             parked: r[3] == "1", version: r[4])
        }
    }

    func save(plugin: String, job: String, _ record: JobRecord) {
        queue.async { [self] in
            do {
                try store.execute("""
                    INSERT INTO job_state(plugin, job, last_run, last_outcome, crashes, parked, version) VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(plugin, job) DO UPDATE SET last_run = excluded.last_run, last_outcome = excluded.last_outcome,
                        crashes = excluded.crashes, parked = excluded.parked, version = excluded.version
                    """,
                    [.text(plugin), .text(job), record.lastRun.map { .int(Int64($0.timeIntervalSince1970)) } ?? .null,
                     record.lastOutcome.map { .text($0.rawValue) } ?? .null, .int(Int64(record.crashes)), .int(record.parked ? 1 : 0), record.version.map { .text($0) } ?? .null])
                writeStatus()
            } catch { rejected += 1 }
        }
    }

    // MARK: Slack names

    /// The names of the Slack channels and people picked now, by ID. A row the owner unpicked (`left_at` set) is not listed.
    /// The saved names of the picks; with includeLeft, also of the ones unpicked since (they keep their row).
    func slackNames(includeLeft: Bool = false) -> [String: String] {
        queue.sync {
            let sql = includeLeft ? "SELECT id, name FROM slack_name" : "SELECT id, name FROM slack_name WHERE left_at IS NULL"
            guard let rows = try? store.rows(sql, []) else { return [:] }
            var out: [String: String] = [:]
            for r in rows { if let id = r[0], let name = r[1] { out[id] = name } }
            return out
        }
    }

    /// Brings `slack_name` in line with the picks, in one transaction. A picked ID with a known name is upserted and its `left_at` cleared; a
    /// picked ID without a name keeps any row it has, also with `left_at` cleared. A row whose ID is not picked gets `left_at = now` when it was
    /// NULL. Nothing is ever deleted and an unpicked row's name is not touched, so the person can leave the Jeb world later. `kind` is "channel"
    /// or "person". True when the transaction committed.
    @discardableResult
    func syncSlackNames(picks: [(id: String, kind: String)], names: [String: String], now at: Date) -> Bool {
        queue.sync {
            let t = Int64(at.timeIntervalSince1970)
            func fits(_ s: String) -> Bool { (1...80).contains(s.unicodeScalars.count) }
            do {
                try store.transaction { db in
                    var picked = Set<String>()
                    for pick in picks where (9...15).contains(pick.id.utf8.count) && ["channel", "person"].contains(pick.kind) {
                        picked.insert(pick.id)
                        if let name = names[pick.id], fits(name) {
                            try db.exec("""
                                INSERT INTO slack_name(id, kind, name, saved_at, named_at, checked_at, left_at) VALUES (?, ?, ?, ?, ?, ?, NULL)
                                ON CONFLICT(id) DO UPDATE SET kind = excluded.kind, name = excluded.name, left_at = NULL,
                                    named_at = CASE WHEN name IS NOT excluded.name THEN excluded.named_at ELSE named_at END,
                                    checked_at = CASE WHEN name IS NOT excluded.name THEN excluded.checked_at ELSE checked_at END
                                """, [.text(pick.id), .text(pick.kind), .text(name), .int(t), .int(t), .int(t)])
                        } else {
                            try db.exec("UPDATE slack_name SET left_at = NULL WHERE id = ?", [.text(pick.id)])
                        }
                    }
                    let current = try db.rows("SELECT id FROM slack_name WHERE left_at IS NULL", [])
                    for row in current { if let id = row[0], !picked.contains(id) {
                        try db.exec("UPDATE slack_name SET left_at = ? WHERE id = ? AND left_at IS NULL", [.int(t), .text(id)])
                    } }
                }
                return true
            } catch { rejected += 1; return false }
        }
    }

    /// When each saved name (left rows too) was last confirmed against Slack, by ID.
    func slackNameChecks() -> [String: Date] {
        queue.sync {
            guard let rows = try? store.rows("SELECT id, checked_at FROM slack_name", []) else { return [:] }
            var out: [String: Date] = [:]
            for r in rows { if let id = r[0], let at = r[1].flatMap({ Int64($0) }) { out[id] = Date(timeIntervalSince1970: TimeInterval(at)) } }
            return out
        }
    }

    /// Records that Slack just reported these names (ID to name). Only saved rows are touched, nothing is inserted: `checked_at` moves to `now`, and
    /// when the name changed the row takes the new name and `named_at` too. A name that does not fit is skipped. True when the transaction committed.
    @discardableResult
    func stampSlackNames(_ found: [String: String], now at: Date) -> Bool {
        queue.sync {
            let t = Int64(at.timeIntervalSince1970)
            do {
                try store.transaction { db in
                    for (id, name) in found where (1...80).contains(name.unicodeScalars.count) {
                        try db.exec("""
                            UPDATE slack_name SET checked_at = ?,
                                named_at = CASE WHEN name IS NOT ? THEN ? ELSE named_at END,
                                name = ?
                            WHERE id = ?
                            """, [.int(t), .text(name), .int(t), .text(name), .text(id)])
                    }
                }
                return true
            } catch { rejected += 1; return false }
        }
    }

    // MARK: Story

    /// Runs `body` on the world queue, behind any pending write, with the story store.
    func withStory<T>(_ body: (StoryStore) throws -> T) rethrows -> T { try queue.sync { try body(story) } }

    /// The live entities (not gone), oldest first.
    func liveEntities() -> [StoryEntity] { queue.sync { story.liveEntities() } }

    /// The world epoch: 1 for a world's first life, up by one for each New world. 0 when the store has no story meta (not writable or closed).
    var worldEpoch: Int { queue.sync { story.worldEpoch } }

    /// What New world did, for the menu's log and the test.
    enum NewWorldResult: Equatable { case done(epoch: Int, backup: String), notDone(reason: String) }

    /// Starts a new world: takes a backup first (and stops when it cannot), then in ONE transaction empties the story tables and bumps `world_epoch`.
    /// Slack names, raw and chronicle facts, connectors and job state are kept; Jeb, Blue and the farm live in the mod store and are untouched.
    @discardableResult
    func newWorld() -> NewWorldResult {
        queue.sync {
            guard store.isWritable else { rejected += 1; return .notDone(reason: "the world is not writable") }
            let file: String
            switch store.backup() {
            case .done(let name): file = name
            case .failed(let reason): writeStatus(); return .notDone(reason: "backup failed: \(reason)")
            }
            writeStatus()
            do {
                try store.transaction { db in try StoryStore.clearWorld(db) }
                return .done(epoch: story.worldEpoch, backup: file)
            } catch { rejected += 1; return .notDone(reason: "could not clear the story") }
        }
    }

    // MARK: Thinning

    /// Two separate transactions, so a failure in one neither undoes nor skips the other: raw facts older than 30 days fold into raw_day and
    /// raw_day rows older than 365 days into chronicle_day (never deleted from), then `StoryStore.thinStory` bounds the story tables. Safe to run again.
    func thin(now at: Date) {
        queue.sync {
            let t = Int64(at.timeIntervalSince1970)
            let factCutoff = t - Int64(Self.rawDays) * 86_400
            let dayCutoff = t - Int64(Self.rawDayDays) * 86_400
            do {
                try store.transaction { db in
                    try db.exec("""
                        INSERT INTO raw_day(day, plugin, kind, e1, count, sum)
                        SELECT date(at, 'unixepoch'), plugin, kind, coalesce(e1, ''), count(*), sum(coalesce(n, 0))
                        FROM raw_fact WHERE at < ? GROUP BY 1, 2, 3, 4
                        ON CONFLICT(day, plugin, kind, e1) DO UPDATE SET count = count + excluded.count, sum = sum + excluded.sum
                        """, [.int(factCutoff)])
                    try db.exec("DELETE FROM raw_fact WHERE at < ?", [.int(factCutoff)])
                    try db.exec("""
                        INSERT INTO chronicle_day(day, kind, e1, n)
                        SELECT day, plugin || '.' || kind, e1, sum(count) FROM raw_day WHERE day < date(?, 'unixepoch') GROUP BY 1, 2, 3
                        ON CONFLICT(day, kind, e1) DO UPDATE SET n = n + excluded.n
                        """, [.int(dayCutoff)])
                    try db.exec("DELETE FROM raw_day WHERE day < date(?, 'unixepoch')", [.int(dayCutoff)])
                }
            } catch { rejected += 1 }
            do { try story.thinStory(now: at) } catch { rejected += 1 }
            writeStatus()
        }
    }

    // MARK: Backups

    /// True when there is no backup, or the newest is a day or more old by the date in its name.
    func backupDue(now at: Date) -> Bool {
        guard let newest = WorldBackupFiles.list(home).first else { return true }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let start = f.date(from: WorldBackupFiles.day(ofBackup: newest)) else { return true }
        return at.timeIntervalSince(start) >= TimeInterval(Self.backupEveryDays) * 86_400
    }

    @discardableResult
    func backup() -> WorldBackupResult {
        queue.sync {
            let result = store.backup()
            writeStatus()
            return result
        }
    }

    // MARK: Status file

    private struct Status: Encodable {
        var v = 1
        var state: String
        var schema: Int?
        var found: Int?
        var check: String
        var recovery: String
        var restoredFrom: String?
        var lastBackup: String?
        var `import`: String
        var importedAt: String?
        var skipped: [String]
        var parkedJobs: [String]
        var at: String

        // encode, not encodeIfPresent: an absent value is an explicit null
        enum CodingKeys: String, CodingKey { case v, state, schema, found, check, recovery, restoredFrom, lastBackup, `import`, importedAt, skipped, parkedJobs, at }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(v, forKey: .v)
            try c.encode(state, forKey: .state)
            try c.encode(schema, forKey: .schema)
            try c.encode(found, forKey: .found)
            try c.encode(check, forKey: .check)
            try c.encode(recovery, forKey: .recovery)
            try c.encode(restoredFrom, forKey: .restoredFrom)
            try c.encode(lastBackup, forKey: .lastBackup)
            try c.encode(`import`, forKey: .import)
            try c.encode(importedAt, forKey: .importedAt)
            try c.encode(skipped, forKey: .skipped)
            try c.encode(parkedJobs, forKey: .parkedJobs)
            try c.encode(at, forKey: .at)
        }
    }

    private static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }

    /// Runs synchronously on the store queue as a migration starts. It cannot use `writeStatus`, which reads through the
    /// store queue and would deadlock. `open` overwrites this with the real outcome. Silent on failure.
    private func writeMigratingStatus(from: Int, to: Int) {
        guard homeIsOwned else { return }
        let status = Status(
            state: "migrating", schema: to, found: from,
            check: store.quickCheckResult.isEmpty ? "none" : (store.quickCheckResult == "ok" ? "ok" : "failed"),
            recovery: "none", restoredFrom: nil,
            lastBackup: WorldBackupFiles.list(home).first.map { WorldBackupFiles.day(ofBackup: $0) },
            import: "notStarted", importedAt: nil, skipped: [], parkedJobs: [], at: Self.iso(now()))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(status) else { return }
        _ = writePrivate(path: statusPath, data: data)
    }

    /// Runs on the world queue. Silent on any failure: the status file is a convenience for doctor.
    private func writeStatus() {
        guard let outcome, home.hasPrefix("/"), !home.hasSuffix(".claude/jeb-desktop"), !home.hasSuffix(".claude/jeb-desktop/") else { return }
        let state: String, found: Int?
        switch outcome {
        case .ready: state = "ready"; found = nil
        case .tooNew(let f): state = "tooNew"; found = f
        case .cannotOpen: state = "cannotOpen"; found = nil
        case .sqliteTooOld: state = "sqliteTooOld"; found = nil
        case .busy: state = "busy"; found = nil
        case .badHome: state = "badHome"; found = nil
        case .oldHome: state = "oldHome"; found = nil
        case .migrationFailed: state = "migrationFailed"; found = nil
        }
        let schema = (try? store.scalar("PRAGMA user_version")).flatMap { $0 }.flatMap { Int($0) }
        let quick = store.quickCheckResult
        var recovery = "none"
        var restoredFrom: String?
        switch store.lastRecovery {
        case .none: break
        case .restored(let day): recovery = "restored"; restoredFrom = day
        case .fresh: recovery = "fresh"
        }
        let imports = (try? store.rows("SELECT source, outcome, at FROM import_log ORDER BY source")) ?? []
        let importedAt = imports.compactMap { $0[2].flatMap { Int64($0) } }.min()
        let status = Status(
            state: state, schema: schema, found: found,
            check: quick.isEmpty ? "none" : (quick == "ok" ? "ok" : "failed"),
            recovery: recovery, restoredFrom: restoredFrom,
            lastBackup: WorldBackupFiles.list(home).first.map { WorldBackupFiles.day(ofBackup: $0) },
            import: imports.isEmpty ? "notStarted" : "done",
            importedAt: importedAt.map { Self.iso(Date(timeIntervalSince1970: TimeInterval($0))) },
            skipped: imports.filter { $0[1] == "skipped" }.compactMap { $0[0] }.sorted(),
            parkedJobs: ((try? store.rows("SELECT DISTINCT plugin FROM job_state WHERE parked = 1 ORDER BY plugin")) ?? []).compactMap { $0[0] },
            at: Self.iso(now()))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(status) else { return }
        _ = writePrivate(path: statusPath, data: data)
    }

    // MARK: World view file

    /// Marks the view as changed; the next tick after 60 s writes it.
    func markViewDirty() { queue.async { [self] in viewDirty = true } }

    /// Called every minute. Writes when dirty and 60 s since the last write, or as a heartbeat after 300 s; removes the file when the store is not writable.
    func tickView() {
        queue.async { [self] in
            guard homeIsOwned else { return }
            guard outcome == .ready else { removeView(); return }
            let t = now()
            let since = lastViewWrite.map { t.timeIntervalSince($0) }
            // A negative gap means the clock stepped backward: write now. The slack lets a timer that fires a little late still hit the cadence.
            guard let since, since >= 0 else { writeView(started: t); return }
            if (viewDirty && since >= Self.viewMinGap - Self.viewSlack) || since >= Self.viewHeartbeat - Self.viewSlack { writeView(started: t) }
        }
    }

    /// For a state change: writes at once, whatever the timers say.
    func writeViewNow() {
        queue.async { [self] in
            guard homeIsOwned else { return }
            if outcome == .ready { writeView() } else { removeView() }
        }
    }

    static let viewMinGap = 60.0
    static let viewHeartbeat = 300.0
    static let viewSlack = 5.0
    private static let viewMaxInt: Int64 = 9_007_199_254_740_991   // the largest integer the plugin's reader accepts
    private static let viewConnectorWindow: Int64 = 7 * 86_400
    private static let viewKindWindow: Int64 = 86_400
    private static let viewMaxConnectors = 8
    private static let viewMaxBytes = 4096

    /// The same home guard writeStatus uses.
    /// It also leaves the file alone for `.badHome`, `.oldHome` and `.busy`, where another process may own it.
    var homeIsOwned: Bool {
        switch outcome {
        case .badHome, .oldHome, .busy: return false
        default: return home.hasPrefix("/") && !home.hasSuffix(".claude/jeb-desktop") && !home.hasSuffix(".claude/jeb-desktop/")
        }
    }

    private func removeView() {
        guard homeIsOwned else { return }
        try? FileManager.default.removeItem(atPath: viewPath)
        viewDirty = false
        lastViewWrite = nil
    }

    private static func isName(_ s: String) -> Bool {
        (1...64).contains(s.utf8.count) && s.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2D }
    }

    private static func isEnum(_ s: String) -> Bool {
        (1...64).contains(s.utf8.count) && s.utf8.allSatisfy { $0 >= 0x20 && $0 <= 0x7E && $0 != 0x22 && $0 != 0x5C }
    }

    /// Runs on the world queue. Builds the view from world.db only; no eligible connector or over 4096 bytes removes the file. Silent on failure.
    /// `started` is when the tick began; the cadence is measured from it, not from the end of the queries.
    private func writeView(started: Date? = nil) {
        let start = started ?? now()
        let t = Int64(start.timeIntervalSince1970)
        guard let connectors = try? store.rows("SELECT plugin, via, fresh_at FROM connector WHERE fresh_at >= ?", [.int(t - Self.viewConnectorWindow)]),
              let values = try? store.rows("SELECT plugin, kind, source, e1, n, at FROM connector_value WHERE at >= ?", [.int(t - Self.viewKindWindow)]) else {
            removeView(); return
        }
        struct Entry { var at: Int64; var rank: Int; var e: String?; var n: Int64? }
        let rank = ["observe": 0, "serve": 1, "job": 2]
        let range = 0...Self.viewMaxInt
        // The winning row per (plugin, kind) comes first: newest at, then observe over serve over job.
        var best: [String: [String: Entry]] = [:]
        for r in values {
            guard let plugin = r[0], let kind = r[1], let source = r[2], let at = r[5].flatMap({ Int64($0) }), Self.isName(kind) else { continue }
            let entry = Entry(at: at, rank: rank[source] ?? 9, e: r[3], n: r[4].flatMap { Int64($0) })
            if let old = best[plugin]?[kind], (old.at, -old.rank) >= (entry.at, -entry.rank) { continue }
            best[plugin, default: [:]][kind] = entry
        }
        // A winner with a bad e, a secret-shaped e or an out-of-range number drops the kind; an older row never takes its place.
        for (plugin, kinds) in best {
            best[plugin] = kinds.filter { _, v in
                if let e = v.e, !Self.isEnum(e) || Sanitize.hasTokenShape(Array(e.utf8)) { return false }
                return range.contains(v.at) && (v.n.map { range.contains($0) } ?? true)
            }
        }
        let eligible = connectors.compactMap { r -> (plugin: String, via: String, seen: Int64)? in
            guard let plugin = r[0], let via = r[1], let seen = r[2].flatMap({ Int64($0) }), range.contains(seen), Self.isName(plugin), via == "host" || via == "observe" else { return nil }
            return (plugin, via, seen)
        }
        let kept = eligible.sorted { ($0.seen, $1.plugin) > ($1.seen, $0.plugin) }.prefix(Self.viewMaxConnectors).sorted { $0.plugin < $1.plugin }
        guard !kept.isEmpty else { removeView(); return }
        var out = "{\"v\":1,\"at\":\(t),\"ttl\":600,\"connectors\":{"
        out += kept.map { c in
            let kinds = (best[c.plugin] ?? [:]).sorted { $0.key < $1.key }.map { kind, e -> String in
                var parts: [String] = []
                if let v = e.e { parts.append("\"e\":\"\(v)\"") }
                if let n = e.n { parts.append("\"n\":\(n)") }
                parts.append("\"at\":\(e.at)")
                return "\"\(kind)\":{\(parts.joined(separator: ","))}"
            }
            return "\"\(c.plugin)\":{\"via\":\"\(c.via)\",\"seen\":\(c.seen),\"kinds\":{\(kinds.joined(separator: ","))}}"
        }.joined(separator: ",")
        out += "}}\n"
        let data = Data(out.utf8)
        guard data.count <= Self.viewMaxBytes else { removeView(); return }
        viewDirty = false
        lastViewWrite = start
        if !writePrivate(path: viewPath, data: data) { removeView() }   // no view is better than a stale one; the next tick retries
    }
}

/// Writes `data` to a temp file at 0600 and renames it into place; removes the temp file on failure. Returns whether the file is in place.
@discardableResult
func writePrivate(path: String, data: Data) -> Bool {
    let tmp = path + ".tmp"
    try? FileManager.default.removeItem(atPath: tmp)
    guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
    chmod(tmp, 0o600)
    if rename(tmp, path) != 0 { try? FileManager.default.removeItem(atPath: tmp); return false }
    return true
}
