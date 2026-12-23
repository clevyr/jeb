// Checks devMark and devStatusLine (desktop/src/DevMark.swift). Compiled with that file alone by run-devmark-test.sh.

import Foundation

var failures = 0
func check(_ name: String, _ got: String?, _ want: String?) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got ?? "nil"), want \(want ?? "nil")"); failures += 1 }
}

check("JEB_DEV=1: DEV", devMark(env: ["JEB_DEV": "1"]), "DEV")
check("missing: nil", devMark(env: [:]), nil)
check("empty: nil", devMark(env: ["JEB_DEV": ""]), nil)
check("0: nil", devMark(env: ["JEB_DEV": "0"]), nil)
check("true: nil", devMark(env: ["JEB_DEV": "true"]), nil)
check("yes: nil", devMark(env: ["JEB_DEV": "yes"]), nil)
check("status line in dev", devStatusLine("Jeb is tending the farm", env: ["JEB_DEV": "1"]), "Dev · Jeb is tending the farm")
check("status line, not dev", devStatusLine("Jeb is tending the farm", env: [:]), "Jeb is tending the farm")

func checkBool(_ name: String, _ got: Bool, _ want: Bool) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got), want \(want)"); failures += 1 }
}
checkBool("sample: dev, flag, no bundle", slackSampleOn(env: ["JEB_DEV": "1", "JEB_SLACK_SAMPLE": "1"], bundleId: nil), true)
checkBool("sample: not dev", slackSampleOn(env: ["JEB_SLACK_SAMPLE": "1"], bundleId: nil), false)
checkBool("sample: no flag", slackSampleOn(env: ["JEB_DEV": "1"], bundleId: nil), false)
checkBool("sample: flag 0", slackSampleOn(env: ["JEB_DEV": "1", "JEB_SLACK_SAMPLE": "0"], bundleId: nil), false)
checkBool("sample: flag true", slackSampleOn(env: ["JEB_DEV": "1", "JEB_SLACK_SAMPLE": "true"], bundleId: nil), false)
checkBool("sample: installed bundle", slackSampleOn(env: ["JEB_DEV": "1", "JEB_SLACK_SAMPLE": "1"], bundleId: "com.example.jeb"), false)
checkBool("sample: empty env", slackSampleOn(env: [:], bundleId: nil), false)

exit(failures == 0 ? 0 : 1)
