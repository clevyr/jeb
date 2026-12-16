// Which UserDefaults suite the app keeps its menu settings in. Pure, so a test compiles it alone
// (desktop/tests/run-defaults-test.sh).

import Foundation

/// The suite name for the settings, or nil for the standard domain. JEB_DEFAULTS_SUITE (non-empty) wins, so a
/// development build (dev/run) keeps its settings apart from the installed app's. Otherwise the app's own bundle
/// id uses the standard domain, which is the same one, and any other run (a bare binary) uses "com.jeb.desktop".
func defaultsSuite(bundleId: String?, env: [String: String]) -> String? {
    if let s = env["JEB_DEFAULTS_SUITE"], !s.isEmpty { return s }
    return bundleId == "com.jeb.desktop" ? nil : "com.jeb.desktop"
}

/// The story's working hours (start hour, end hour) for the ask cadence. The `storyHours` key holds "8-17"; JEB_STORY_HOURS (non-empty)
/// overrides it for development. A value that is not `H-H` with a start from 0 to 23 and an end after it up to 24 gives 8 to 17
/// (the same default as JebSim's Limits; this file is compiled alone, so it repeats the numbers). There is no settings screen yet (PR 5).
func storyHours(settings: UserDefaults, env: [String: String]) -> (start: Int, end: Int) {
    func parse(_ s: String) -> (start: Int, end: Int)? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let start = Int(parts[0]), let end = Int(parts[1]), (0...23).contains(start), (1...24).contains(end), end > start else { return nil }
        return (start, end)
    }
    if let e = env["JEB_STORY_HOURS"], !e.isEmpty { return parse(e) ?? (8, 17) }
    return settings.string(forKey: "storyHours").flatMap(parse) ?? (8, 17)
}
