// The world store (docs/design/connectors.md, 3.13): one SQLite database, JEB_HOME/world.db (0600), on the system
// libsqlite3. Foundation + SQLite3 only, so the world test compiles it standalone; it does NOT use main.swift's
// `env` or Heartbeat.swift's `jebHome`. The caller passes the home. Nothing is wired into the app yet.
//
// Threading: the store owns ONE connection, touched only on its own private serial queue. The public methods hop
// onto it with `sync`, so they must not be called from a migration closure (those already run on it). Time comes
// only from the injected `now`.
//
// Parameterized only: no value is ever interpolated into SQL (the one exception is the integer after
// `PRAGMA user_version =`, which SQLite cannot bind and which comes from the migration list, not from data).

import Foundation
import SQLite3

// MARK: - Results

enum WorldOpenOutcome: Equatable {
    case ready
    case sqliteTooOld(found: Int)
    case badHome
    /// The home is the pre-move `.claude/jeb-desktop` folder. The world store lives in the new home only.
    case oldHome
    /// Another store (this process or another) holds `world.lock`.
    case busy
    case cannotOpen(message: String)
    /// `user_version` is newer than this build. The store stays open, read-only, and runs no migration.
    case tooNew(found: Int)
    case migrationFailed(version: Int, message: String)
}

struct WorldError: Error, Equatable { let message: String }

/// Whether a schema migration is running, readable from any thread without the store queue (the queue is busy for
/// the whole migration). `from` is the schema version found on disk, `to` the version the migration list ends at.
struct WorldMigrationState: Equatable {
    var running = false
    var from = 0
    var to = 0
    var since: Date?
}

enum SQLValue {
    case int(Int64)
    case text(String)
    case null
}

// MARK: - Connection

/// A thin wrapper over one sqlite3 handle. Not thread-safe: the store keeps it on its queue, and a migration
/// closure receives it while that queue is running it.
final class WorldConnection {
    fileprivate var handle: OpaquePointer?
    fileprivate init(_ handle: OpaquePointer) { self.handle = handle }

    var errorMessage: String { handle.map { String(cString: sqlite3_errmsg($0)) } ?? "closed" }

    /// Runs one statement with bound parameters; any rows it returns are ignored.
    func exec(_ sql: String, _ args: [SQLValue] = []) throws {
        _ = try rows(sql, args)
    }

    /// Runs one statement and returns every row as optional text columns (NULL becomes nil).
    @discardableResult
    func rows(_ sql: String, _ args: [SQLValue] = []) throws -> [[String?]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { throw WorldError(message: errorMessage) }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)   // SQLITE_TRANSIENT: SQLite copies the bytes
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch a {
            case .int(let v): rc = sqlite3_bind_int64(stmt, idx, v)
            case .text(let s): rc = sqlite3_bind_text(stmt, idx, s, -1, transient)
            case .null: rc = sqlite3_bind_null(stmt, idx)
            }
            guard rc == SQLITE_OK else { throw WorldError(message: errorMessage) }
        }
        var out: [[String?]] = []
        let cols = sqlite3_column_count(stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw WorldError(message: errorMessage) }
            out.append((0..<cols).map { c in sqlite3_column_text(stmt, c).map { String(cString: $0) } })
        }
        return out
    }

    func scalar(_ sql: String, _ args: [SQLValue] = []) throws -> String? {
        try rows(sql, args).first?.first ?? nil
    }
}

// MARK: - Store

final class WorldStore {
    let home: String
    let now: () -> Date
    private let migrations: [WorldMigration]
    private let sources: [ImportSource]
    let log: (String) -> Void
    let queue = DispatchQueue(label: "jeb.world")
    var db: WorldConnection?
    private var lockFD: Int32 = -1
    var writable = false

    /// The `PRAGMA quick_check` result from open: "ok", or the first line SQLite reported. Empty before open.
    private(set) var quickCheckResult = ""
    /// What the last open did about a damaged file (design 3.13): nothing, restored a backup, or started fresh.
    private(set) var lastRecovery = WorldRecovery.none
    /// Name (inside the home) of the world.db.corrupt-<stamp> file the last recovery moved aside, if any.
    private(set) var lastCorruptName: String?

