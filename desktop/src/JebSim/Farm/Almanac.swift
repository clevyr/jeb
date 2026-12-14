// The almanac: the day's calendar flags (almanac.ts dayFlags), the night hours and the moon's phase. Pure; the calendar
// comes in, JebSim never reads the machine's.

import Foundation

/// Night is 21:00 to 06:00.
public func isNightHour(_ hour: Int) -> Bool { hour >= 21 || hour < 6 }

/// The moon's frame (0-7, new to waning) on `date`: its age in the synodic month, in eighths.
public func moonPhase(_ date: Date) -> Int {
    let days = date.timeIntervalSince1970 / 86_400 + 2440587.5 - 2451550.1
    let phase = (days.truncatingRemainder(dividingBy: 29.530588853) / 29.530588853 + 1).truncatingRemainder(dividingBy: 1)
    return Int((phase * 8).rounded()) % 8
}

/// The day's calendar flags (almanac.ts dayFlags).
public struct DayFlags: Equatable {
    public let isPumpkin, isThanksgiving, isChristmas, isGroundhog: Bool

    /// No flag set.
    public static let none = DayFlags()
    private init() { isPumpkin = false; isThanksgiving = false; isChristmas = false; isGroundhog = false }

    public init(_ now: Date, calendar: Calendar) {
        let c = calendar.dateComponents([.year, .month, .day, .weekday], from: now)
        let m = c.month ?? 1, d = c.day ?? 1
        isPumpkin = m == 10 && d >= 25
        isChristmas = m == 12 && d >= 20 && d <= 26
        isGroundhog = m == 2 && d == 2
        // The fourth Thursday of November.
        var thanks = false
        if m == 11 {
            let first = calendar.date(from: DateComponents(year: c.year, month: 11, day: 1))!
            let wd = calendar.component(.weekday, from: first) // 1 = Sunday
            let firstThursday = 1 + (5 - wd + 7) % 7
            thanks = d == firstThursday + 21
        }
        isThanksgiving = thanks
    }
}
