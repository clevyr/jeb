// The dev canon log's line writer: one log line for a save to the canon (an add, or a change worth reading), nil when nothing changed.
// Pure: it takes the previous value and the new one and a calendar for the clock times, and reads nothing else. The app's dev build wraps
// its CanonStore in DevCanonLog (desktop/src/DevCanonLog.swift), which calls these on every save.

import Foundation

public enum CanonDiff {
    /// An entity save. A new entity, a state or anchor change and a leaving to `gone` each log; a bump of `seenAt` or `daysSeen` alone does not,
    /// so the log is not flooded on every sighting.
    public static func entity(old: CanonEntity?, new: CanonEntity) -> String? {
        guard let old else {
            return "sim: + entity \(new.id) \(new.role.rawValue) \"\(new.name)\" (\(new.kind), \(new.origin.rawValue))"
        }
        if new.state == .gone && old.state != .gone {
            return "sim: - entity \(new.id) \"\(new.name)\" gone"
        }
        var parts: [String] = []
        if old.state != new.state { parts.append("state \(old.state.rawValue)→\(new.state.rawValue)") }
        if old.anchor != new.anchor { parts.append("anchor \(old.anchor)→\(new.anchor)") }
        return parts.isEmpty ? nil : "sim: ~ entity \(new.id) \"\(new.name)\" " + parts.joined(separator: " ")
    }

    /// A beat save: the add with its local time, or a state change.
    public static func beat(old: StoryBeat?, new: StoryBeat, calendar: Calendar) -> String? {
        guard let old else {
            let who = new.who.joined(separator: ",")
            return "sim: + beat \(new.id) \(new.day) \(clock(new.at, calendar: calendar)) \(new.kind.rawValue) who=[\(who)] \"\(new.short)\" (\(new.author.rawValue))"
        }
        return old.state == new.state ? nil : "sim: ~ beat \(new.id) \(old.state.rawValue)→\(new.state.rawValue)"
    }

    /// A plant save: the add with its target and due day, or a state change.
    public static func plant(old: Plant?, new: Plant, calendar: Calendar) -> String? {
        guard let old else {
            return "sim: + plant \(new.id) \(new.kind) target=\(new.targetEntity ?? "-") due \(day(new.dueFrom, calendar: calendar))"
        }
        return old.state == new.state ? nil : "sim: ~ plant \(new.id) \(old.state.rawValue)→\(new.state.rawValue)"
    }

    /// An interpretation save: only an add is logged.
    public static func interpretation(old: Interpretation?, new: Interpretation) -> String? {
        old == nil ? "sim: + interpretation \(new.id) \(new.currentID) \"\(new.gist)\"" : nil
    }

    private static func formatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    private static func clock(_ date: Date, calendar: Calendar) -> String { formatter("HH:mm", calendar: calendar).string(from: date) }
    private static func day(_ date: Date, calendar: Calendar) -> String { formatter("yyyy-MM-dd", calendar: calendar).string(from: date) }
}
