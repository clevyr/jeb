// World store backups and corruption recovery (docs/design/connectors.md, 3.13 "Backups" and "If it corrupts anyway").
// Foundation + SQLite3 + Compression (Apple's), no new library. Time comes only from the store's injected clock.
//
// backup(): VACUUM INTO a temp file, quick_check it, LZMA-compress it to backups/world-<yyyyMMdd>.db.lzma (0600), keep the newest seven.
// recover(): called by the store's open sequence with the handle already closed and the lock held. Moves the damaged file aside
// (only the newest world.db.corrupt-* set is kept), restores the newest backup that decompresses and passes quick_check, or leaves
// no file so the open creates a fresh one.

import Foundation
import SQLite3
import Compression

enum WorldBackupResult: Equatable {
    case done(file: String)
    case failed(reason: String)
}

enum WorldRecovery: Equatable {
    case none
    /// Restored from the backup of this day, "YYYY-MM-DD".
    case restored(day: String)
    /// No usable backup: the store started empty.
    case fresh
}

enum WorldBackupFiles {
    static let keep = 7

    static func utc(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = format
        return f.string(from: date)
    }

    static func backupsDir(_ home: String) -> String { home + "/backups" }

    static func ensureBackupsDir(_ home: String) throws {
        let dir = backupsDir(home)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)
    }

    /// Backup file names (`world-<8 digits>.db.lzma`), newest first by the date in the name.
    static func list(_ home: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: backupsDir(home))) ?? []
        return names.filter { n in
            n.hasPrefix("world-") && n.hasSuffix(".db.lzma") && n.count == "world-yyyyMMdd.db.lzma".count
                && n.dropFirst(6).prefix(8).allSatisfy { $0.isASCII && $0.isNumber }
        }.sorted(by: >)
    }

    /// "world-20260528.db.lzma" -> "2026-05-28"
    static func day(ofBackup name: String) -> String {
        let d = String(name.dropFirst(6).prefix(8))
        return "\(d.prefix(4))-\(d.dropFirst(4).prefix(2))-\(d.suffix(2))"
    }

    /// Opens `path` read-only and returns its `PRAGMA quick_check` first line, or nil when it cannot be opened or read.
    static func quickCheck(_ path: String) -> String? {
        var h: OpaquePointer?
        guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let h else {
            if let h { sqlite3_close_v2(h) }
            return nil
        }
        defer { sqlite3_close_v2(h) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, "PRAGMA quick_check", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let t = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: t)
    }

    private static func undo(_ moved: [String], db: String, home: String, base: String) {
        for suffix in moved { try? FileManager.default.moveItem(atPath: "\(home)/\(base)\(suffix)", toPath: db + suffix) }
    }

    static func remove(_ path: String) { try? FileManager.default.removeItem(atPath: path) }

    /// Recovery ladder: move the damaged files aside, restore the newest good backup, or leave nothing so a fresh file is made.
    /// The caller has closed the connection and holds world.lock. Returns what happened and the name of the corrupt set, if any,
    /// or nil when the damaged files could not be moved aside (they are left exactly where they were; nothing is deleted).
    static func recover(home: String, now: Date, log: (String) -> Void) -> (WorldRecovery, String?)? {
        let fm = FileManager.default
        let db = home + "/world.db"

        // a. move the damaged file (and its -wal/-shm) aside; any failure puts back what moved and aborts
        let base = "world.db.corrupt-" + utc(now, "yyyyMMdd-HHmmss")
        var moved: [String] = []
        for suffix in ["", "-wal", "-shm"] where fm.fileExists(atPath: db + suffix) {
            let target = "\(home)/\(base)\(suffix)"
            if fm.fileExists(atPath: target) {
                guard (try? fm.removeItem(atPath: target)) != nil else { undo(moved, db: db, home: home, base: base); return nil }
            }
            guard (try? fm.moveItem(atPath: db + suffix, toPath: target)) != nil else { undo(moved, db: db, home: home, base: base); return nil }
            moved.append(suffix)
        }
        // older corrupt sets go only after the new one is safely aside
        if !moved.isEmpty {
            for n in (try? fm.contentsOfDirectory(atPath: home)) ?? [] where n.hasPrefix("world.db.corrupt-") && !n.hasPrefix(base) {
                remove(home + "/" + n)
            }
        }

        // b. newest backup first; one that will not decompress or check is skipped and left on disk
        let tmp = home + "/world.db.restoring"
        for name in list(home) {
            remove(tmp)
            guard let packed = fm.contents(atPath: backupsDir(home) + "/" + name),
                  let raw = try? (packed as NSData).decompressed(using: .lzma) as Data,
                  fm.createFile(atPath: tmp, contents: raw, attributes: [.posixPermissions: 0o600]),
                  quickCheck(tmp) == "ok",
                  rename(tmp, db) == 0 else { continue }
            chmod(db, 0o600)
            let d = day(ofBackup: name)
            log("Jeb's world was restored from the backup of \(d)")
            return (.restored(day: d), moved.isEmpty ? nil : base)
        }
        remove(tmp)

        // c. nothing usable: the open that follows creates a new, empty world.db
        log("Jeb's world could not be restored, so it starts fresh")
        return (.fresh, moved.isEmpty ? nil : base)
    }
}

