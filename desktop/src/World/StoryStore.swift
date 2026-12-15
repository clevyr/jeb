// The story tables' SQL (docs/design/story-engine.md, chunk 3.2): entities, the private entity-current links, currents, interpretations,
// plants, the one open thread, and the world meta. All story SQL lives here; World.swift only hops onto its queue and calls in.
// Foundation only (plus WorldStore's connection types). The SQL CHECKs in migration 5 are the last line; the Swift checks here give the
// callers a clear error first, and enforce the text charset rule, which SQL cannot (design 3.2: "in Swift, not SQL").

import Foundation

/// The text rules for anything the story writes. Pure functions, no state.
enum StoryText {
    /// Words no story text may carry. An empty hook until the shared list lands (chunk 3.8).
    static var bannedWords: [String] = []

    private static let barred: Set<UInt8> = Set("@#`<>{}\"\\".utf8)

    /// Printable ASCII without `@ # ` < > { } " \`, no URL and no banned word.
    static func isClean(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E && !barred.contains($0) }) else { return false }
        let lower = s.lowercased()
        if lower.contains("://") || lower.contains("www.") || lower.contains("http") { return false }
        let words = lower.split(whereSeparator: { !$0.isLetter }).map(String.init)
        return !words.contains { bannedWords.contains($0) }
    }

    /// `^[A-Za-z][A-Za-z .'-]{1,23}$`
    static func isEntityName(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard (2...24).contains(u.count), isLetter(u[0]) else { return false }
        return u.allSatisfy { isLetter($0) || $0 == 0x20 || $0 == 0x2E || $0 == 0x27 || $0 == 0x2D }
    }

    /// `^[a-z][a-z -]{0,15}$`
    static func isEntityKind(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard (1...16).contains(u.count), u[0] >= 0x61 && u[0] <= 0x7A else { return false }
        return u.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x20 || $0 == 0x2D }
    }

    /// `^[a-z][a-z_]{0,23}$`: the shape of a current or plant kind. The real list is enforced by the code that uses it.
    static func isKindToken(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard (1...24).contains(u.count), u[0] >= 0x61 && u[0] <= 0x7A else { return false }
        return u.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F }
    }

    private static func isLetter(_ b: UInt8) -> Bool { (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) }

    /// A legacy `character` made into a kind: lowercased, other characters dropped, cut to 16; `neighbor` when nothing is left.
    static func legacyKind(_ character: String) -> String {
        var kind = String(character.lowercased().unicodeScalars.filter { ($0.value >= 0x61 && $0.value <= 0x7A) || $0 == " " || $0 == "-" }.map(Character.init))
        kind = String(kind.drop(while: { $0 == " " || $0 == "-" }).prefix(16)).trimmingCharacters(in: .whitespaces)
        return isEntityKind(kind) ? kind : "neighbor"
    }

    /// A legacy `character` cut to 48 as the trait; the kind when it is empty or not clean text.
    static func legacyTrait(_ character: String, fallback: String) -> String {
        let t = String(character.trimmingCharacters(in: .whitespaces).prefix(48))
        return isClean(t) ? t : fallback
    }
}

struct StoryError: Error, Equatable { let message: String }

struct StoryEntity: Equatable {
    var id: String, origin: String, plugin: String, role: String, name: String, kind: String, look: String, trait: String
    var state: String, anchor: Bool, daysSeen: Int, madeAt: Int64, seenAt: Int64, goneAt: Int64?
}

struct StoryLink: Equatable { var currentID: String, weight: Int, since: Int64 }

/// All the story SQL. Methods hop onto the store's queue through `WorldStore`; none may be called from a migration.
final class StoryStore {
    static let legacyLook = "{\"source\":\"stock\",\"grammar_v\":1,\"bible_v\":1}"
    static let interpretationLife: Int64 = 14 * 86_400
    static let storyTables = ["entity_current", "local_name", "interpretation", "plant", "story_beat", "story_log", "story_thread", "story_ask",
                              "story_want", "entity_archive", "current", "entity"]   // child tables first: foreign keys are on

    let store: WorldStore
    init(store: WorldStore) { self.store = store }

    /// A new id: the prefix plus 12 lowercase hex digits.
    static func newID(_ prefix: String) -> String {
        prefix + String(format: "%012llx", UInt64.random(in: 0..<(1 << 48)))
    }

    /// Migration 5: the first meta rows.
    static func seedMeta(_ db: WorldConnection) throws {
        for (k, v) in [("theme", "appalachian"), ("world_seed", String(UInt64.random(in: 0...UInt64.max))), ("world_epoch", "1"), ("bible_v", "1"), ("grammar_v", "1")] {
            try db.exec("INSERT INTO story_meta(k, v) VALUES (?, ?)", [.text(k), .text(v)])
        }
    }

