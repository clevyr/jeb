// The dev time skip's planner (docs/design/story-engine.md chunk 3.14): where a skip lands and the stops it makes on the way. Pure: the
// caller passes now, the calendar and the working hours; nothing here reads the clock. The app's Dev menu moves the sim clock stop by stop
// (SimClock.skip) and ticks the story driver at each stop, so every slot and day change on the way is seen in order.

import Foundation

public enum TimeSkipKind: Equatable {
    /// A fixed span of hours.
    case hours(Double)
    /// The next ask slot (am or pm) after now, on a working day.
    case nextSlot
    /// The start of the next working window after now (today's, if it has not started).
    case nextMorning
}

public enum TimeSkip {
    /// How far ahead the search for a slot or a working morning looks.
    static let searchDays = 14

    /// Where a skip of `kind` from `now` lands. `first` and `last` are today's first and last activity, which stretch today's window and
    /// so move today's slots (as Cadence.slots does); later days use the plain working hours.
    public static func target(_ kind: TimeSkipKind, now: Date, calendar: Calendar, hours: (start: Int, end: Int),
                              first: Date? = nil, last: Date? = nil) -> Date {
        switch kind {
        case .hours(let h):
            return now.addingTimeInterval(max(0, h) * 3600)
        case .nextSlot:
            for d in 0...searchDays {
                guard let day = dayStart(now, plus: d, calendar: calendar) else { continue }
                let slots = Cadence.slots(on: day, calendar: calendar, hours: hours, first: d == 0 ? first : nil, last: d == 0 ? last : nil)
                if let s = slots.first(where: { $0.at > now }) { return s.at }
            }
        case .nextMorning:
            for d in 0...searchDays {
                guard let day = dayStart(now, plus: d, calendar: calendar), StoryLocal.isWorkingDay(day, calendar: calendar),
                      let start = calendar.date(bySettingHour: hours.start, minute: 0, second: 0, of: day), start > now else { continue }
                return start
            }
        }
        return now.addingTimeInterval(86400)
    }

    /// The stops of a skip from `from` to `to`, oldest first: every ask slot (plain working hours) and every midnight strictly between,
    /// then `to` itself. Empty when `to` is not after `from`.
    public static func stops(from: Date, to: Date, calendar: Calendar, hours: (start: Int, end: Int)) -> [Date] {
        guard to > from else { return [] }
        var out: Set<Date> = [to]
        var d = 0
        while let day = dayStart(from, plus: d, calendar: calendar), day < to {
            if day > from { out.insert(day) }
            for s in Cadence.slots(on: day, calendar: calendar, hours: hours, first: nil, last: nil) where s.at > from && s.at < to {
                out.insert(s.at)
            }
            d += 1
        }
        return out.sorted()
    }

    private static func dayStart(_ date: Date, plus days: Int, calendar: Calendar) -> Date? {
        calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: date))
    }
}

public extension LiveRecord {
    /// The record moved `seconds` later (its two wall-clock fields, `at` and `saidAt`), so a dev build whose sim runs ahead by a skew still
    /// sees the sessions writing now as current (LiveRecord.isCurrent allows ten minutes either way).
    func shifted(by seconds: TimeInterval) -> LiveRecord {
        guard seconds != 0 else { return self }
        var r = self
        r.at += seconds * 1000
        if r.saidAt > 0 { r.saidAt += seconds * 1000 }
        return r
    }
}