    /// Called synchronously on the store queue when a migration starts (true, from, to) and when it ends (false, from, to).
    /// It must not call store methods: the queue is not reentrant.
    var onMigrating: ((Bool, Int, Int) -> Void)?

    // Migration state for other threads. Guarded by its own condition, never by `queue`.
    private let stateLock = NSCondition()
    private var state = WorldMigrationState()
    private var marked = false

    var path: String { home + "/world.db" }
    var lockPath: String { home + "/world.lock" }
    /// The migration marker (design 3.13): JSON {"pid","from","to","at"}, present only while a migration runs.
    var markerPath: String { home + "/world-migrating" }

    /// How long open keeps retrying a lock another holder has (a short overlap with an old process that is quitting).
    static let lockAttempts = 20
    static let lockRetryMicros: UInt32 = 100_000

    init(home: String, now: @escaping () -> Date = Date.init, migrations: [WorldMigration] = WorldSchema.migrations,
         sources: [ImportSource] = WorldImport.sources, log: @escaping (String) -> Void = WorldImport.defaultLog,
         onMigrating: ((Bool, Int, Int) -> Void)? = nil) {
        self.home = home
        self.now = now
        self.migrations = migrations
        self.sources = sources
        self.log = log
        self.onMigrating = onMigrating
    }

    // MARK: Migration state (any thread)

    var migrationState: WorldMigrationState {
        stateLock.lock(); defer { stateLock.unlock() }
        return state
    }