    // MARK: Signals

    /// Activity per plugin and kind from `raw_day` since `day` (inclusive, `YYYY-MM-DD`), as counts only. Reads no `e1`, name or text.
    func rawDayCounts(sinceDay day: String) -> [(plugin: String, kind: String, count: Int)] {
        guard let rows = try? store.rows("SELECT plugin, kind, sum(count) FROM raw_day WHERE day >= ? GROUP BY plugin, kind ORDER BY plugin, kind", [.text(day)]) else { return [] }
        return rows.compactMap { r in
            guard r.count == 3, let plugin = r[0], let kind = r[1], let n = r[2].flatMap({ Int($0) }), n > 0 else { return nil }
            return (plugin, kind, n)
        }
    }

    // MARK: Meta

    func meta(_ key: String) -> String? { try? store.scalar("SELECT v FROM story_meta WHERE k = ?", [.text(key)]) }

    var worldEpoch: Int { meta("world_epoch").flatMap { Int($0) } ?? 0 }

    // MARK: Entities

    /// Adds an entity in state `new`. Name, kind, trait and look are checked here first. Returns the new id.
    func insertEntity(origin: String, plugin: String = "core", role: String, name: String, kind: String, trait: String,
                      look: String = StoryStore.legacyLook, anchor: Bool = false, now: Date) throws -> String {
        guard StoryText.isEntityName(name), StoryText.isClean(name) else { throw StoryError(message: "bad entity name") }
        guard StoryText.isEntityKind(kind) else { throw StoryError(message: "bad entity kind") }
        guard (1...48).contains(trait.count), StoryText.isClean(trait) else { throw StoryError(message: "bad entity trait") }
        let id = Self.newID("e")
        let t = Int64(now.timeIntervalSince1970)
        try store.execute("""
            INSERT INTO entity(id, origin, plugin, role, name, kind, look, trait, state, anchor, days_seen, made_at, seen_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'new', ?, 0, ?, ?)
            """, [.text(id), .text(origin), .text(plugin), .text(role), .text(name), .text(kind), .text(look), .text(trait), .int(anchor ? 1 : 0), .int(t), .int(t)])
        return id
    }

    func entity(_ id: String) -> StoryEntity? { entities(where: "id = ?", [.text(id)]).first }

    /// Every entity that is not gone, oldest first.
    func liveEntities() -> [StoryEntity] { entities(where: "state <> 'gone'", []) }

    private func entities(where clause: String, _ args: [SQLValue]) -> [StoryEntity] {
        guard let rows = try? store.rows("""
            SELECT id, origin, plugin, role, name, kind, look, trait, state, anchor, days_seen, made_at, seen_at, gone_at
            FROM entity WHERE \(clause) ORDER BY made_at, id
            """, args) else { return [] }
        return rows.compactMap { r in
            guard r.count == 14, let id = r[0], let origin = r[1], let plugin = r[2], let role = r[3], let name = r[4], let kind = r[5], let look = r[6],
                  let trait = r[7], let state = r[8], let madeAt = r[11].flatMap({ Int64($0) }), let seenAt = r[12].flatMap({ Int64($0) }) else { return nil }
            return StoryEntity(id: id, origin: origin, plugin: plugin, role: role, name: name, kind: kind, look: look, trait: trait, state: state,
                               anchor: r[9] == "1", daysSeen: r[10].flatMap { Int($0) } ?? 0, madeAt: madeAt, seenAt: seenAt, goneAt: r[13].flatMap { Int64($0) })
        }
    }

    static let entityStates = ["new", "here", "dormant", "leaving", "gone"]

    /// Writes a new state. A gone entity stays gone (its name is free for another); `gone_at` is set when it goes.
    func setState(_ id: String, _ state: String, now: Date) throws {
        guard Self.entityStates.contains(state) else { throw StoryError(message: "bad entity state") }
        guard let current = entity(id) else { throw StoryError(message: "no such entity") }
        guard current.state != "gone" else { throw StoryError(message: "entity is gone") }
        let t = Int64(now.timeIntervalSince1970)
        try store.execute("UPDATE entity SET state = ?, seen_at = ?, gone_at = ? WHERE id = ?",
                          [.text(state), .int(t), state == "gone" ? .int(t) : .null, .text(id)])
    }

    // MARK: Currents and their private links

    /// A new current. `kind` is a token here; the real list is the signal enum's (chunk 3.3).
    func insertCurrent(kind: String, strengthMilli: Int, halfLifeSeconds: Int, now: Date) throws -> String {
        guard StoryText.isKindToken(kind) else { throw StoryError(message: "bad current kind") }
        let id = Self.newID("c")
        let t = Int64(now.timeIntervalSince1970)
        try store.execute("INSERT INTO current(id, kind, strength_milli, half_life_s, born_at, fed_at) VALUES (?, ?, ?, ?, ?, ?)",
                          [.text(id), .text(kind), .int(Int64(strengthMilli)), .int(Int64(halfLifeSeconds)), .int(t), .int(t)])
        return id
    }

