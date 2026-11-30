// Follow: the one-version rule (pruneVersions' keep-set), the archive-member safety check, and `update`'s wait loop on the
// pinned clock (Clock.sleep advances JEB_TEST_NOW, so no test really waits).
import Foundation

func followTests(_ t: Tester) {
    func names(_ dir: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() }

    t.test("pruneVersions: only the folder current points to stays; partial downloads always go") {
        let oldHome = envVar("HOME")
        let h = t.scratch("prune") + "/home"
        setEnvVar("HOME", h)
        defer { setEnvVar("HOME", oldHome) }
        let vd = h + "/.jeb/versions"
        for n in ["v1.4.0", "v1.5.0", "v1.6.0", ".v1.7.0.partial", ".other"] { writeFile(vd + "/" + n + "/bundle.json", "{}") }
        try FileManager.default.createSymbolicLink(atPath: h + "/.jeb/current", withDestinationPath: vd + "/v1.5.0")
        pruneVersions()
        t.eq(names(vd), ["v1.5.0"], "only the live folder stays")
        // current does not resolve: nothing goes but the partial download
        for n in ["v1.4.0", ".v1.8.0.partial"] { writeFile(vd + "/" + n + "/bundle.json", "{}") }
        try FileManager.default.removeItem(atPath: h + "/.jeb/current")
        try FileManager.default.createSymbolicLink(atPath: h + "/.jeb/current", withDestinationPath: vd + "/gone")
        pruneVersions()
        t.eq(names(vd), ["v1.4.0", "v1.5.0"], "dangling current keeps every real version")
    }

    t.test("unsafeMemberReason: rejects links, absolute and .. names and escapes; allows plain members") {
        let dest = t.scratch("extract")
        let outside = t.scratch("extract-outside")
        try FileManager.default.createSymbolicLink(atPath: dest + "/link", withDestinationPath: outside)
        t.eq(unsafeMemberReason(name: "a/b.txt", regular: true, directory: false, dest: dest), nil)
        t.eq(unsafeMemberReason(name: "a", regular: false, directory: true, dest: dest), nil)
        t.check(unsafeMemberReason(name: "x", regular: false, directory: false, dest: dest) != nil, "a symlink or device member")
        t.check(unsafeMemberReason(name: "/etc/passwd", regular: true, directory: false, dest: dest) != nil, "absolute")
        t.check(unsafeMemberReason(name: "a/../../b", regular: true, directory: false, dest: dest) != nil, "..")
        t.check(unsafeMemberReason(name: "..", regular: false, directory: true, dest: dest) != nil, "bare ..")
        t.check(unsafeMemberReason(name: "link/evil", regular: true, directory: false, dest: dest) != nil, "through a symlink out of dest")
        t.eq(unsafeMemberReason(name: "a..b/c", regular: true, directory: false, dest: dest), nil, "a dotted name is not ..")
    }

    t.test("waitForUpdate: polls on the injected clock until the final line or the deadline") {
        let oldState = envVar("JEB_HOME")
        let state = t.scratch("wait") + "/state"
        setEnvVar("JEB_HOME", state)
        defer { setEnvVar("JEB_HOME", oldState); Clock.reload() }
        Clock.reload()
        let t0 = Clock.epoch
        // no status from this run: waits the whole window (wait / poll sleeps) and gives up
        writeFile(updateStatusPath, #"{"at": \#(t0 - 100), "phase": "done", "result": "updated", "detail": "old"}"#)
        let before = Clock.now
        t.eq(waitForUpdate(since: t0, wait: 10, poll: 2), 1)
        t.eq(Clock.now - before, 10, "slept exactly wait seconds in poll steps")
        // a final line from this run: returns at once, without sleeping
        for (res, rc) in [("updated", Int32(0)), ("up-to-date", 0), ("failed", 1)] {
            writeFile(updateStatusPath, #"{"at": \#(t0), "phase": "done", "result": "\#(res)", "detail": "x"}"#)
            let b = Clock.now
            t.eq(waitForUpdate(since: t0, wait: 10, poll: 2), rc, res)
            t.eq(Clock.now - b, 0, "no sleep for \(res)")
        }
        // the defaults are the shipped 30 minutes and 2 seconds
        t.eq(updateWait, 1800); t.eq(updatePoll, 2)
        writeFile(updateStatusPath, #"{"at": \#(t0 - 1), "phase": "fetch"}"#)
        let b2 = Clock.now
        t.eq(waitForUpdate(since: t0), 1)
        t.eq(Clock.now - b2, 1800, "default window")
    }

    t.test("versionLess compares number by number") {
        t.check(versionLess("14.6", "15.0"), "14.6 < 15.0")
        t.check(!versionLess("15.0", "15"), "15.0 is 15")
        t.check(!versionLess("12.7.1", "12.0"), "12.7.1 >= 12.0")
        t.check(versionLess("9.9", "10.0"), "9.9 < 10.0, not as strings")
        t.check(versionLess("12.0", "12.0.1"), "a patch makes it newer")
        t.check(!versionLess("15.1", "15.0"), "15.1 >= 15.0")
    }

    // follow against a served release: v9.9.9 is newer than the installed v1.0.0 and its manifest is signed by a real throwaway key
    func osWorld(_ name: String, minimum: String?, _ body: (HttpServer, String) throws -> Void) throws {
        let home = pyRealpath(t.scratch(name)), fm = FileManager.default
        let names = ["HOME", "JEB_HOME", "JEB_RELEASE_BASE", "JEB_TEST_MACOS_VERSION"]
        let was = names.map { envVar($0) }, wasState = stateHome, wasDry = dryRun
        let srv = HttpServer()
        try srv.start()
        defer {
            srv.stop()
            for (k, v) in zip(names, was) { setEnvVar(k, v) }
            stateHome = wasState; dryRun = wasDry
        }
        let state = home + "/Library/Application Support/Jeb"
        for (k, v) in zip(names, [home, state, srv.base + "/releases", nil]) { setEnvVar(k, v) }
        stateHome = state
        dryRun = false
        try fm.createDirectory(atPath: state, withIntermediateDirectories: true)
        writeFile(state + "/install-mode", "release")
        writeFile(home + "/.jeb/versions/v1.0.0/bundle.json", "{\"schema\":2,\"tag\":\"v1.0.0\",\"arch\":\"\(hostArch())\"}")
        try fm.createSymbolicLink(atPath: home + "/.jeb/current", withDestinationPath: "versions/v1.0.0")
        // a throwaway key, pinned for jeb-release, signing the manifest
        let key = home + "/key"
        t.eq(run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key]).status, 0, "ssh-keygen made a key")
        let pub = (readFile(key + ".pub") ?? "").split(separator: " ").prefix(2).joined(separator: " ")
        writeFile(state + "/release-signers", "jeb-release namespaces=\"jeb-release\" \(pub)\n")
        let zname = "Jeb-v9.9.9-macos-\(hostArch()).zip"
        let floor = minimum.map { ", \"minimumMacOS\": \"\($0)\"" } ?? ""
        let manifest = "{\"schema\": 1, \"tag\": \"v9.9.9\"\(floor), \"bundles\": {\"\(hostArch())\": {\"name\": \"\(zname)\", \"sha256\": \"x\", \"size\": 4}}}"
        writeFile(home + "/m.json", manifest)
        t.eq(run(["/usr/bin/ssh-keygen", "-Y", "sign", "-f", key, "-n", "jeb-release", home + "/m.json"]).status, 0, "signed the manifest")
        srv.redirect("/releases/latest", to: srv.base + "/releases/tag/v9.9.9")
        srv.text("/releases/tag/v9.9.9", "page")
        srv.text("/releases/download/v9.9.9/Jeb-v9.9.9-manifest.json", manifest)
        srv.text("/releases/download/v9.9.9/Jeb-v9.9.9-manifest.json.sig", readFile(home + "/m.json.sig") ?? "")
        srv.text("/releases/download/v9.9.9/" + zname, "junk")
        try body(srv, zname)
    }
    func follow() -> String {
        let file = t.scratch("follow-out") + ".txt"
        fflush(stdout)
        let saved = dup(1), fd = open(file, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        dup2(fd, 1)
        close(fd)
        _ = followBundle(gatesOnly: false, quick: false, { _, _, _ in })
        fflush(stdout)
        dup2(saved, 1)
        close(saved)
        return readFile(file) ?? ""
    }
    func failure() -> Json? { loadRState()["failed_why"]?["v9.9.9"] }
    func manifestAsked(_ srv: HttpServer) -> Int { srv.requests.filter { $0.hasSuffix("-manifest.json") }.count }

    t.test("follow: a release that needs a newer macOS is recorded as kind os and its zip is never requested") {
        try osWorld("os-low", minimum: "15.0") { srv, zname in
            setEnvVar("JEB_TEST_MACOS_VERSION", "14.6")
            let out = follow()
            t.check(out.contains("Jeb v9.9.9 needs macOS 15.0; this Mac has 14.6"), out)
            t.eq(failure()?["why"]?.string, "os")
            t.eq(failure()?["os"]?.string, "14.6")
            t.eq(failure()?["need"]?.string, "15.0")
            t.check(failedList(loadRState()).contains("v9.9.9"), "listed as failed")
            t.check(!srv.requests.contains { $0.hasSuffix(zname) }, "the zip was requested: \(srv.requests)")
            t.check(manifestAsked(srv) == 1, "the manifest was read once")
            // status and doctor say it in plain words
            t.check(releaseLine().contains("not installed: Jeb v9.9.9 needs macOS 15.0; this Mac has 14.6"), releaseLine())
            t.check(diagnose(checkNetwork: false).lines.contains("  note  Jeb v9.9.9 needs macOS 15.0; this Mac has 14.6; it is tried again when macOS is updated"), "doctor note")

            // the same macOS again: no new request, no new log line
            let again = follow()
            t.check(!again.contains("needs macOS"), again)
            t.eq(manifestAsked(srv), 1, "the manifest was not read again")
            t.eq((readFile(releaseLogPath) ?? "").components(separatedBy: "needs macOS 15.0").count - 1, 1, "logged once")

            // macOS changed (still too old): looked at again and recorded against the new version
            setEnvVar("JEB_TEST_MACOS_VERSION", "14.7")
            t.check(!releaseLine().contains("not installed:"), "a stale record is not shown after the OS changed")
            let third = follow()
            t.check(third.contains("this Mac has 14.7"), third)
            t.eq(manifestAsked(srv), 2, "the manifest was read again")
            t.eq(failure()?["os"]?.string, "14.7")
            t.check(!srv.requests.contains { $0.hasSuffix(zname) }, "still no zip")

            // macOS now meets the floor: the zip is requested (this one is junk, so it is rejected later, not for the OS)
            setEnvVar("JEB_TEST_MACOS_VERSION", "15.0")
            _ = follow()
            t.check(srv.requests.contains { $0.hasSuffix(zname) }, "the zip was requested")
            t.check(failure()?["why"]?.string != "os", "no longer an os failure")
        }
    }

    t.test("follow: at or above the floor, or with no floor in the manifest, the zip is fetched as before") {
        for (minimum, have) in [("15.0", "15.0"), ("12.0", "12.7.1"), (nil, "11.0")] as [(String?, String)] {
            try osWorld("os-ok", minimum: minimum) { srv, zname in
                setEnvVar("JEB_TEST_MACOS_VERSION", have)
                let out = follow()
                t.check(!out.contains("needs macOS"), out)
                t.check(srv.requests.contains { $0.hasSuffix(zname) }, "zip not requested for \(minimum ?? "none") on \(have)")
                t.check(failure()?["why"]?.string != "os", "an os failure for \(minimum ?? "none") on \(have)")
            }
        }
    }
}
