// The world API (docs/design/connectors.md, 3.13 and 3.14): the only thing the app uses, so no SQL appears outside desktop/src/World/.
// It owns a WorldStore and its own serial queue (not the connector host's). `record` and `save` are fire-and-forget so the host never blocks;
// `load` is synchronous and runs behind any pending write. Writes are refused (and counted) when the store is not writable (tooNew, closed).
// Time comes only from the injected clock. Foundation + SQLite3 only apart from the protocols in ConnectorHost.swift.
//
// world-status.json (home, 0600) is for doctor, which reads it and never SQLite. It holds enums, integers and dates only: no path, no free text,
// no error message. Bytes are deterministic (sorted keys, fixed date formats).

import Foundation

final class World: RawFactSink, JobStateStore {
    static let rawDays = 30
    static let rawDayDays = 365
    static let backupEveryDays = 7

    let store: WorldStore
    private let queue = DispatchQueue(label: "jeb.world.api")
    private let now: () -> Date
    private var outcome: WorldOpenOutcome?
    private var rejected = 0

    var home: String { store.home }
    var statusPath: String { store.home + "/world-status.json" }

    init(home: String, now: @escaping () -> Date = Date.init, migrations: [WorldMigration] = WorldSchema.migrations,
         sources: [ImportSource] = WorldImport.sources, log: @escaping (String) -> Void = WorldImport.defaultLog) {
        self.store = WorldStore(home: home, now: now, migrations: migrations, sources: sources, log: log)
        self.now = now
    }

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
            default: writeStatus()
            }
            return result
        }
    }

    func close() {
        queue.sync { store.close() }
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

    // MARK: Thinning

    /// One transaction: raw facts older than 30 days fold into raw_day, raw_day rows older than 365 days fold into chronicle_day. The chronicle and
    /// the townsfolk are never deleted from. Safe to run again.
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
            writeStatus()
        }
    }

    // MARK: Backups

    /// True when there is no backup, or the newest is 7 or more days old by the date in its name.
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
        let tmp = statusPath + ".tmp"
        try? FileManager.default.removeItem(atPath: tmp)
        guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        chmod(tmp, 0o600)
        if rename(tmp, statusPath) != 0 { try? FileManager.default.removeItem(atPath: tmp) }
    }
}