    /// Links an entity to a current (replacing an earlier link). Read only by code, never by the ask builder.
    func link(entity entityID: String, current currentID: String, weight: Int, since: Date) throws {
        try store.execute("INSERT OR REPLACE INTO entity_current(entity_id, current_id, weight, since) VALUES (?, ?, ?, ?)",
                          [.text(entityID), .text(currentID), .int(Int64(weight)), .int(Int64(since.timeIntervalSince1970))])
    }

    func links(of entityID: String) -> [StoryLink] {
        ((try? store.rows("SELECT current_id, weight, since FROM entity_current WHERE entity_id = ? ORDER BY current_id", [.text(entityID)])) ?? []).compactMap { r in
            guard let c = r[0], let w = r[1].flatMap({ Int($0) }), let s = r[2].flatMap({ Int64($0) }) else { return nil }
            return StoryLink(currentID: c, weight: w, since: s)
        }
    }

    // MARK: Interpretations and plants

    /// A gist about a current, kept 14 days (`expires_at` = `at` + 14 days). `author` is haiku or local.
    func insertInterpretation(current currentID: String, entity entityID: String? = nil, gist: String, author: String, at: Date) throws -> String {
        guard (1...48).contains(gist.count), StoryText.isClean(gist) else { throw StoryError(message: "bad gist") }
        let id = Self.newID("i")
        let t = Int64(at.timeIntervalSince1970)
        try store.execute("""
            INSERT INTO interpretation(id, current_id, entity_id, beat_id, gist, author, at, expires_at) VALUES (?, ?, ?, NULL, ?, ?, ?, ?)
            """, [.text(id), .text(currentID), entityID.map { .text($0) } ?? .null, .text(gist), .text(author), .int(t), .int(t + Self.interpretationLife)])
        return id
    }

    /// A hidden plant due between `dueFrom` and `dueTo` (1 to 3 days apart). The payload is JSON text of at most 256 bytes.
    func insertPlant(author: String, kind: String, target: String? = nil, payload: String, dueFrom: Date, dueTo: Date, now: Date) throws -> String {
        guard StoryText.isKindToken(kind) else { throw StoryError(message: "bad plant kind") }
        guard payload.utf8.count <= 256, (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) is [String: Any] else { throw StoryError(message: "bad plant payload") }
        let span = dueTo.timeIntervalSince(dueFrom)
        guard span >= 86_400, span <= 3 * 86_400 else { throw StoryError(message: "plant window must be 1 to 3 days") }
        let id = Self.newID("p")
        try store.execute("""
            INSERT INTO plant(id, author, made_at, due_from, due_to, kind, target_entity, payload, state) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'hidden')
            """, [.text(id), .text(author), .int(Int64(now.timeIntervalSince1970)), .int(Int64(dueFrom.timeIntervalSince1970)), .int(Int64(dueTo.timeIntervalSince1970)),
                  .text(kind), target.map { .text($0) } ?? .null, .text(payload)])
        return id
    }

    // MARK: The one open thread

    /// Opens a thread. A second open one is refused (by the partial unique index).
    func openThread(title: String, now: Date) throws -> String {
        guard (1...48).contains(title.count), StoryText.isClean(title) else { throw StoryError(message: "bad thread title") }
        let id = Self.newID("t")
        try store.execute("INSERT INTO story_thread(id, title, opened, state) VALUES (?, ?, ?, 'open')", [.text(id), .text(title), .int(Int64(now.timeIntervalSince1970))])
        return id
    }

    func closeThread(_ id: String, now: Date) throws {
        try store.execute("UPDATE story_thread SET state = 'closed', closed = ? WHERE id = ? AND state = 'open'", [.int(Int64(now.timeIntervalSince1970)), .text(id)])
    }

    /// The id and title of the open thread, if any.
    func openThread() -> (id: String, title: String)? {
        guard let r = (try? store.rows("SELECT id, title FROM story_thread WHERE state = 'open'", []))?.first, let id = r[0], let title = r[1] else { return nil }
        return (id, title)
    }

    // MARK: New world

    /// Inside the caller's transaction: empties every story table and moves `world_epoch` up by one. Slack names, facts, connectors and jobs stay.
    static func clearWorld(_ db: WorldConnection) throws {
        for table in storyTables { try db.exec("DELETE FROM \(table)") }   // fixed names from the list above, never data
        try db.exec("UPDATE story_meta SET v = CAST(CAST(v AS INTEGER) + 1 AS TEXT) WHERE k = 'world_epoch'")
    }
}
