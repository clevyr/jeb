// DevTrace.swift: the dev build's story trace (docs/design/story-engine.md chunk 3.14). StoryDirector writes one row per step (ask written,
// ring read, take result, apply counts, local plan, outage) to <home>/dev-trace.db, so a run can be read back after the fact. The rows hold ids,
// counts and reasons only, never reply text.
// It is on only with JEB_DEV=1 and never on the installed home (~/Library/Application Support/Jeb, ~/.claude/jeb-desktop); it keeps the last 5000 rows.
// The whole file is wrapped in #if JEB_DEV_BUILD, which only dev/run sets, so a release binary carries none of it
// (dev/release/devscan.sh checks that). Tested by desktop/tests/run-devtrace-test.sh (P5).
#if JEB_DEV_BUILD
import Foundation
import SQLite3

final class DevTrace {
    /// The trace the app writes to (set by main.swift in a dev build; nil when off).
    static var shared: DevTrace?

    static let keepRows = 5000
    static let pruneEvery = 200
    static let jsonMaxBytes = 512

    static func path(home: String) -> String { home + "/dev-trace.db" }

    /// The two places an install keeps its home; the trace never opens either.
    static func installedHomes(userHome: String = NSHomeDirectory()) -> [String] {
        [userHome + "/Library/Application Support/Jeb", userHome + "/.claude/jeb-desktop"]
    }

    /// Whether `home` is an installed home, by path alone (nothing is opened or created).
    static func isInstalled(_ home: String, installed: [String] = DevTrace.installedHomes()) -> Bool {
        installed.map(plain).contains(plain(home))
    }

    private static func plain(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }

    private let db: OpaquePointer
    private let now: () -> Date
    private var inserts = 0

    /// nil when JEB_DEV is not "1", when `home` is an installed home (compared by path; it is never opened) or is not a folder, or when the file cannot be opened.
    init?(home: String, env: [String: String], now: @escaping () -> Date, installed: [String] = DevTrace.installedHomes()) {
        guard env["JEB_DEV"] == "1" else { return nil }
        let here = Self.plain(home)
        guard !Self.isInstalled(home, installed: installed) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: here, isDirectory: &isDir), isDir.boolValue else { return nil }
        let file = Self.path(home: here)
        let fd = Darwin.open(file, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        fchmod(fd, 0o600)
        Darwin.close(fd)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(file, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            return nil
        }
        db = handle
        self.now = now
        sqlite3_busy_timeout(handle, 1000)
        sqlite3_exec(handle, "PRAGMA journal_mode = MEMORY; PRAGMA synchronous = OFF", nil, nil, nil)
        guard sqlite3_exec(handle, "CREATE TABLE IF NOT EXISTS ev(ts INTEGER NOT NULL, kind TEXT NOT NULL, ask_id TEXT, slot TEXT, json TEXT)", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close_v2(handle)
            return nil
        }
        prune()
    }

    deinit { sqlite3_close_v2(db) }

    /// Adds a row stamped with `at`, else the sim clock's now. `json` is a short object of ids, counts and reasons.
    func record(_ kind: String, askID: String? = nil, slot: String? = nil, json: String = "{}", at: Date? = nil) {
        let text = json.utf8.count <= Self.jsonMaxBytes ? json : "{\"cut\":true}"
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO ev(ts, kind, ask_id, slot, json) VALUES (?, ?, ?, ?, ?)", -1, &st, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_int64(st, 1, Int64((at ?? now()).timeIntervalSince1970))
        sqlite3_bind_text(st, 2, kind, -1, transient)
        if let askID { sqlite3_bind_text(st, 3, askID, -1, transient) } else { sqlite3_bind_null(st, 3) }
        if let slot { sqlite3_bind_text(st, 4, slot, -1, transient) } else { sqlite3_bind_null(st, 4) }
        sqlite3_bind_text(st, 5, text, -1, transient)
        guard sqlite3_step(st) == SQLITE_DONE else { return }
        inserts += 1
        if inserts % Self.pruneEvery == 0 { prune() }
    }

    private func prune() {
        sqlite3_exec(db, "DELETE FROM ev WHERE rowid <= (SELECT max(rowid) FROM ev) - \(Self.keepRows)", nil, nil, nil)
    }
}
#endif