    /// Blocks until no migration is running or `timeout` seconds pass. Returns true when none is running.
    @discardableResult
    func waitForMigration(timeout: TimeInterval) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        stateLock.lock(); defer { stateLock.unlock() }
        while state.running {
            if !stateLock.wait(until: deadline) { return !state.running }
        }
        return true
    }

    /// Store queue only. Sets the state, writes the migration marker, then calls the hook.
    private func beginMigration(from: Int, to: Int) {
        let started = now()
        stateLock.lock()
        state = WorldMigrationState(running: true, from: from, to: to, since: started)
        marked = true
        stateLock.unlock()
        let marker = "{\"pid\":\(getpid()),\"from\":\(from),\"to\":\(to),\"at\":\(Int64(started.timeIntervalSince1970))}\n"
        writePrivate(path: markerPath, data: Data(marker.utf8))
        onMigrating?(true, from, to)
    }

    /// Store queue only. Idempotent: removes the marker, clears the state, wakes waiters, then calls the hook once.
    private func endMigration() {
        stateLock.lock()
        guard marked else { stateLock.unlock(); return }
        marked = false
        let ended = state
        stateLock.unlock()
        try? FileManager.default.removeItem(atPath: markerPath)
        stateLock.lock()
        state = WorldMigrationState()
        stateLock.broadcast()
        stateLock.unlock()
        onMigrating?(false, ended.from, ended.to)
    }

    deinit { queue.sync { closeLocked() } }

    // MARK: Open

    /// Runs the open sequence in order (design 3.13). Every failure but `.tooNew` closes the store again.
    func open() -> WorldOpenOutcome {
        queue.sync { openLocked() }
    }

    func close() {
        queue.sync { closeLocked() }
    }

    private func openLocked() -> WorldOpenOutcome {
        guard db == nil else { return .cannotOpen(message: "already open") }

        // 1. the system SQLite must be new enough for STRICT, UPSERT and RETURNING
        let version = Int(sqlite3_libversion_number())
        guard version >= 3_037_000 else { return .sqliteTooOld(found: version) }

        // 2. an absolute path, and never the old pre-move home
        guard home.hasPrefix("/") else { return .badHome }
        var trimmed = home
        while trimmed.count > 1 && trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix(".claude/jeb-desktop") { return .oldHome }

        // 3. one owner at a time: a non-blocking exclusive lock on world.lock
        let fd = Darwin.open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return .cannotOpen(message: "cannot create world.lock: \(String(cString: strerror(errno)))") }
        var locked = flock(fd, LOCK_EX | LOCK_NB) == 0
        var attempt = 1
        while !locked && attempt < Self.lockAttempts {
            usleep(Self.lockRetryMicros)
            locked = flock(fd, LOCK_EX | LOCK_NB) == 0
            attempt += 1
        }
        guard locked else {
            Darwin.close(fd)
            return .busy
        }
        lockFD = fd
        // Holding the lock proves no migration is running, so any marker on disk is a leftover from a process that died.
        try? FileManager.default.removeItem(atPath: markerPath)

        // 4-6. create (0600), open, pragmas, quick_check. A file that cannot do that is recovered once, then tried again.
        lastRecovery = .none
        lastCorruptName = nil
        var opened = openAndCheck()
        if case .failure(.corrupt(let why)) = opened {
            // only real corruption is recovered; a full disk, a permission error or a busy file never touches world.db
            closeHandleLocked()
            guard let (recovery, corrupt) = WorldBackupFiles.recover(home: home, now: now(), log: log) else {
                return fail(.cannotOpen(message: "world.db is damaged (\(why)) and could not be moved aside"))
            }
            lastRecovery = recovery
            lastCorruptName = corrupt
            opened = openAndCheck()
        }
        let conn: WorldConnection
        switch opened {
        case .success(let c): conn = c
        case .failure(let f): return fail(.cannotOpen(message: f.message))
        }
        do {
            // 7. a database from a newer build is left alone
            let found = Int(try conn.scalar("PRAGMA user_version") ?? "0") ?? 0
            if found > WorldSchema.current {
                try conn.exec("PRAGMA query_only = ON")
                writable = false
                return .tooNew(found: found)
            }
            writable = true

            // 8. ordered migrations, each in its own transaction
            let pending = migrations.sorted(by: { $0.version < $1.version }).filter { $0.version > found }
            if let last = pending.last { beginMigration(from: found, to: last.version) }
            // An existing world gets a backup of its current shape first; a brand-new file (found == 0) has nothing to protect.
            // db is set by openAndCheck and writable just above, which backupLocked needs; a failure is logged and the migration runs anyway.
            if found > 0 && !pending.isEmpty, case .failed(let reason) = backupLocked() {
                log("backup before migration failed (\(reason)); migrating anyway")
            }
            defer { endMigration() }
            for m in pending {
                do {
                    try conn.exec("BEGIN IMMEDIATE")
                    do {
                        try m.apply(conn, MigrationContext(home: home, now: now(), sources: sources, log: log))
                        try conn.exec("INSERT INTO migration_log(version, at) VALUES (?, ?)", [.int(Int64(m.version)), .int(Int64(now().timeIntervalSince1970))])
                        try conn.exec("PRAGMA user_version = \(m.version)")
                        try conn.exec("COMMIT")
                    } catch {
                        _ = try? conn.exec("ROLLBACK")
                        throw error
                    }
                } catch {
                    let message = (error as? WorldError)?.message ?? "\(error)"
                    endMigration()   // before fail(), which closes the store and drops the lock
                    return fail(.migrationFailed(version: m.version, message: message))
                }
            }

            // 9. after COMMIT, never inside a transaction: finish any move-aside a crash left undone
            WorldImport.moveAside(conn, home: home, sources: sources, log: log)
            endMigration()
            return .ready
        } catch {
            endMigration()
            return fail(.cannotOpen(message: (error as? WorldError)?.message ?? "\(error)"))
        }
    }

    /// Why steps 4-6 failed. Only `.corrupt` may start recovery.
    enum OpenFailure: Error {
        case corrupt(String)
        case other(String)
        var message: String { switch self { case .corrupt(let m), .other(let m): return m } }
    }

    private static func isCorruption(_ handle: OpaquePointer) -> Bool {
        let primary = sqlite3_extended_errcode(handle) & 0xff
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
    }

    /// Steps 4-6 of the open sequence. On success `db` is set and `quickCheckResult` is "ok"; on failure the handle is left for the caller to close.
    private func openAndCheck() -> Result<WorldConnection, OpenFailure> {
        let dbFD = Darwin.open(path, O_CREAT | O_RDWR, 0o600)
        guard dbFD >= 0 else { return .failure(.other("cannot create world.db: \(String(cString: strerror(errno)))")) }
        fchmod(dbFD, 0o600)
        Darwin.close(dbFD)
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(rc))"
            let corrupt = (rc & 0xff) == SQLITE_CORRUPT || (rc & 0xff) == SQLITE_NOTADB
            if let handle { sqlite3_close_v2(handle) }
            return .failure(corrupt ? .corrupt(message) : .other(message))
        }
        let conn = WorldConnection(handle)
        db = conn
        do {
            sqlite3_busy_timeout(handle, 5000)
            try conn.exec("PRAGMA journal_mode = WAL")
            try conn.exec("PRAGMA synchronous = NORMAL")
            try conn.exec("PRAGMA foreign_keys = ON")
            let first = try conn.scalar("PRAGMA quick_check") ?? "no result"
            quickCheckResult = first
            guard first == "ok" else { return .failure(.corrupt("quick_check: \(first)")) }
            return .success(conn)
        } catch {
            let message = (error as? WorldError)?.message ?? "\(error)"
            quickCheckResult = message
            return .failure(Self.isCorruption(handle) ? .corrupt(message) : .other(message))
        }
    }

    /// Closes the connection but keeps the lock (recovery closes and reopens the file under it).
    private func closeHandleLocked() {
        if let conn = db, let h = conn.handle {
            while let s = sqlite3_next_stmt(h, nil) { sqlite3_finalize(s) }
            sqlite3_close_v2(h)
            conn.handle = nil
        }
        db = nil
    }

    private func fail(_ outcome: WorldOpenOutcome) -> WorldOpenOutcome {
        closeLocked()
        return outcome
    }

    private func closeLocked() {
        if let conn = db, let h = conn.handle {
            // finalize any statement left open, then close; _v2 defers the close if one somehow remains
            while let s = sqlite3_next_stmt(h, nil) { sqlite3_finalize(s) }
            sqlite3_close_v2(h)
            conn.handle = nil
        }
        db = nil
        writable = false
        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            Darwin.close(lockFD)
            lockFD = -1
        }
    }

    // MARK: Access

    var isOpen: Bool { queue.sync { db != nil } }
    var isWritable: Bool { queue.sync { writable } }

    /// Runs one write statement with bound parameters. Rejected when the store is closed or opened `.tooNew`.
    func execute(_ sql: String, _ args: [SQLValue] = []) throws {
        try queue.sync {
            guard let db else { throw WorldError(message: "world store is closed") }
            guard writable else { throw WorldError(message: "world store is read-only") }
            try db.exec(sql, args)
        }
    }

    /// Runs a read and returns text rows. Used by the world API and by tests for schema assertions.
    func rows(_ sql: String, _ args: [SQLValue] = []) throws -> [[String?]] {
        try queue.sync {
            guard let db else { throw WorldError(message: "world store is closed") }
            return try db.rows(sql, args)
        }
    }

    func scalar(_ sql: String, _ args: [SQLValue] = []) throws -> String? {
        try rows(sql, args).first?.first ?? nil
    }

    /// Runs `body` inside one BEGIN IMMEDIATE ... COMMIT on the store's queue (rolled back if it throws). The
    /// world API uses this for every multi-row change.
    func transaction<T>(_ body: (WorldConnection) throws -> T) throws -> T {
        try queue.sync {
            guard let db else { throw WorldError(message: "world store is closed") }
            guard writable else { throw WorldError(message: "world store is read-only") }
            try db.exec("BEGIN IMMEDIATE")
            do {
                let result = try body(db)
                try db.exec("COMMIT")
                return result
            } catch {
                _ = try? db.exec("ROLLBACK")
                throw error
            }
        }
    }
}
