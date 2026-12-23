// The marker a development build (dev/run sets JEB_DEV=1) shows in the menu bar and the menu, so it is not taken for the
// installed app. Pure, so a test compiles it alone (desktop/tests/run-devmark-test.sh).

import Foundation

/// "DEV" when JEB_DEV is exactly "1", else nil.
func devMark(env: [String: String]) -> String? {
    env["JEB_DEV"] == "1" ? "DEV" : nil
}

/// The menu's status line, prefixed in a development build.
func devStatusLine(_ line: String, env: [String: String]) -> String {
    devMark(env: env) == nil ? line : "Dev · " + line
}

/// Whether the picker is fed made-up sample names: a development build (not an installed bundle) that asks for it.
func slackSampleOn(env: [String: String], bundleId: String?) -> Bool {
    env["JEB_DEV"] == "1" && env["JEB_SLACK_SAMPLE"] == "1" && bundleId == nil
}
