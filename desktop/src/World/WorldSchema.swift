// The world store's schema and its ordered migrations (docs/design/connectors.md, 3.13). Foundation + SQLite3 only,
// so the world test compiles it standalone. Written to the SQLite 3.37 feature set: STRICT, UPSERT and RETURNING are
// fine; no JSON functions, no FTS5. Times are INTEGER unix seconds; days are TEXT 'YYYY-MM-DD'.
//
// A migration is a closure that runs inside the store's own BEGIN IMMEDIATE ... COMMIT. It must not open a
// transaction itself. The store sets `user_version` and writes the migration_log row in the same transaction after
// the closure returns, so a throw here rolls everything back and leaves `user_version` where it was.

import Foundation
import SQLite3

/// What a migration may know about its run. `home` is the data folder (S2's import reads the JSON files from here).
struct MigrationContext {
    let home: String
    let now: Date
    var sources: [ImportSource] = WorldImport.sources
    var log: (String) -> Void = WorldImport.defaultLog
}

struct WorldMigration {
    let version: Int
    let apply: (WorldConnection, MigrationContext) throws -> Void
}

enum WorldSchema {
    /// The schema number this build writes. A database with a larger `user_version` is left alone.
    static let current = 8

    static let migrations: [WorldMigration] = [
        WorldMigration(version: 1, apply: migration1),
        WorldMigration(version: 2, apply: migration2),
        WorldMigration(version: 3, apply: migration3),
        WorldMigration(version: 4, apply: migration4),
        WorldMigration(version: 5, apply: migration5),
        WorldMigration(version: 6, apply: migration6),
        WorldMigration(version: 7, apply: migration7),
        WorldMigration(version: 8, apply: migration8),
    ]

    static let tableNames = [
        "raw_fact", "raw_day", "chronicle_day", "job_state", "migration_log", "import_log",
        "connector", "connector_value", "observed_seq", "slack_name",
        "story_meta", "entity", "entity_current", "local_name", "current", "current_share", "interpretation", "plant", "story_beat_who", "story_beat", "story_log",
        "story_thread", "story_ask", "story_want", "entity_archive", "entity_sprite",
    ]

    /// Migration 1: the first schema. Hook point for chunk 2d S2: the one-time JSON import runs at the end of this
    /// function, inside the same transaction, so a failed import rolls the schema back too.
    static func migration1(_ db: WorldConnection, _ context: MigrationContext) throws {
        for sql in migration1Statements { try db.exec(sql) }
        try importLegacyData(db, context)
    }

    /// Migration 2 (connectors.md 3.15): what each connector last reported, for world-view.json, and the sequence numbers an observer has seen.
    static func migration2(_ db: WorldConnection, _ context: MigrationContext) throws {
        for sql in migration2Statements { try db.exec(sql) }
    }

    /// Migration 3 (Slack Whitelist): the names of the Slack channels and people the owner picked, kept so the picker can show them later.
    static func migration3(_ db: WorldConnection, _ context: MigrationContext) throws {
        for sql in migration3Statements { try db.exec(sql) }
    }

    /// Migration 4 (Slack Whitelist): when each saved name was last confirmed against Slack, so the People search can skip Slack for names that are fresh.
    static func migration4(_ db: WorldConnection, _ context: MigrationContext) throws {
        for sql in migration4Statements { try db.exec(sql) }
    }

