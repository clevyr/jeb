// Holiday.current: today's holidays for the app, with the JEB_HOLIDAY override. It reads the environment and the clock, which
// JebSim never does (JebSim/Calendar/Holiday.swift holds the rules).

import Foundation
import JebSim

extension Holiday {
    /// JEB_HOLIDAY: `none` is off, a comma list of known names is forced (also under JEB_BENCH, to preview). Otherwise none under
    /// JEB_BENCH (parity, day and smoke stay deterministic whatever the date), else the real current date.
    static func current(env: [String: String] = ProcessInfo.processInfo.environment, now: Date = Date(), calendar: Calendar = .current) -> [String] {
        if let forced = env["JEB_HOLIDAY"] {
            if forced == "none" { return [] }
            let list = forced.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { names.contains($0) }
            if !list.isEmpty { return list }
        }
        if env["JEB_BENCH"] != nil { return [] }
        return active(on: now, calendar: calendar)
    }
}
