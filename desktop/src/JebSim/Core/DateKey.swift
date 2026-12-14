import Foundation

/// The 'YYYY-MM-DD' key of a moment in a calendar (the clock's own; JebSim never reads the machine's).
public func dateKey(of date: Date, calendar: Calendar) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}