    /// Migration 5 (story engine, chunk 3.2): the story tables. The unused `townsfolk` table, its trigger and the old `local_name` go; any legacy
    /// rows are copied into `entity` first (origin legacy). A row whose name does not fit the entity name rule is skipped and logged by id only.
    static func migration5(_ db: WorldConnection, _ context: MigrationContext) throws {
        let legacy = try db.rows("""
            SELECT t.id, t.character, t.first_seen, t.last_seen, t.dormant, l.name
            FROM townsfolk t LEFT JOIN local_name l ON l.folk_id = t.id ORDER BY t.first_seen, t.id
            """)
        for sql in migration5DropStatements { try db.exec(sql) }
        for sql in migration5Statements { try db.exec(sql) }
        try StoryStore.seedMeta(db)
        var taken = Set<String>()
        for row in legacy {
            let oldID = row[0] ?? "?"
            guard let name = row[5], StoryText.isEntityName(name), !taken.contains(name.lowercased()) else {
                context.log("migration 5 skipped legacy townsfolk \(oldID): no usable name")
                continue
            }
            taken.insert(name.lowercased())
            let character = row[1] ?? ""
            let kind = StoryText.legacyKind(character)
            let trait = StoryText.legacyTrait(character, fallback: kind)
            try db.exec("""
                INSERT INTO entity(id, origin, plugin, role, name, kind, look, trait, state, anchor, days_seen, made_at, seen_at, gone_at)
                VALUES (?, 'legacy', 'core', 'figure', ?, ?, ?, ?, ?, 0, 0, ?, ?, NULL)
                """, [.text(StoryStore.newID("e")), .text(name), .text(kind), .text(StoryStore.legacyLook), .text(trait),
                      .text(row[4] == "1" ? "dormant" : "here"), .int(Int64(row[2] ?? "0") ?? 0), .int(Int64(row[3] ?? "0") ?? 0)])
        }
    }

    /// The one-time JSON import (WorldImport.swift). Runs inside the migration transaction.
    static func importLegacyData(_ db: WorldConnection, _ context: MigrationContext) throws {
        try WorldImport.run(db, context)
    }

    private static let migration1Statements = [
        """
        CREATE TABLE raw_fact(
            id INTEGER PRIMARY KEY,
            plugin TEXT NOT NULL,
            kind TEXT NOT NULL,
            at INTEGER NOT NULL,
            e1 TEXT,
            e2 TEXT,
            n INTEGER
        ) STRICT
        """,
        "CREATE INDEX raw_fact_plugin_kind_at ON raw_fact(plugin, kind, at)",
        """
        CREATE TABLE raw_day(
            day TEXT NOT NULL,
            plugin TEXT NOT NULL,
            kind TEXT NOT NULL,
            e1 TEXT NOT NULL DEFAULT '',
            count INTEGER NOT NULL,
            sum INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(day, plugin, kind, e1)
        ) STRICT
        """,
        """
        CREATE TABLE chronicle_day(
            day TEXT NOT NULL,
            kind TEXT NOT NULL,
            e1 TEXT NOT NULL DEFAULT '',
            n INTEGER NOT NULL,
            PRIMARY KEY(day, kind, e1)
        ) STRICT
        """,
        """
        CREATE TABLE townsfolk(
            id TEXT PRIMARY KEY,
            character TEXT NOT NULL,
            first_seen INTEGER NOT NULL,
            last_seen INTEGER NOT NULL,
            dormant INTEGER NOT NULL DEFAULT 0 CHECK(dormant IN (0,1))
        ) STRICT
        """,
        """
        CREATE TRIGGER townsfolk_character_once BEFORE UPDATE OF character ON townsfolk
        WHEN NEW.character IS NOT OLD.character
        BEGIN SELECT RAISE(ABORT, 'character is written once'); END
        """,
        """
        CREATE TABLE local_name(
            folk_id TEXT PRIMARY KEY REFERENCES townsfolk(id) ON DELETE CASCADE,
            name TEXT NOT NULL CHECK(length(name) BETWEEN 1 AND 32)
        ) STRICT
        """,
        """
        CREATE TABLE job_state(
            plugin TEXT NOT NULL,
            job TEXT NOT NULL,
            last_run INTEGER,
            last_outcome TEXT,
            crashes INTEGER NOT NULL DEFAULT 0,
            parked INTEGER NOT NULL DEFAULT 0,
            version TEXT,
            PRIMARY KEY(plugin, job)
        ) STRICT
        """,
        "CREATE TABLE migration_log(version INTEGER PRIMARY KEY, at INTEGER NOT NULL) STRICT",
        """
        CREATE TABLE import_log(
            source TEXT PRIMARY KEY,
            outcome TEXT NOT NULL,
            rows INTEGER NOT NULL DEFAULT 0,
            at INTEGER NOT NULL,
            moved INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """,
    ]

