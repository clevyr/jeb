// The farm's festival tint, whole days between date keys and the creative drops on show: the rules from FarmCalendar that
// read a calendar. The calendar (and so its time zone) comes in; nothing here reads the machine's.

import Foundation

/// Whole days from one date key to another in `calendar`'s zone (Int.max when either is not a real date).
public func daysBetween(_ from: String, _ to: String, calendar: Calendar) -> Int {
    func day(_ key: String) -> Date? {
        let n = key.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard n.count == 3, let y = n[0], let m = n[1], let d = n[2],
              let date = calendar.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
        // A date the calendar had to roll over (month 13, day 31 of a short month) is not a real one.
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return c.year == y && c.month == m && c.day == d ? date : nil
    }
    guard let a = day(from), let b = day(to) else { return Int.max }
    return calendar.dateComponents([.day], from: a, to: b).day ?? Int.max
}

extension Farm {
    /// The creative sprites on show now (drops.ts dropLooks): structures, then live decor in its hours; at most 8.
    public func dropLooks(now: Date, calendar: Calendar) -> [(sprite: DropSprite, art: DropArt?)] {
        let today = dateKey(of: now, calendar: calendar), hour = calendar.component(.hour, from: now)
        var out: [(sprite: DropSprite, art: DropArt?)] = []
        func add(_ s: DropSprite) {
            let custom = art.first { $0.id == s.sprite }
            guard dropSpriteNames[s.sprite] != nil || custom != nil, out.count < 8 else { return }
            out.append((s, custom))
        }
        structures.forEach { $0.forEach(add) }
        for item in decor {
            let age = daysBetween(item.day, today, calendar: calendar)
            let live = item.lasts == "week" ? age >= 0 && age < 7 : age == 0
            if live && (item.window.map { hour >= $0.from && hour < $0.to } ?? true) { item.sprites.forEach(add) }
        }
        return out
    }

    public func festivalTint(now: Date, calendar: Calendar) -> String {
        festival.d != "" && festival.d == dateKey(of: now, calendar: calendar) ? festival.tint : ""
    }
}
