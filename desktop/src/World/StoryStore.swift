// The story tables' SQL (docs/design/story-engine.md, chunk 3.2): entities, the private entity-current links, currents, interpretations,
// plants, the one open thread, and the world meta. All story SQL lives here; World.swift only hops onto its queue and calls in.
// Foundation only (plus WorldStore's connection types). The SQL CHECKs in migration 5 are the last line; the Swift checks here give the
// callers a clear error first, and enforce the text charset rule, which SQL cannot (design 3.2: "in Swift, not SQL").

import Foundation
import JebSim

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

    /// A one-letter prefix plus 12 lowercase hex digits (an id a caller supplies).
    static func isID(_ s: String, prefix: Character) -> Bool {
        s.count == 13 && s.first == prefix && s.dropFirst().allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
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

struct StoryInterpretation: Equatable {
    var id: String, currentID: String, entityID: String?, gist: String, author: String, at: Int64, expiresAt: Int64
}

struct StoryPlant: Equatable {
    var id: String, author: String, madeAt: Int64, dueFrom: Int64, dueTo: Int64, kind: String, target: String?, payload: String, state: String
}

/// One saved current: its columns and its per-source shares (thousandths by source kind), sorted by source.
struct StoryCurrentRow: Equatable {
    var id: String, kind: String, strengthMilli: Int, halfLifeSeconds: Int, bornAt: Int64, fedAt: Int64, fadedAt: Int64?, asOf: Int64, readMilli: Int
    var shares: [(source: String, milli: Int)]
    static func == (a: StoryCurrentRow, b: StoryCurrentRow) -> Bool {
        a.id == b.id && a.kind == b.kind && a.strengthMilli == b.strengthMilli && a.halfLifeSeconds == b.halfLifeSeconds && a.bornAt == b.bornAt
            && a.fedAt == b.fedAt && a.fadedAt == b.fadedAt && a.asOf == b.asOf && a.readMilli == b.readMilli
            && a.shares.map { "\($0.source)=\($0.milli)" } == b.shares.map { "\($0.source)=\($0.milli)" }
    }
}

struct StoryBeatRow: Equatable {
    var id: String, day: String, at: Int64, durS: Int, kind: String, who: [String], cue: String?, line: String, short: String, author: String, state: String, crowd: Int = 0, placeEntity: String? = nil
}

struct StoryLinkRow: Equatable { var entityID: String, currentID: String, weight: Int }

/// All the story SQL. Methods hop onto the store's queue through `WorldStore`; none may be called from a migration.
final class StoryStore {
    static let legacyLook = "{\"source\":\"stock\",\"grammar_v\":1,\"bible_v\":1}"
    static let interpretationLife: Int64 = 14 * 86_400
    static let storyTables = ["entity_current", "local_name", "interpretation", "plant", "story_beat_who", "story_beat", "story_log", "story_thread", "story_ask",
                              "story_want", "entity_archive", "current_share", "current", "entity_sprite", "entity"]   // child tables first: foreign keys are on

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

    /// Adds an entity in state `new`, with its drawn sprite in the same transaction. Name, kind, trait and look are checked here first.
    /// Returns the new id.
    func insertEntity(origin: String, plugin: String = "core", role: String, name: String, kind: String, trait: String,
                      look: String = StoryStore.legacyLook, anchor: Bool = false, id suppliedID: String? = nil, sprite: EntitySprite? = nil, now: Date) throws -> String {
        guard StoryText.isEntityName(name), StoryText.isClean(name) else { throw StoryError(message: "bad entity name") }
        guard StoryText.isEntityKind(kind) else { throw StoryError(message: "bad entity kind") }
        guard (1...48).contains(trait.count), StoryText.isClean(trait) else { throw StoryError(message: "bad entity trait") }
        if let suppliedID, !StoryText.isID(suppliedID, prefix: "e") { throw StoryError(message: "bad entity id") }
        let id = suppliedID ?? Self.newID("e")
        let t = Int64(now.timeIntervalSince1970)
        try store.transaction { db in
            try db.exec("""
                INSERT INTO entity(id, origin, plugin, role, name, kind, look, trait, state, anchor, days_seen, made_at, seen_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'new', ?, 0, ?, ?)
                """, [.text(id), .text(origin), .text(plugin), .text(role), .text(name), .text(kind), .text(look), .text(trait), .int(anchor ? 1 : 0), .int(t), .int(t)])
            if let sprite { try Self.addSprite(db, id, sprite, at: t) }
        }
        return id
    }

    // MARK: Sprites

    /// A second sprite for an entity throws: the first is kept.
    func insertSprite(_ entity: String, _ sprite: EntitySprite, now: Date) throws {
        try store.transaction { db in try Self.addSprite(db, entity, sprite, at: Int64(now.timeIntervalSince1970)) }
    }

    private static func addSprite(_ db: WorldConnection, _ entity: String, _ sprite: EntitySprite, at t: Int64) throws {
        let rows = String(decoding: try JSONSerialization.data(withJSONObject: sprite.rows), as: UTF8.self)
        try db.exec("INSERT INTO entity_sprite(entity_id, w, h, frames, rows, made_at, hidden) VALUES (?, ?, ?, ?, ?, ?, ?)",
                    [.text(entity), .int(Int64(sprite.w)), .int(Int64(sprite.h)), .int(Int64(sprite.frames)), .text(rows), .int(t), .int(sprite.hidden ? 1 : 0)])
    }

    func setSpriteHidden(_ entity: String, _ hidden: Bool) throws {
        try store.execute("UPDATE entity_sprite SET hidden = ? WHERE entity_id = ?", [.int(hidden ? 1 : 0), .text(entity)])
    }

    func sprite(_ entity: String) -> EntitySprite? {
        guard let r = (try? store.rows("SELECT w, h, frames, rows, hidden FROM entity_sprite WHERE entity_id = ?", [.text(entity)]))?.first, r.count == 5,
              let w = r[0].flatMap({ Int($0) }), let h = r[1].flatMap({ Int($0) }), let frames = r[2].flatMap({ Int($0) }),
              let rows = r[3].flatMap({ (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String] }) else { return nil }
        return EntitySprite(w: w, h: h, frames: frames, rows: rows, hidden: r[4] == "1")
    }

    func entity(_ id: String) -> StoryEntity? { entities(where: "id = ?", [.text(id)]).first }

    /// Every entity, gone ones included, oldest first.
    func allEntities() -> [StoryEntity] { entities(where: "1 = 1", []) }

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

    /// Writes the lifecycle fields of an entity (state, anchor, days seen, last seen, gone time). Name and trait are written once, and the look has its own setter.
    /// A gone entity stays gone.
    func updateEntity(_ id: String, state: String, anchor: Bool, daysSeen: Int, seenAt: Date, goneAt: Date?) throws {
        guard Self.entityStates.contains(state) else { throw StoryError(message: "bad entity state") }
        guard let current = entity(id) else { throw StoryError(message: "no such entity") }
        guard current.state != "gone" else { throw StoryError(message: "entity is gone") }
        try store.execute("UPDATE entity SET state = ?, anchor = ?, days_seen = ?, seen_at = ?, gone_at = ? WHERE id = ?",
                          [.text(state), .int(anchor ? 1 : 0), .int(Int64(daysSeen)), .int(Int64(seenAt.timeIntervalSince1970)),
                           goneAt.map { .int(Int64($0.timeIntervalSince1970)) } ?? .null, .text(id)])
    }

    /// Replaces an entity's stored look.
    func setLook(_ id: String, _ look: String) throws {
        try store.execute("UPDATE entity SET look = ? WHERE id = ?", [.text(look), .text(id)])
    }

    /// Whether the name is in use, ignoring case, by a saved Slack name (any row, left or not) or a live entity. The only thing the sim learns about either.
    func nameTaken(_ name: String) -> Bool {
        let n = SQLValue.text(name)
        let slack = (try? store.scalar("SELECT count(*) FROM slack_name WHERE name = ? COLLATE NOCASE", [n])).flatMap { $0 }.flatMap { Int($0) } ?? 1
        let live = (try? store.scalar("SELECT count(*) FROM entity WHERE name = ? COLLATE NOCASE AND state <> 'gone'", [n])).flatMap { $0 }.flatMap { Int($0) } ?? 1
        return slack > 0 || live > 0   // a failed read counts as taken: fail closed
    }

    // MARK: Currents and their private links

    /// A new current. `kind` is a token here; the real list is the signal enum's (chunk 3.3).
    func insertCurrent(kind: String, strengthMilli: Int, halfLifeSeconds: Int, id suppliedID: String? = nil, now: Date) throws -> String {
        guard StoryText.isKindToken(kind) else { throw StoryError(message: "bad current kind") }
        if let suppliedID, !StoryText.isID(suppliedID, prefix: "c") { throw StoryError(message: "bad current id") }
        let id = suppliedID ?? Self.newID("c")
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
    func insertInterpretation(current currentID: String, entity entityID: String? = nil, gist: String, author: String, id suppliedID: String? = nil, at: Date) throws -> String {
        guard (1...48).contains(gist.count), StoryText.isClean(gist) else { throw StoryError(message: "bad gist") }
        if let suppliedID, !StoryText.isID(suppliedID, prefix: "i") { throw StoryError(message: "bad interpretation id") }
        let id = suppliedID ?? Self.newID("i")
        let t = Int64(at.timeIntervalSince1970)
        try store.execute("""
            INSERT INTO interpretation(id, current_id, entity_id, beat_id, gist, author, at, expires_at) VALUES (?, ?, ?, NULL, ?, ?, ?, ?)
            """, [.text(id), .text(currentID), entityID.map { .text($0) } ?? .null, .text(gist), .text(author), .int(t), .int(t + Self.interpretationLife)])
        return id
    }

    /// A hidden plant due between `dueFrom` and `dueTo` (1 to 3 days apart). The payload is JSON text of at most 256 bytes.
    func insertPlant(author: String, kind: String, target: String? = nil, payload: String, dueFrom: Date, dueTo: Date, id suppliedID: String? = nil, now: Date) throws -> String {
        guard StoryText.isKindToken(kind) else { throw StoryError(message: "bad plant kind") }
        if let suppliedID, !StoryText.isID(suppliedID, prefix: "p") { throw StoryError(message: "bad plant id") }
        guard payload.utf8.count <= 256, (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) is [String: Any] else { throw StoryError(message: "bad plant payload") }
        let span = dueTo.timeIntervalSince(dueFrom)
        guard span >= 86_400, span <= 3 * 86_400 else { throw StoryError(message: "plant window must be 1 to 3 days") }
        let id = suppliedID ?? Self.newID("p")
        try store.execute("""
            INSERT INTO plant(id, author, made_at, due_from, due_to, kind, target_entity, payload, state) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'hidden')
            """, [.text(id), .text(author), .int(Int64(now.timeIntervalSince1970)), .int(Int64(dueFrom.timeIntervalSince1970)), .int(Int64(dueTo.timeIntervalSince1970)),
                  .text(kind), target.map { .text($0) } ?? .null, .text(payload)])
        return id
    }

    /// Every interpretation, oldest first (expired ones included; the caller filters).
    func interpretations() -> [StoryInterpretation] {
        ((try? store.rows("SELECT id, current_id, entity_id, gist, author, at, expires_at FROM interpretation ORDER BY at, id", [])) ?? []).compactMap { r in
            guard r.count == 7, let id = r[0], let c = r[1], let gist = r[3], let author = r[4], let at = r[5].flatMap({ Int64($0) }), let exp = r[6].flatMap({ Int64($0) }) else { return nil }
            return StoryInterpretation(id: id, currentID: c, entityID: r[2], gist: gist, author: author, at: at, expiresAt: exp)
        }
    }

    /// Every plant, by due window then id. For code and the dev inspector; the ask builder never reads it.
    func plants() -> [StoryPlant] {
        ((try? store.rows("SELECT id, author, made_at, due_from, due_to, kind, target_entity, payload, state FROM plant ORDER BY due_from, id", [])) ?? []).compactMap { r in
            guard r.count == 9, let id = r[0], let author = r[1], let made = r[2].flatMap({ Int64($0) }), let from = r[3].flatMap({ Int64($0) }), let to = r[4].flatMap({ Int64($0) }),
                  let kind = r[5], let payload = r[7], let state = r[8] else { return nil }
            return StoryPlant(id: id, author: author, madeAt: made, dueFrom: from, dueTo: to, kind: kind, target: r[6], payload: payload, state: state)
        }
    }

    static let plantStates = ["hidden", "sprouted", "dropped"]

    func setPlantState(_ id: String, _ state: String) throws {
        guard Self.plantStates.contains(state) else { throw StoryError(message: "bad plant state") }
        try store.execute("UPDATE plant SET state = ? WHERE id = ?", [.text(state), .text(id)])
    }

    // MARK: Beats

    static let beatStates = ["planned", "shown", "dropped"]

    /// A planned beat. Line and short are checked here first (charset, URL, length); the table's CHECKs are the last line. The beat's id is "b" and 12 hex digits.
    func insertBeat(_ b: StoryBeatRow) throws {
        guard StoryText.isID(b.id, prefix: "b") else { throw StoryError(message: "bad beat id") }
        guard (1...140).contains(b.line.count), StoryText.isClean(b.line), (1...48).contains(b.short.count), StoryText.isClean(b.short) else { throw StoryError(message: "bad beat text") }
        guard Self.beatStates.contains(b.state) else { throw StoryError(message: "bad beat state") }
        try store.transaction { db in
            try db.exec("""
                INSERT INTO story_beat(id, day, at, dur_s, kind, cue, line, short, author, state, crowd, place_entity) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(b.id), .text(b.day), .int(b.at), .int(Int64(b.durS)), .text(b.kind),
                      b.cue.map { .text($0) } ?? .null, .text(b.line), .text(b.short), .text(b.author), .text(b.state), .int(Int64(b.crowd)), b.placeEntity.map { .text($0) } ?? .null])
            for (ord, entity) in b.who.enumerated() {
                try db.exec("INSERT INTO story_beat_who(beat_id, ord, entity_id) VALUES (?, ?, ?)", [.text(b.id), .int(Int64(ord)), .text(entity)])
            }
        }
    }

    func setBeatState(_ id: String, _ state: String) throws {
        guard Self.beatStates.contains(state) else { throw StoryError(message: "bad beat state") }
        try store.execute("UPDATE story_beat SET state = ? WHERE id = ?", [.text(state), .text(id)])
    }

    func beat(_ id: String) -> StoryBeatRow? { beats(where: "id = ?", [.text(id)]).first }

    /// The beats planned for one local day ('YYYY-MM-DD'), by time then id.
    func beats(day: String) -> [StoryBeatRow] { beats(where: "day = ?", [.text(day)]) }

    private func beats(where clause: String, _ args: [SQLValue]) -> [StoryBeatRow] {
        guard let rows = try? store.rows("SELECT id, day, at, dur_s, kind, cue, line, short, author, state, crowd, place_entity FROM story_beat WHERE \(clause) ORDER BY at, id", args) else { return [] }
        return rows.compactMap { r in
            guard r.count == 12, let id = r[0], let day = r[1], let at = r[2].flatMap({ Int64($0) }), let dur = r[3].flatMap({ Int($0) }), let kind = r[4],
                  let line = r[6], let short = r[7], let author = r[8], let state = r[9] else { return nil }
            let who = ((try? store.rows("SELECT entity_id FROM story_beat_who WHERE beat_id = ? ORDER BY ord", [.text(id)])) ?? []).compactMap { $0[0] }
            return StoryBeatRow(id: id, day: day, at: at, durS: dur, kind: kind, who: who, cue: r[5], line: line, short: short, author: author, state: state, crowd: r[10].flatMap { Int($0) } ?? 0, placeEntity: r[11])
        }
    }

    // MARK: The currents' saved form (migration 6)

    func setMeta(_ key: String, _ value: String) throws {
        try store.execute("INSERT OR REPLACE INTO story_meta(k, v) VALUES (?, ?)", [.text(key), .text(value)])
    }

    func deleteMeta(_ key: String) throws {
        try store.execute("DELETE FROM story_meta WHERE k = ?", [.text(key)])
    }

    /// Saves the currents in one transaction: each one's columns and shares are written, a current left out is deleted unless an interpretation
    /// still refers to it (its gist outlives the current), the private links are rewritten (a link to an entity that is not stored is skipped)
    /// and the id counter goes into `story_meta`.
    func replaceCurrents(_ rows: [StoryCurrentRow], links: [StoryLinkRow], sequence: UInt64) throws {
        for r in rows where !StoryText.isID(r.id, prefix: "c") || !StoryText.isKindToken(r.kind) { throw StoryError(message: "bad current") }
        try store.transaction { db in
            let keep = Set(rows.map(\.id))
            for r in try db.rows("SELECT id FROM current WHERE id NOT IN (SELECT current_id FROM interpretation)", []) {
                if let id = r[0], !keep.contains(id) { try db.exec("DELETE FROM current WHERE id = ?", [.text(id)]) }
            }
            for r in rows {
                try db.exec("""
                    INSERT INTO current(id, kind, strength_milli, half_life_s, born_at, fed_at, faded_at, as_of, read_milli) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET strength_milli = excluded.strength_milli, fed_at = excluded.fed_at, faded_at = excluded.faded_at,
                                                  as_of = excluded.as_of, read_milli = excluded.read_milli
                    """, [.text(r.id), .text(r.kind), .int(Int64(r.strengthMilli)), .int(Int64(r.halfLifeSeconds)), .int(r.bornAt), .int(r.fedAt),
                          r.fadedAt.map { .int($0) } ?? .null, .int(r.asOf), .int(Int64(r.readMilli))])
                try db.exec("DELETE FROM current_share WHERE current_id = ?", [.text(r.id)])
                for s in r.shares { try db.exec("INSERT INTO current_share(current_id, source, milli) VALUES (?, ?, ?)", [.text(r.id), .text(s.source), .int(Int64(s.milli))]) }
            }
            try db.exec("DELETE FROM entity_current")
            let born = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.bornAt) })
            for l in links {
                try db.exec("""
                    INSERT OR REPLACE INTO entity_current(entity_id, current_id, weight, since)
                    SELECT ?, ?, ?, ? WHERE EXISTS(SELECT 1 FROM entity WHERE id = ?) AND EXISTS(SELECT 1 FROM current WHERE id = ?)
                    """, [.text(l.entityID), .text(l.currentID), .int(Int64(l.weight)), .int(born[l.currentID] ?? 0), .text(l.entityID), .text(l.currentID)])
            }
            try db.exec("INSERT OR REPLACE INTO story_meta(k, v) VALUES ('currents_seq', ?)", [.text(String(sequence))])
        }
    }

    /// The saved currents with their shares, by id, and the private links of those currents, and the id counter (0 when none was saved).
    func savedCurrents() -> (rows: [StoryCurrentRow], links: [StoryLinkRow], sequence: UInt64) {
        var rows: [StoryCurrentRow] = []
        for r in (try? store.rows("SELECT id, kind, strength_milli, half_life_s, born_at, fed_at, faded_at, as_of, read_milli FROM current ORDER BY id", [])) ?? [] {
            guard r.count == 9, let id = r[0], let kind = r[1], let strength = r[2].flatMap({ Int($0) }), let half = r[3].flatMap({ Int($0) }),
                  let born = r[4].flatMap({ Int64($0) }), let fed = r[5].flatMap({ Int64($0) }), let asOf = r[7].flatMap({ Int64($0) }), let read = r[8].flatMap({ Int($0) }) else { continue }
            let shares: [(source: String, milli: Int)] = ((try? store.rows("SELECT source, milli FROM current_share WHERE current_id = ? ORDER BY source", [.text(id)])) ?? []).compactMap { s in
                guard let source = s[0], let milli = s[1].flatMap({ Int($0) }) else { return nil }
                return (source, milli)
            }
            rows.append(StoryCurrentRow(id: id, kind: kind, strengthMilli: strength, halfLifeSeconds: half, bornAt: born, fedAt: fed, fadedAt: r[6].flatMap { Int64($0) }, asOf: asOf, readMilli: read, shares: shares))
        }
        let links: [StoryLinkRow] = ((try? store.rows("SELECT entity_id, current_id, weight FROM entity_current ORDER BY entity_id, current_id", [])) ?? []).compactMap { r in
            guard let e = r[0], let c = r[1], let w = r[2].flatMap({ Int($0) }) else { return nil }
            return StoryLinkRow(entityID: e, currentID: c, weight: w)
        }
        return (rows, links, meta("currents_seq").flatMap { UInt64($0) } ?? 0)
    }

    // MARK: Ask inputs (chunk 3.7)

    /// Each current's kind, saved strength and the time that strength is as of (the time it was fed when none was saved). Only the current table is
    /// read: the private links and the shares stay out of the ask.
    func askCurrents() -> [(kind: String, milli: Int, asOf: Int64)] {
        ((try? store.rows("SELECT kind, strength_milli, CASE WHEN as_of > 0 THEN as_of ELSE fed_at END FROM current ORDER BY id", [])) ?? []).compactMap { r in
            guard r.count == 3, let kind = r[0], let milli = r[1].flatMap({ Int($0) }), let asOf = r[2].flatMap({ Int64($0) }) else { return nil }
            return (kind, milli, asOf)
        }
    }

    /// The newest `limit` story log summaries, oldest first.
    func recentLog(limit: Int) -> [String] {
        ((try? store.rows("SELECT summary FROM (SELECT summary, at, rowid AS n FROM story_log ORDER BY at DESC, n DESC LIMIT ?) ORDER BY at, n", [.int(Int64(limit))])) ?? []).compactMap { $0.first ?? nil }
    }

    static let askSlots = ["am", "pm", "event"]
    static let askStates = ["written", "answered", "declined", "expired", "local"]

    /// A new ask row in state `written` (the file is written next). The first write counts as its first try.
    func insertAsk(id: String, day: String, slot: String, madeAt: Date, tries: Int = 1) throws {
        guard StoryText.isID(id, prefix: "a"), Self.askSlots.contains(slot) else { throw StoryError(message: "bad ask") }
        try store.execute("INSERT INTO story_ask(id, day, slot, made_at, state, tries) VALUES (?, ?, ?, ?, 'written', ?)",
                          [.text(id), .text(day), .text(slot), .int(Int64(madeAt.timeIntervalSince1970)), .int(Int64(tries))])
    }

    func setAskState(_ id: String, _ state: String) throws {
        guard Self.askStates.contains(state) else { throw StoryError(message: "bad ask state") }
        try store.execute("UPDATE story_ask SET state = ? WHERE id = ?", [.text(state), .text(id)])
    }

    /// One `story_ask` row.
    struct StoryAskRow: Equatable {
        let id: String
        let day: String
        let slot: String
        let madeAt: Int64
        let state: String
        let tries: Int
    }

    private func askRows(where clause: String, _ args: [SQLValue]) -> [StoryAskRow] {
        ((try? store.rows("SELECT id, day, slot, made_at, state, tries FROM story_ask WHERE \(clause) ORDER BY made_at, id", args)) ?? []).compactMap { r in
            guard r.count == 6, let id = r[0], let day = r[1], let slot = r[2], let at = r[3].flatMap({ Int64($0) }), let state = r[4], let tries = r[5].flatMap({ Int($0) }) else { return nil }
            return StoryAskRow(id: id, day: day, slot: slot, madeAt: at, state: state, tries: tries)
        }
    }

    /// The ask rows of a local day, oldest first.
    func asks(day: String) -> [StoryAskRow] { askRows(where: "day = ?", [.text(day)]) }

    func ask(_ id: String) -> StoryAskRow? { askRows(where: "id = ?", [.text(id)]).first }

    /// A slot taken by the local director with no ask sent: a row in state `local` with no tries, so the cadence counts the slot as covered
    /// and not as a try against the day's budget.
    func insertLocalAsk(day: String, slot: String, at: Date) throws {
        guard Self.askSlots.contains(slot) else { throw StoryError(message: "bad ask") }
        try store.execute("INSERT INTO story_ask(id, day, slot, made_at, state, tries) VALUES (?, ?, ?, ?, 'local', 0)",
                          [.text(Self.newID("a")), .text(day), .text(slot), .int(Int64(at.timeIntervalSince1970))])
    }

    /// One line for the story log. The summary is 1 to 80 clean characters.
    func insertLog(day: String, at: Date, summary: String) throws {
        guard (1...80).contains(summary.count), StoryText.isClean(summary) else { throw StoryError(message: "bad log summary") }
        try store.execute("INSERT INTO story_log(day, at, summary) VALUES (?, ?, ?)", [.text(day), .int(Int64(at.timeIntervalSince1970)), .text(summary)])
    }

    /// Every stored Slack display name (any row, picked or left). Only `StoryReply` reads this, to check a model reply against it.
    func slackNames() -> [String] {
        ((try? store.rows("SELECT name FROM slack_name", [])) ?? []).compactMap { $0.first ?? nil }
    }

    /// Counts a thing the story asked to have. A repeat of the same kind and note adds 1 and moves `last_at`.
    func addWant(kind: String, note: String, at: Date) throws {
        guard StoryText.isKindToken(kind), (1...48).contains(note.count), StoryText.isClean(note) else { throw StoryError(message: "bad want") }
        let t = Int64(at.timeIntervalSince1970)
        try store.execute("""
            INSERT INTO story_want(kind, note, n, first_at, last_at) VALUES (?, ?, 1, ?, ?)
            ON CONFLICT(kind, note) DO UPDATE SET n = n + 1, last_at = excluded.last_at
            """, [.text(kind), .text(note), .int(t), .int(t)])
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

    // MARK: Storage bounds (chunk 3.12)

    /// One transaction that keeps the story tables bounded (the windows are in `Limits`). "Older than" is strictly before now minus the window.
    /// Gone entities that nothing refers to any more are folded into `entity_archive`; a referenced one waits for a later run.
    func thinStory(now: Date) throws {
        let t = Int64(now.timeIntervalSince1970)
        let old = t - Int64(Limits.archiveAfterDays) * 86_400
        try store.transaction { db in
            try db.exec("DELETE FROM interpretation WHERE expires_at <= ?", [.int(t)])
            try db.exec("DELETE FROM story_ask WHERE made_at < ?", [.int(t - Int64(Limits.asksKeepDays) * 86_400)])
            try db.exec("DELETE FROM story_log WHERE rowid NOT IN (SELECT rowid FROM story_log ORDER BY at DESC, rowid DESC LIMIT ?)", [.int(Int64(Limits.logKeep))])
            try db.exec("DELETE FROM story_beat WHERE at < ? AND id NOT IN (SELECT beat_id FROM interpretation WHERE beat_id IS NOT NULL)", [.int(old)])
            // A hidden plant stays: a late one still sprouts.
            try db.exec("DELETE FROM plant WHERE state IN ('sprouted','dropped') AND due_to < ?", [.int(old)])
            try Self.archiveGone(db, before: old)
        }
    }

    /// Inside the caller's transaction: counts and names each unreferenced gone entity under its (UTC day it went, role), then deletes it.
    private static func archiveGone(_ db: WorldConnection, before cutoff: Int64) throws {
        let rows = try db.rows("""
            SELECT id, date(gone_at, 'unixepoch'), role, name FROM entity AS e
            WHERE state = 'gone' AND gone_at < ?
              AND NOT EXISTS(SELECT 1 FROM story_beat_who WHERE entity_id = e.id)
              AND NOT EXISTS(SELECT 1 FROM story_beat WHERE who1 = e.id OR who2 = e.id OR place_entity = e.id)
              AND NOT EXISTS(SELECT 1 FROM interpretation WHERE entity_id = e.id)
              AND NOT EXISTS(SELECT 1 FROM plant WHERE target_entity = e.id)
            ORDER BY gone_at, id
            """, [.int(cutoff)])
        var groups: [[String]: [(id: String, name: String)]] = [:]
        for r in rows {
            guard r.count == 4, let id = r[0], let day = r[1], let role = r[2], let name = r[3] else { continue }
            groups[[day, role], default: []].append((id, name))
        }
        for (key, gone) in groups {
            let args: [SQLValue] = [.text(key[0]), .text(key[1])]
            var summary = try db.scalar("SELECT summary FROM entity_archive WHERE day = ? AND role = ?", args) ?? ""
            // Whole names while they fit the column's 80 characters; `n` counts every one.
            for e in gone {
                let next = summary.isEmpty ? e.name : summary + ", " + e.name
                if next.count > 80 { break }
                summary = next
            }
            try db.exec("""
                INSERT INTO entity_archive(day, role, n, summary) VALUES (?, ?, ?, ?)
                ON CONFLICT(day, role) DO UPDATE SET n = n + excluded.n, summary = excluded.summary
                """, args + [.int(Int64(gone.count)), .text(summary)])
            for e in gone { try db.exec("DELETE FROM entity WHERE id = ?", [.text(e.id)]) }
        }
    }

    // MARK: New world

    /// Inside the caller's transaction: empties every story table and moves `world_epoch` up by one. Slack names, facts, connectors and jobs stay.
    static func clearWorld(_ db: WorldConnection) throws {
        for table in storyTables { try db.exec("DELETE FROM \(table)") }   // fixed names from the list above, never data
        try db.exec("UPDATE story_meta SET v = CAST(CAST(v AS INTEGER) + 1 AS TEXT) WHERE k = 'world_epoch'")
    }
}
