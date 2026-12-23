// Checks defaultsSuite (desktop/src/Defaults.swift). Compiled with that file alone by run-defaults-test.sh.

import Foundation

var failures = 0
func check(_ name: String, _ got: String?, _ want: String?) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got ?? "nil"), want \(want ?? "nil")"); failures += 1 }
}

check("bundle id, no env: standard", defaultsSuite(bundleId: "com.jeb.desktop", env: [:]), nil)
check("no bundle id: com.jeb.desktop", defaultsSuite(bundleId: nil, env: [:]), "com.jeb.desktop")
check("other bundle id: com.jeb.desktop", defaultsSuite(bundleId: "x.y", env: [:]), "com.jeb.desktop")
check("env wins over a bare binary", defaultsSuite(bundleId: nil, env: ["JEB_DEFAULTS_SUITE": "com.jeb.desktop.dev"]), "com.jeb.desktop.dev")
check("env wins over the app's bundle id", defaultsSuite(bundleId: "com.jeb.desktop", env: ["JEB_DEFAULTS_SUITE": "com.jeb.desktop.dev"]), "com.jeb.desktop.dev")
check("empty env ignored (bundle id)", defaultsSuite(bundleId: "com.jeb.desktop", env: ["JEB_DEFAULTS_SUITE": ""]), nil)
check("empty env ignored (bare binary)", defaultsSuite(bundleId: nil, env: ["JEB_DEFAULTS_SUITE": ""]), "com.jeb.desktop")

// DF1: storyHours (the "storyHours" key, "8-17"; JEB_STORY_HOURS overrides it; bad values give 8 to 17)
func hours(_ name: String, _ got: (start: Int, end: Int), _ want: String) { check(name, "\(got.start)-\(got.end)", want) }
let suiteName = "com.jeb.desktop.test.\(ProcessInfo.processInfo.processIdentifier)"
let ud = UserDefaults(suiteName: suiteName)!
ud.removePersistentDomain(forName: suiteName)
hours("DF1 nothing set: 8-17", storyHours(settings: ud, env: [:]), "8-17")
ud.set("7-19", forKey: "storyHours")
hours("DF1 the key is read", storyHours(settings: ud, env: [:]), "7-19")
hours("DF1 the env wins over the key", storyHours(settings: ud, env: ["JEB_STORY_HOURS": "10-12"]), "10-12")
hours("DF1 an empty env is ignored", storyHours(settings: ud, env: ["JEB_STORY_HOURS": ""]), "7-19")
hours("DF1 a bad env falls back to 8-17, not to the key", storyHours(settings: ud, env: ["JEB_STORY_HOURS": "soon"]), "8-17")
for bad in ["", "9", "9-", "-17", "17-8", "9-9", "a-b", "8-25", "-1-5", "8-17-20", " 8-17", "8 - 17"] {
    ud.set(bad, forKey: "storyHours")
    hours("DF1 a bad key value (\(bad)) falls back to 8-17", storyHours(settings: ud, env: [:]), "8-17")
}
ud.set(12, forKey: "storyHours")
hours("DF1 a non-string key value falls back to 8-17", storyHours(settings: ud, env: [:]), "8-17")
ud.set("0-24", forKey: "storyHours")
hours("DF1 the widest day is 0-24", storyHours(settings: ud, env: [:]), "0-24")
ud.removePersistentDomain(forName: suiteName)

exit(failures == 0 ? 0 : 1)
