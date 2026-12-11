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
    static let current = 4

    static let migrations: [WorldMigration] = [
        WorldMigration(version: 1, apply: migration1),
        WorldMigration(version: 2, apply: migration2),
        WorldMigration(version: 3, apply: migration3),
        WorldMigration(version: 4, apply: migration4),
    ]

    static let tableNames = [
        "raw_fact", "raw_day", "chronicle_day", "townsfolk", "local_name", "job_state", "migration_log", "import_log",
        "connector", "connector_value", "observed_seq", "slack_name",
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
}