extension WorldStore {
    /// Writes a checked, compressed copy of the world to backups/world-<yyyyMMdd>.db.lzma and prunes to the newest seven.
    /// Runs on the store's queue. Rejected when the store is closed or read-only.
    func backup() -> WorldBackupResult { queue.sync { backupLocked() } }

    /// The body of `backup()`. Callable only from code already on the store's queue (the open sequence takes one before a migration;
    /// calling `backup()` there would deadlock).
    func backupLocked() -> WorldBackupResult {
        guard let db else { return .failed(reason: "world store is closed") }
        guard writable else { return .failed(reason: "world store is read-only") }
        let fm = FileManager.default
        let stamp = WorldBackupFiles.utc(now(), "yyyyMMdd")
        let name = "world-\(stamp).db.lzma"
        let dir = WorldBackupFiles.backupsDir(home)
        let rawTmp = dir + "/world-\(stamp).db.tmp"
        let packedTmp = dir + "/" + name + ".tmp"
        defer { WorldBackupFiles.remove(rawTmp); WorldBackupFiles.remove(packedTmp) }
        do {
            try WorldBackupFiles.ensureBackupsDir(home)
            // Orphans from a crashed earlier day: only the two temp patterns, never a finished .db.lzma
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasPrefix("world-") && (f.hasSuffix(".db.tmp") || f.hasSuffix(".db.lzma.tmp")) {
                WorldBackupFiles.remove(dir + "/" + f)
            }
            WorldBackupFiles.remove(rawTmp)            // VACUUM INTO needs a target that does not exist
            try db.exec("VACUUM INTO ?", [.text(rawTmp)])
            let check = WorldBackupFiles.quickCheck(rawTmp)
            guard check == "ok" else { return .failed(reason: "backup copy failed its check: \(check ?? "unreadable")") }
            guard let raw = fm.contents(atPath: rawTmp) else { return .failed(reason: "cannot read the backup copy") }
            let packed = try (raw as NSData).compressed(using: .lzma) as Data
            guard fm.createFile(atPath: packedTmp, contents: packed, attributes: [.posixPermissions: 0o600]) else {
                return .failed(reason: "cannot write the backup")
            }
            chmod(packedTmp, 0o600)
            guard rename(packedTmp, dir + "/" + name) == 0 else { return .failed(reason: "cannot move the backup into place") }
            for old in WorldBackupFiles.list(home).dropFirst(WorldBackupFiles.keep) { WorldBackupFiles.remove(dir + "/" + old) }
            return .done(file: name)
        } catch {
            return .failed(reason: (error as? WorldError)?.message ?? "\(error)")
        }
    }
}