    private static let migration2Statements = [
        """
        CREATE TABLE connector(
            plugin TEXT PRIMARY KEY,
            via TEXT NOT NULL CHECK(via IN ('host','observe')),
            state TEXT NOT NULL,
            fresh_at INTEGER NOT NULL CHECK(fresh_at >= 0),
            changed_at INTEGER NOT NULL CHECK(changed_at >= 0)
        ) STRICT
        """,
        """
        CREATE TABLE connector_value(
            plugin TEXT NOT NULL,
            kind TEXT NOT NULL,
            source TEXT NOT NULL CHECK(source IN ('serve','job','observe')),
            e1 TEXT,
            n INTEGER CHECK(n IS NULL OR n >= 0),
            at INTEGER NOT NULL CHECK(at >= 0),
            PRIMARY KEY(plugin, kind, source)
        ) STRICT
        """,
        """
        CREATE TABLE observed_seq(
            token TEXT NOT NULL,
            q INTEGER NOT NULL,
            at INTEGER NOT NULL,
            PRIMARY KEY(token, q)
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// `left_at` NULL means the ID is picked now; a name once picked is never deleted, only marked as left (the person may leave the Jeb world later).
    private static let migration3Statements = [
        """
        CREATE TABLE slack_name(
            id TEXT PRIMARY KEY CHECK(length(id) BETWEEN 9 AND 15),
            kind TEXT NOT NULL CHECK(kind IN ('channel','person')),
            name TEXT NOT NULL CHECK(length(name) BETWEEN 1 AND 80),
            saved_at INTEGER NOT NULL,
            named_at INTEGER NOT NULL,
            left_at INTEGER
        ) STRICT
        """,
    ]

    /// SQLite 3.37 needs a DEFAULT to add a NOT NULL column, so it starts at 0 and the UPDATE gives every saved row the time its name was last set.
    private static let migration4Statements = [
        "ALTER TABLE slack_name ADD COLUMN checked_at INTEGER NOT NULL DEFAULT 0",
        "UPDATE slack_name SET checked_at = named_at",
    ]

    /// Migration 6 (story engine, chunk 3.4): the currents' saved form. A current keeps what each source kind put into it (`current_share`,
    /// thousandths, an enum-only source), the time those shares were last brought up to date (`as_of`) and the strength the director last
    /// read (`read_milli`). SQLite 3.37 adds a NOT NULL column only with a constant DEFAULT, so both start at 0 on any existing row.
    static func migration6(_ db: WorldConnection, _ context: MigrationContext) throws {
        for sql in migration6Statements { try db.exec(sql) }
    }

    private static let migration6Statements = [
        "ALTER TABLE current ADD COLUMN as_of INTEGER NOT NULL DEFAULT 0 CHECK(as_of >= 0)",
        "ALTER TABLE current ADD COLUMN read_milli INTEGER NOT NULL DEFAULT 0 CHECK(read_milli BETWEEN 0 AND 1000)",
        """
        CREATE TABLE current_share(
            current_id TEXT NOT NULL REFERENCES current(id) ON DELETE CASCADE,
            source TEXT NOT NULL CHECK(source IN ('sessions','workday','slack')),
            milli INTEGER NOT NULL CHECK(milli BETWEEN 0 AND 1000),
            PRIMARY KEY(current_id, source)
        ) STRICT
        """,
    ]

    /// Migration 7 (story engine): a beat names any number of entities. `story_beat_who` holds them in order (`ord` from 0, an entity once per beat),
    /// and the two entity ids already in `story_beat.who1` and `who2` are copied across. Those two columns stay: SQLite cannot DROP a column that
    /// carries a foreign key, and a table rebuild is not worth it. Nothing reads or writes them any more, so a new row leaves them NULL.
    static func migration7(_ db: WorldConnection, _ context: MigrationContext) throws {
        for sql in migration7Statements { try db.exec(sql) }
    }

    /// Migration 8 (story engine, chunk 3.17): the sprite the director drew for an entity. Written once (only `hidden` changes) and gone
    /// with its entity.
    static func migration8(_ db: WorldConnection, _ context: MigrationContext) throws {
        for sql in migration8Statements { try db.exec(sql) }
    }

    private static let migration8Statements = [
        """
        CREATE TABLE entity_sprite(
            entity_id TEXT PRIMARY KEY REFERENCES entity(id) ON DELETE CASCADE,
            w INTEGER NOT NULL CHECK(w BETWEEN 6 AND 16),
            h INTEGER NOT NULL CHECK(h BETWEEN 6 AND 16),
            frames INTEGER NOT NULL CHECK(frames BETWEEN 1 AND 2),
            rows TEXT NOT NULL CHECK(length(CAST(rows AS BLOB)) BETWEEN 2 AND 2048),
            made_at INTEGER NOT NULL CHECK(made_at >= 0),
            hidden INTEGER NOT NULL DEFAULT 0 CHECK(hidden IN (0,1))
        ) STRICT
        """,
        """
        CREATE TRIGGER entity_sprite_once BEFORE UPDATE OF w, h, frames, rows ON entity_sprite
        BEGIN SELECT RAISE(ABORT, 'a sprite is written once'); END
        """,
    ]

    private static let migration7Statements = [
        """
        CREATE TABLE story_beat_who(
            beat_id TEXT NOT NULL REFERENCES story_beat(id) ON DELETE CASCADE,
            ord INTEGER NOT NULL CHECK(ord >= 0),
            entity_id TEXT NOT NULL REFERENCES entity(id),
            PRIMARY KEY(beat_id, ord),
            UNIQUE(beat_id, entity_id)
        ) STRICT
        """,
        "INSERT INTO story_beat_who(beat_id, ord, entity_id) SELECT id, 0, who1 FROM story_beat WHERE who1 IS NOT NULL",
        "INSERT INTO story_beat_who(beat_id, ord, entity_id) SELECT id, CASE WHEN who1 IS NULL THEN 0 ELSE 1 END, who2 FROM story_beat WHERE who2 IS NOT NULL AND who2 IS NOT who1",
    ]

    private static let migration5DropStatements = [
        "DROP TRIGGER townsfolk_character_once",
        "DROP TABLE local_name",
        "DROP TABLE townsfolk",
    ]

    /// Patterns are GLOB, not REGEXP (SQLite's REGEXP is not built in); StoryStore and StoryText check the same rules in Swift.
    /// Times are INTEGER unix seconds, days TEXT 'YYYY-MM-DD', ids a one-letter prefix plus lowercase hex.
    private static let migration5Statements = [
        "CREATE TABLE story_meta(k TEXT PRIMARY KEY CHECK(length(k) BETWEEN 1 AND 32), v TEXT NOT NULL CHECK(length(v) BETWEEN 1 AND 64)) STRICT",
        """
        CREATE TABLE entity(
            id TEXT PRIMARY KEY CHECK(length(id) = 13 AND substr(id, 1, 1) = 'e' AND substr(id, 2) NOT GLOB '*[^0-9a-f]*'),
            origin TEXT NOT NULL CHECK(origin IN ('director','local','addon','legacy')),
            plugin TEXT NOT NULL CHECK(length(plugin) BETWEEN 1 AND 64),
            role TEXT NOT NULL CHECK(role IN ('figure','place','thing')),
            name TEXT NOT NULL CHECK(length(name) BETWEEN 2 AND 24 AND substr(name, 1, 1) GLOB '[A-Za-z]' AND name NOT GLOB '*[^A-Za-z .''-]*'),
            kind TEXT NOT NULL CHECK(length(kind) BETWEEN 1 AND 16 AND substr(kind, 1, 1) GLOB '[a-z]' AND kind NOT GLOB '*[^a-z -]*'),
            look TEXT NOT NULL CHECK(length(look) BETWEEN 2 AND 512),
            trait TEXT NOT NULL CHECK(length(trait) BETWEEN 1 AND 48),
            state TEXT NOT NULL DEFAULT 'new' CHECK(state IN ('new','here','dormant','leaving','gone')),
            anchor INTEGER NOT NULL DEFAULT 0 CHECK(anchor IN (0,1)),
            days_seen INTEGER NOT NULL DEFAULT 0 CHECK(days_seen >= 0),
            made_at INTEGER NOT NULL CHECK(made_at >= 0),
            seen_at INTEGER NOT NULL CHECK(seen_at >= 0),
            gone_at INTEGER CHECK(gone_at IS NULL OR gone_at >= 0)
        ) STRICT
        """,
        "CREATE UNIQUE INDEX entity_name_live ON entity(name COLLATE NOCASE) WHERE state <> 'gone'",
        """
        CREATE TRIGGER entity_name_once BEFORE UPDATE OF name ON entity
        WHEN NEW.name IS NOT OLD.name
        BEGIN SELECT RAISE(ABORT, 'name is written once'); END
        """,
        """
        CREATE TRIGGER entity_trait_once BEFORE UPDATE OF trait ON entity
        WHEN NEW.trait IS NOT OLD.trait
        BEGIN SELECT RAISE(ABORT, 'trait is written once'); END
        """,
        """
        CREATE TABLE current(
            id TEXT PRIMARY KEY CHECK(length(id) BETWEEN 2 AND 13 AND substr(id, 1, 1) = 'c' AND substr(id, 2) NOT GLOB '*[^0-9a-f]*'),
            kind TEXT NOT NULL CHECK(length(kind) BETWEEN 1 AND 24 AND substr(kind, 1, 1) GLOB '[a-z]' AND kind NOT GLOB '*[^a-z_]*'),
            strength_milli INTEGER NOT NULL CHECK(strength_milli BETWEEN 0 AND 1000),
            half_life_s INTEGER NOT NULL CHECK(half_life_s > 0),
            born_at INTEGER NOT NULL CHECK(born_at >= 0),
            fed_at INTEGER NOT NULL CHECK(fed_at >= 0),
            faded_at INTEGER CHECK(faded_at IS NULL OR faded_at >= 0)
        ) STRICT
        """,
        """
        CREATE TABLE entity_current(
            entity_id TEXT NOT NULL REFERENCES entity(id) ON DELETE CASCADE,
            current_id TEXT NOT NULL REFERENCES current(id) ON DELETE CASCADE,
            weight INTEGER NOT NULL CHECK(weight BETWEEN 0 AND 1000),
            since INTEGER NOT NULL CHECK(since >= 0),
            PRIMARY KEY(entity_id, current_id)
        ) STRICT
        """,
        """
        CREATE TABLE local_name(
            entity_id TEXT PRIMARY KEY REFERENCES entity(id) ON DELETE CASCADE,
            name TEXT NOT NULL CHECK(length(name) BETWEEN 1 AND 32)
        ) STRICT
        """,
        """
        CREATE TABLE story_beat(
            id TEXT PRIMARY KEY CHECK(length(id) BETWEEN 2 AND 13),
            day TEXT NOT NULL CHECK(length(day) = 10),
            at INTEGER NOT NULL CHECK(at >= 0),
            dur_s INTEGER NOT NULL CHECK(dur_s >= 0),
            kind TEXT NOT NULL CHECK(kind IN ('meet','farewell','return','moment','thread','setpiece','teaser')),
            who1 TEXT REFERENCES entity(id),
            who2 TEXT REFERENCES entity(id),
            place_entity TEXT REFERENCES entity(id),
            cue TEXT CHECK(cue IS NULL OR length(cue) BETWEEN 1 AND 32),
            crowd INTEGER NOT NULL DEFAULT 0 CHECK(crowd >= 0),
            line TEXT NOT NULL CHECK(length(line) BETWEEN 1 AND 140),
            short TEXT NOT NULL CHECK(length(short) BETWEEN 1 AND 48),
            author TEXT NOT NULL CHECK(author IN ('haiku','local')),
            state TEXT NOT NULL DEFAULT 'planned' CHECK(state IN ('planned','shown','dropped')),
            reason TEXT CHECK(reason IS NULL OR length(reason) BETWEEN 1 AND 80)
        ) STRICT
        """,
        """
        CREATE TABLE interpretation(
            id TEXT PRIMARY KEY CHECK(length(id) BETWEEN 2 AND 13),
            current_id TEXT NOT NULL REFERENCES current(id) ON DELETE CASCADE,
            entity_id TEXT REFERENCES entity(id),
            beat_id TEXT REFERENCES story_beat(id),
            gist TEXT NOT NULL CHECK(length(gist) BETWEEN 1 AND 48),
            author TEXT NOT NULL CHECK(author IN ('haiku','local')),
            at INTEGER NOT NULL CHECK(at >= 0),
            expires_at INTEGER NOT NULL CHECK(expires_at = at + 1209600)
        ) STRICT
        """,
        """
        CREATE TABLE plant(
            id TEXT PRIMARY KEY CHECK(length(id) BETWEEN 2 AND 13),
            author TEXT NOT NULL CHECK(author IN ('haiku','local')),
            made_at INTEGER NOT NULL CHECK(made_at >= 0),
            due_from INTEGER NOT NULL CHECK(due_from >= 0),
            due_to INTEGER NOT NULL,
            kind TEXT NOT NULL CHECK(length(kind) BETWEEN 1 AND 24 AND substr(kind, 1, 1) GLOB '[a-z]' AND kind NOT GLOB '*[^a-z_]*'),
            target_entity TEXT REFERENCES entity(id),
            payload TEXT NOT NULL CHECK(length(CAST(payload AS BLOB)) BETWEEN 2 AND 256),
            state TEXT NOT NULL DEFAULT 'hidden' CHECK(state IN ('hidden','sprouted','dropped')),
            CHECK(due_to - due_from BETWEEN 86400 AND 259200)
        ) STRICT
        """,
        """
        CREATE TABLE story_log(
            day TEXT NOT NULL CHECK(length(day) = 10),
            at INTEGER NOT NULL CHECK(at >= 0),
            summary TEXT NOT NULL CHECK(length(summary) BETWEEN 1 AND 80)
        ) STRICT
        """,
        """
        CREATE TABLE story_thread(
            id TEXT PRIMARY KEY CHECK(length(id) BETWEEN 2 AND 13),
            title TEXT NOT NULL CHECK(length(title) BETWEEN 1 AND 48),
            opened INTEGER NOT NULL CHECK(opened >= 0),
            closed INTEGER CHECK(closed IS NULL OR closed >= 0),
            state TEXT NOT NULL DEFAULT 'open' CHECK(state IN ('open','closed'))
        ) STRICT
        """,
        "CREATE UNIQUE INDEX story_thread_one_open ON story_thread(state) WHERE state = 'open'",
        """
        CREATE TABLE story_ask(
            id TEXT PRIMARY KEY CHECK(length(id) BETWEEN 2 AND 13 AND substr(id, 1, 1) = 'a'),
            day TEXT NOT NULL CHECK(length(day) = 10),
            slot TEXT NOT NULL CHECK(slot IN ('am','pm','event')),
            made_at INTEGER NOT NULL CHECK(made_at >= 0),
            state TEXT NOT NULL DEFAULT 'written' CHECK(state IN ('written','answered','declined','expired','local')),
            tries INTEGER NOT NULL DEFAULT 0 CHECK(tries >= 0)
        ) STRICT
        """,
        """
        CREATE TABLE story_want(
            kind TEXT NOT NULL CHECK(length(kind) BETWEEN 1 AND 24 AND substr(kind, 1, 1) GLOB '[a-z]' AND kind NOT GLOB '*[^a-z_]*'),
            note TEXT NOT NULL CHECK(length(note) BETWEEN 1 AND 48),
            n INTEGER NOT NULL DEFAULT 1 CHECK(n >= 0),
            first_at INTEGER NOT NULL CHECK(first_at >= 0),
            last_at INTEGER NOT NULL CHECK(last_at >= 0),
            PRIMARY KEY(kind, note)
        ) STRICT
        """,
        """
        CREATE TABLE entity_archive(
            day TEXT NOT NULL CHECK(length(day) = 10),
            role TEXT NOT NULL CHECK(role IN ('figure','place','thing')),
            n INTEGER NOT NULL CHECK(n >= 0),
            summary TEXT NOT NULL CHECK(length(summary) BETWEEN 1 AND 80),
            PRIMARY KEY(day, role)
        ) STRICT
        """,
    ]
}
