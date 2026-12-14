// Holiday.current: today's holidays for the app, with the JEB_HOLIDAY override (parsed in AppConfig.swift). It reads the clock,
// which JebSim never does (JebSim/Calendar/Holiday.swift holds the rules).

import Foundation
import JebSim

extension Holiday {
    /// JEB_HOLIDAY: `none` is off, a comma list of known names is forced (also under JEB_BENCH, to preview). Otherwise none under
    /// JEB_BENCH (parity, day and smoke stay deterministic whatever the date), else the real current date.
    static func current(config: AppConfig = appConfig, now: Date = Date(), calendar: Calendar = .current) -> [String] {
        if let forced = config.holidayForced { return forced }
        if config.bench { return [] }
        return active(on: now, calendar: calendar)
    }
}
