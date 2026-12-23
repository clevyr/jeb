// Doctor: the closing summary (steps de-duplicated, in priority order, numbered; "All good." when nothing failed).
import Foundation

func doctorTests(_ t: Tester) {
    t.test("doctorSummary says All good. when nothing failed") {
        t.eq(doctorSummary(steps: [], problems: 0), ["All good."])
    }
    t.test("doctorSummary lists each step once, in priority order, numbered, commands padded") {
        let steps: [FixStep] = [.newSession, .resume, .reinstall, .start, .reinstall, .start, .resume]
        let got = doctorSummary(steps: steps, problems: 7)
        t.eq(got, [
            "7 problems. To fix them, in order:",
            "  1. jebctl install         reinstalls the app, background agents and plugin",
            "  2. jebctl start           starts the desktop app",
            "  3. jebctl resume-updates  updates were paused on purpose; check before resuming",
            "  4. Start a new Claude Code session so the plugin loads",
        ])
    }
    t.test("doctorSummary names jebctl by a working path when it is not on PATH") {
        let got = doctorSummary(steps: [.restartAll, .redownload("~/.jeb/bin/jebctl")], problems: 2, jebctl: "~/.local/bin/jebctl")
        t.eq(got, [
            "2 problems. To fix them, in order:",
            "  1. ~/.jeb/bin/jebctl install                                 downloads the release again",
            "  2. ~/.local/bin/jebctl quit, then ~/.local/bin/jebctl start  stops every copy, then starts one",
        ])
    }
    t.test("doctorSummary uses the singular for one problem") {
        t.eq(doctorSummary(steps: [.retry], problems: 1), ["1 problem. To fix it, in order:", "  1. jebctl retry-update  runs the last failed update again"])
    }
    t.test("nextFixStep picks runnable steps in priority order") {
        let steps: [FixStep] = [.update, .newSession, .start, .reinstall]
        t.eq(nextFixStep(steps, tried: []), .reinstall)
        t.eq(nextFixStep(steps, tried: [.reinstall]), .start)
    }
    t.test("nextFixStep skips steps already tried and ones it cannot run") {
        let steps: [FixStep] = [.addPath("jebctl"), .newSession, .network, .start, .update]
        t.eq(nextFixStep(steps, tried: [.start]), .update)
    }
    t.test("nextFixStep leaves update and retry-update alone while updates are paused") {
        t.eq(nextFixStep([.resume, .retry, .update, .start], tried: []), .start)
        t.eq(nextFixStep([.resume, .retry, .update], tried: []), nil)
    }
    t.test("nextFixStep is nil when nothing runnable is left") {
        t.eq(nextFixStep([.resume, .newSession, .addPath("jebctl")], tried: []), nil)
        t.eq(nextFixStep([.start, .update], tried: [.start, .update]), nil)
        t.eq(nextFixStep([], tried: []), nil)
    }
    func ws(_ fields: String) -> Data {
        Data(("{\"v\":1,\"schema\":1,\"check\":\"ok\",\"recovery\":\"none\",\"restoredFrom\":null,\"lastBackup\":null,\"skipped\":[]," + fields + "}").utf8)
    }
    t.test("worldLines prints no group when the status file is missing") {
        t.eq(worldLines(nil), nil)
    }
    t.test("worldLines: a ready store is one ok line") {
        let r = worldLines(ws("\"state\":\"ready\""))
        t.eq(r?.lines, ["  ok    The world store is ready (schema 1, last backup none yet)"])
        t.eq(r?.steps, [])
        t.eq(r?.problems, 0)
        let b = worldLines(Data("{\"v\":1,\"state\":\"ready\",\"schema\":2,\"check\":\"ok\",\"recovery\":\"none\",\"lastBackup\":\"2026-05-20\",\"skipped\":[]}".utf8))
        t.eq(b?.lines, ["  ok    The world store is ready (schema 2, last backup 2026-05-20)"])
    }
    t.test("worldLines: paused jobs get one note per plugin; a missing key means none") {
        let r = worldLines(ws("\"state\":\"ready\",\"parkedJobs\":[\"calendar\",\"sim\"]"))
        t.eq(r?.lines, ["  ok    The world store is ready (schema 1, last backup none yet)",
                        "  note  Jobs for calendar are paused after 3 failures in a row; they resume when the plugin is updated",
                        "  note  Jobs for sim are paused after 3 failures in a row; they resume when the plugin is updated"])
        t.eq(r?.problems, 0)
        t.eq(worldLines(ws("\"state\":\"ready\",\"parkedJobs\":[]"))?.lines.count, 1)
    }
    t.test("worldLines: a too-new store is a FIX with the update step") {
        let r = worldLines(ws("\"state\":\"tooNew\",\"found\":9"))
        t.eq(r?.lines, ["  FIX   The world store was written by a newer Jeb; update this one (connectors run without facts or jobs until then)"])
        t.eq(r?.steps, [.update])
        t.eq(r?.problems, 1)
    }
    t.test("worldLines: cannotOpen, migrationFailed and sqliteTooOld each need a fix") {
        t.eq(worldLines(ws("\"state\":\"cannotOpen\""))?.steps, [.restartAll])
        t.eq(worldLines(ws("\"state\":\"migrationFailed\""))?.steps, [.update])
        t.eq(worldLines(ws("\"state\":\"sqliteTooOld\""))?.steps, [.update])
    }
    t.test("worldLines: a restored store gets a note naming the backup day") {
        let r = worldLines(Data("{\"v\":1,\"state\":\"ready\",\"schema\":1,\"check\":\"ok\",\"recovery\":\"restored\",\"restoredFrom\":\"2026-05-20\",\"lastBackup\":\"2026-05-20\",\"skipped\":[]}".utf8))
        t.eq(r?.lines, ["  ok    The world store is ready (schema 1, last backup 2026-05-20)", "  note  The world store was restored from the backup of 2026-05-20"])
        t.eq(r?.problems, 0)
    }
    t.test("worldLines: a fresh store gets a note") {
        let r = worldLines(Data("{\"v\":1,\"state\":\"ready\",\"schema\":1,\"check\":\"ok\",\"recovery\":\"fresh\",\"lastBackup\":null,\"skipped\":[]}".utf8))
        t.eq(r?.lines.last, "  note  The world store started fresh; the damaged copy was set aside next to it")
        t.eq(r?.problems, 0)
    }
    t.test("worldLines: skipped imports are named in a note") {
        let r = worldLines(Data("{\"v\":1,\"state\":\"ready\",\"schema\":1,\"check\":\"ok\",\"recovery\":\"none\",\"lastBackup\":null,\"skipped\":[\"story.json\",\"townsfolk.json\"]}".utf8))
        t.eq(r?.lines.last, "  note  The first-run import skipped: story.json, townsfolk.json")
    }
    t.test("worldLines: a failed self-check is a FIX") {
        let r = worldLines(Data("{\"v\":1,\"state\":\"ready\",\"check\":\"failed\"}".utf8))
        t.eq(r?.steps, [.restartAll])
    }
    t.test("worldLines: unreadable, unknown-version or unknown-state files are one note") {
        let note = ["  note  The world status file can't be read; Jeb rewrites it the next time it runs"]
        for bad in ["not json", "[]", "{\"v\":2,\"state\":\"ready\"}", "{\"state\":\"ready\"}", "{\"v\":1,\"state\":\"weird\"}", ""] {
            let r = worldLines(Data(bad.utf8))
            t.eq(r?.lines, note, bad)
            t.eq(r?.problems, 0, bad)
        }
    }
}
