// Limits: the story engine's fixed numbers (docs/design/story-engine.md 2.9). Constants only; the code that uses them lives elsewhere.

import Foundation

public enum Limits {
    // MARK: Population (chunk 3.12 uses these)
    /// A gone entity older than this many days becomes an archive row.
    public static let archiveAfterDays = 90
    /// The story log keeps this many rows.
    public static let logKeep = 200
    /// Asks are kept this many days.
    public static let asksKeepDays = 30
    /// The story's database size that raises a soft warning.
    public static let softWarnBytes = 50 * 1024 * 1024

    // MARK: Spotlight (the ask file)
    public static let askMaxBytes = 6144
    /// Seconds the mod may use an ask after it was made. Under `replyDeadline` by 3 minutes: an ask used at the last moment still has
    /// time for the mod's model call (20 s) and its one retry before the app takes the slot locally.
    public static let askTTL = 720
    public static let castMax = 12
    public static let currentsMax = 8
    public static let recentMax = 6
    public static let doNotRepeatMax = 12

    // MARK: Cadence
    /// Asks a day, retries included.
    public static let asksPerDay = 3
    public static let eventAsksMax = 2
    /// Seconds an event trigger must stay quiet before its ask is made.
    public static let eventDebounce: TimeInterval = 600
    /// Seconds to wait for a reply before the local director takes over.
    public static let replyDeadline: TimeInterval = 900
    /// The working hours when no setting says otherwise.
    public static let defaultHours = (start: 8, end: 17)

    // MARK: Local director
    /// Newcomers one local run may create. Farewells are not capped.
    public static let newcomersPerRun = 2

    // MARK: Catch-up
    /// Seconds away that make a catch-up chapter, and the most it may be before one summary beat takes its place.
    public static let catchUpGap: TimeInterval = 4 * 3600
    public static let catchUpSummaryOver: TimeInterval = 7 * 86_400
    /// The points a chapter is planned at, and the most beats it holds.
    public static let catchUpPoints = 3
    public static let catchUpBeats = 3
}
