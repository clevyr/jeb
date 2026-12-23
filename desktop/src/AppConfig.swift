// The app's settings from the environment, parsed once: the story, place, time, hour and story-path variables (JEB_NOW, JEB_HOUR,
// JEB_STORY_PATH, JEB_STORY_AUDIT, JEB_BENCH, JEB_HOLIDAY, JEB_STORY_SCALE, JEB_PLACE, JEB_PLACE_SINCE). JebSim reads no
// environment; it gets the `sim` part as its SimConfig.

import Foundation
import JebSim

struct AppConfig {
    /// JEB_NOW: a fixed clock, milliseconds since the epoch.
    var fixedNow: Date?
    /// JEB_HOUR: a fixed hour of the day.
    var fixedHour: Double?
    /// JEB_STORY_PATH: another story.json.
    var storyPath: String?
    /// JEB_STORY_AUDIT=1.
    var storyAudit: Bool
    /// JEB_BENCH is set (any value).
    var bench: Bool
    /// JEB_HOLIDAY: `none` is [], a comma list of known names is that list, anything else is nil (not forced).
    var holidayForced: [String]?
    /// The sim's settings: story scale, where the story starts, a fixed hour.
    var sim: SimConfig

    static func from(_ env: [String: String]) -> AppConfig {
        var forced: [String]?
        if let f = env["JEB_HOLIDAY"] {
            if f == "none" {
                forced = []
            } else {
                let list = f.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { Holiday.names.contains($0) }
                if !list.isEmpty { forced = list }
            }
        }
        return AppConfig(
            fixedNow: env["JEB_NOW"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) },
            fixedHour: env["JEB_HOUR"].flatMap(Double.init),
            storyPath: env["JEB_STORY_PATH"],
            storyAudit: env["JEB_STORY_AUDIT"] == "1",
            bench: env["JEB_BENCH"] != nil,
            holidayForced: forced,
            sim: SimConfig(storyScale: Double(env["JEB_STORY_SCALE"] ?? "") ?? 1, placeSeed: env["JEB_PLACE"],
                           placeSince: Double(env["JEB_PLACE_SINCE"] ?? ""), fixedHour: env["JEB_HOUR"].flatMap(Double.init)))
    }
}

let appConfig = AppConfig.from(ProcessInfo.processInfo.environment)
