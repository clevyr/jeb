// The one-time import of the JSON data Jeb kept before world.db (docs/design/connectors.md, 3.13 and chunk 2d).
// Foundation + SQLite3 only. It reads an explicit list of sources and never lists the folder. The import runs inside
// migration 1's transaction; the move-aside pass runs after COMMIT, on every open, and never deletes anything.

import Foundation
import SQLite3

/// A source file that is malformed (not JSON, wrong shape, out-of-range value). The importer logs it and skips the
/// source. Any other thrown error (a SQL failure) aborts the migration.
struct ImportParseError: Error { let reason: String }

enum ImportPolicy {
    /// The file stays where it is; the app still reads and writes it (story.json).
    case mirror
    /// The file moves to home/migrated/ after the import commits.
    case moveAside
}

struct ImportSource {
    let name: String
    let fileName: String
    let policy: ImportPolicy
    /// Inserts rows through the connection and returns how many. Throws `ImportParseError` for bad content.
    let parse: (WorldConnection, Data, MigrationContext) throws -> Int
}

enum WorldImport {
    static let sources: [ImportSource] = [
        ImportSource(name: "story.json", fileName: "story.json", policy: .mirror, parse: parseStory),
    ]

    static let defaultLog: (String) -> Void = { line in
        FileHandle.standardError.write(Data(("jeb world: " + line + "\n").utf8))
    }

    /// story.json is `{"d":"YYYY-MM-DD","id":"<thread>","step":0...90}`, written only by the app. One file holds one
    /// thread, so it becomes one chronicle_day row (kind story.thread, e1 the thread id, n the step) on the file's own day.
    static func parseStory(_ db: WorldConnection, _ data: Data, _ context: MigrationContext) throws -> Int {
        guard data.count < 1024, let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let day = d["d"] as? String, day.utf8.count == 10,
              day.enumerated().allSatisfy({ i, c in i == 4 || i == 7 ? c == "-" : c.isASCII && c.isNumber }),
              let id = d["id"] as? String, !id.isEmpty, id.utf8.count <= 32, id.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 }),
              let step = (d["step"] as? NSNumber)?.intValue, (0...90).contains(step) else {
            throw ImportParseError(reason: "not the expected story shape")
        }
        try db.exec("INSERT INTO chronicle_day(day, kind, e1, n) VALUES (?, 'story.thread', ?, ?)",
                    [.text(day), .text(id), .int(Int64(step))])
        return 1
    }

    /// Inside the migration transaction: one import_log row per source.
    static func run(_ db: WorldConnection, _ context: MigrationContext) throws {
        let at = Int64(context.now.timeIntervalSince1970)
        for source in context.sources {
            let path = context.home + "/" + source.fileName
            var outcome = "imported"
            var rows = 0
            if !FileManager.default.fileExists(atPath: path) {
                outcome = "missing"
            } else if let data = FileManager.default.contents(atPath: path) {
                do {
                    try db.exec("SAVEPOINT import_source")
                    do {
                        rows = try source.parse(db, data, context)
                        try db.exec("RELEASE import_source")
                    } catch {
                        _ = try? db.exec("ROLLBACK TO import_source")
                        _ = try? db.exec("RELEASE import_source")
                        throw error
                    }
                } catch let e as ImportParseError {
                    outcome = "skipped"; rows = 0
                    context.log("skipped \(source.fileName): \(e.reason)")
                }
            } else {
                outcome = "skipped"
                context.log("skipped \(source.fileName): the file could not be read")
            }
            try db.exec("INSERT INTO import_log(source, outcome, rows, at, moved) VALUES (?, ?, ?, ?, 0)",
                        [.text(source.name), .text(outcome), .int(Int64(rows)), .int(at)])
        }
    }

    /// After COMMIT: finish every imported .moveAside source whose file has not moved yet. Idempotent; a source
    /// whose file is already gone is marked moved. Never overwrites, never deletes.
    static func moveAside(_ db: WorldConnection, home: String, sources: [ImportSource], log: (String) -> Void) {
        let fm = FileManager.default
        guard let pending = try? db.rows("SELECT source FROM import_log WHERE outcome = 'imported' AND moved = 0") else { return }
        for row in pending {
            guard let name = row[0], let source = sources.first(where: { $0.name == name }), source.policy == .moveAside else { continue }
            let from = home + "/" + source.fileName
            if fm.fileExists(atPath: from) {
                let dir = home + "/migrated"
                do {
                    try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    var target = dir + "/" + source.fileName
                    var n = 1
                    while fm.fileExists(atPath: target) { target = dir + "/" + source.fileName + ".\(n)"; n += 1 }
                    try fm.moveItem(atPath: from, toPath: target)
                } catch {
                    log("could not move \(source.fileName) aside: \(error)")
                    continue
                }
            }
            _ = try? db.exec("UPDATE import_log SET moved = 1 WHERE source = ?", [.text(name)])
        }
    }
}
