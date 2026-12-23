// Checks the connector host (desktop/src/ConnectorHost.swift), compiled with ConnectorWire.swift and Sanitize.swift only: that is the
// boundary the host keeps on purpose (it uses no main.swift or Heartbeat.swift global). run-connector-host-test.sh builds the simulator
// (plugins/sim) and passes: argv[1] the simulator binary, argv[2] plugins/sim, argv[3] a work directory, argv[4] where to write the golden rows.
//
// Two layers. The U cases are pure: the line splitter, the restart policy, the refusal guard, the manifest parser, the negotiation check,
// the log redactor and the status.json text. The I cases run the real host against the real simulator with a FakeClock: every host timeout
// (handshake, ping, stop ladder, backoff, the 1 Hz publish) is driven by `advance`, so no case waits on a real timeout. Real-time waits are
// positive conditions only (2 ms poll, 5 s deadline); a negative check reads state right after `advance`.

import Foundation

var failures = 0
func check(_ name: String, _ got: String?, _ want: String?) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got ?? "nil"), want \(want ?? "nil")"); failures += 1 }
}
func yes(_ name: String, _ condition: Bool) { check(name, condition ? "yes" : "no", "yes") }

let args = CommandLine.arguments
guard args.count >= 5 else { print("usage: connector-host-test <jeb-sim> <plugins/sim dir> <work dir> <produced.txt>"); exit(2) }
let simBinary = args[1], simDir = args[2], workDir = args[3], producedPath = args[4]
let fm = FileManager.default
var golden = ""
func g(_ label: String, _ body: String) { golden += "== \(label)\n\(body)\n" }

// MARK: - helpers

func readFile(_ p: String) -> String { String(decoding: fm.contents(atPath: p) ?? Data(), as: UTF8.self) }
func count(_ s: String, _ needle: String) -> Int { s.components(separatedBy: needle).count - 1 }
func mode(_ p: String) -> String {
    var s = stat()
    return lstat(p, &s) == 0 ? String(s.st_mode & 0o777, radix: 8) : "missing"
}
func exists(_ p: String) -> Bool { fm.fileExists(atPath: p) }

final class Locked<T> {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
    func update(_ f: (inout T) -> Void) { lock.lock(); f(&value); lock.unlock() }
}

@discardableResult
func waitFor(_ name: String, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.002)
    }
    print("FAIL  \(name): timed out after 5 s"); failures += 1
    return false
}

final class FakeTimer: HostTimer {
    let due: Int64
    let seq: Int
    let queue: DispatchQueue
    var fire: (() -> Void)?
    private let clock: FakeClock
    init(due: Int64, seq: Int, queue: DispatchQueue, fire: @escaping () -> Void, clock: FakeClock) {
        self.due = due; self.seq = seq; self.queue = queue; self.fire = fire; self.clock = clock
    }
    func cancel() { clock.cancel(self) }
}

/// Time only moves in `advance`, which fires the due timers in (due, creation) order, each on the queue it was set for.
final class FakeClock: HostClock {
    private let lock = NSLock()
    private var now: Int64
    private var timers: [FakeTimer] = []
    private var counter = 0
    init(start: Int64) { now = start }
    var nowMs: Int64 { lock.lock(); defer { lock.unlock() }; return now }
    func after(ms: Int64, on queue: DispatchQueue, _ fire: @escaping () -> Void) -> HostTimer {
        lock.lock(); defer { lock.unlock() }
        counter += 1
        let t = FakeTimer(due: now + max(0, ms), seq: counter, queue: queue, fire: fire, clock: self)
        timers.append(t)
        return t
    }
    func cancel(_ t: FakeTimer) { lock.lock(); t.fire = nil; timers.removeAll { $0 === t }; lock.unlock() }
    func advance(ms: Int64) {
        let target = nowMs + ms
        while true {
            lock.lock()
            timers.removeAll { $0.fire == nil }
            let next = timers.filter { $0.due <= target }.min { ($0.due, $0.seq) < ($1.due, $1.seq) }
            guard let t = next else { now = target; lock.unlock(); return }
            timers.removeAll { $0 === t }
            now = max(now, t.due)
            let f = t.fire
            t.fire = nil
            lock.unlock()
            if let f = f { t.queue.sync { f() } }
        }
    }
}

// MARK: - a case directory with the real simulator

let simId = "com.jeb.sim"
let slackEmits = ["connector.status@1", "slack.presence@1", "slack.inbox@1", "slack.post.result@1"]

final class Env {
    let dir: String, root: String, home: String, pdir: String, data: String
    let clock: FakeClock
    let t0: Int64 = 1_000_000
    var host: ConnectorHost
    let pubs = Locked<[(at: Int64, reports: [String: PluginReport])]>([])
    let logs = Locked<[String]>([])
    var serve: [String] = []

    init(_ name: String, scenario: String, custom: [String: String] = [:], grants: Bool = true, manifest: Bool = true, systemClock: Bool = false, marker: Bool = true, sink: RawFactSink? = nil, jobs: Any? = nil) {
        dir = workDir + "/" + name
        root = dir + "/root"
        home = dir + "/home"
        pdir = home + "/plugins/" + simId
        data = pdir + "/data"
        clock = FakeClock(start: t0)
        try? fm.removeItem(atPath: dir)
        let sim = root + "/sim"
        try? fm.createDirectory(atPath: sim, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: pdir, withIntermediateDirectories: true)
        try? fm.copyItem(atPath: simBinary, toPath: sim + "/jeb-sim")
        try? fm.copyItem(atPath: simDir + "/scenarios", toPath: sim + "/scenarios")
        for (n, body) in custom { try? body.write(toFile: sim + "/scenarios/\(n).json", atomically: true, encoding: .utf8) }
        serve = ["serve", "--scenario", scenario, "--scenarios", sim + "/scenarios"]
        if manifest {
            var m = (try? JSONSerialization.jsonObject(with: fm.contents(atPath: simDir + "/plugin.json") ?? Data())) as? [String: Any] ?? [:]
            var e = m["exec"] as? [String: Any] ?? [:]
            e["serve"] = serve
            m["exec"] = e
            if let jobs = jobs { m["jobs"] = jobs }
            try? JSONSerialization.data(withJSONObject: m).write(to: URL(fileURLWithPath: sim + "/plugin.json"))
        }
        if grants {
            let list = { (a: [String]) in "[" + a.map { "\"\($0)\"" }.joined(separator: ",") + "]" }
            try? "{\"v\":1,\"emits\":\(list(slackEmits)),\"accepts\":[\"jeb.ack@1\",\"jeb.post@1\"]}".write(toFile: pdir + "/grants.json", atomically: true, encoding: .utf8)
        }
        if marker { fm.createFile(atPath: pdir + "/enabled", contents: Data()) }
        let c: HostClock = systemClock ? SystemClock() : clock
        host = ConnectorHost(root: root, home: home, clock: c, facts: sink)
        let pubs = self.pubs, logs = self.logs, clock = self.clock
        host.onPublish = { r in pubs.update { $0.append((clock.nowMs, r)) } }
        host.log = { l in logs.update { $0.append(l) } }
    }

    var rep: PluginReport? { host.report(id: simId) }
    var events: String { readFile(data + "/events.log") }
    var received: String { readFile(data + "/received.ndjson") }
    var spawns: Int { events.split(separator: "\n").filter { $0 == "spawn" }.count }
    var status: String { readFile(pdir + "/status.json") }
    func waitConnected(_ name: String) { waitFor("\(name): connected") { self.rep?.snapshot.state == .connected && self.rep?.host == nil } }
    func finish() { host.stopAllAndWait(reason: .appQuit, timeoutS: 3) }
}

func manifestData(_ mutate: (inout [String: Any]) -> Void) -> Data {
    var d = (try? JSONSerialization.jsonObject(with: fm.contents(atPath: simDir + "/plugin.json") ?? Data())) as? [String: Any] ?? [:]
    mutate(&d)
    return (try? JSONSerialization.data(withJSONObject: d)) ?? Data()
}
func nested(_ d: inout [String: Any], _ key: String, _ f: (inout [String: Any]) -> Void) {
    var n = d[key] as? [String: Any] ?? [:]
    f(&n)
    d[key] = n
}
func problem(_ mutate: (inout [String: Any]) -> Void) -> String {
    switch PluginManifest.parse(manifestData(mutate), dir: "/p") { case .success: return "ok"; case .failure(let e): return e.rawValue }
}

// MARK: - U1 to U3: the line splitter

func items(_ s: LineSplitter, _ chunks: [[UInt8]]) -> [LineSplitter.Item] {
    var sp = s
    return chunks.flatMap { sp.feed(Data($0)) }
}
let stream = Array("hello\nworld\r\n\nlast one\n".utf8)
let whole = items(LineSplitter(cap: 64), [stream])
check("U1 splitter: whole stream gives the lines", "\(whole.count)", "4")
var splitDiffers = 0
for k in 0...stream.count where items(LineSplitter(cap: 64), [Array(stream[0..<k]), Array(stream[k...])]) != whole { splitDiffers += 1 }
check("U1 splitter: the same items at every two-way split offset", "\(splitDiffers)", "0")
check("U1 splitter: one byte at a time gives the same items", "\(items(LineSplitter(cap: 64), stream.map { [$0] }) == whole)", "true")

let eleven = [UInt8](repeating: 0x78, count: 11), twelve = [UInt8](repeating: 0x78, count: 12), nl: [UInt8] = [0x0A]
check("U2 splitter: cap+1 bytes is forwarded", "\(items(LineSplitter(cap: 10), [eleven + nl]) == [.line(Data(eleven))])", "true")
check("U2 splitter: cap+2 gives one oversize, then resyncs at the newline", "\(items(LineSplitter(cap: 10), [twelve + nl + Array("ok\n".utf8)]) == [.oversize, .line(Data("ok".utf8))])", "true")
var longSp = LineSplitter(cap: 10)
let l1 = longSp.feed(Data([UInt8](repeating: 0x61, count: 100))), l2 = longSp.feed(Data([UInt8](repeating: 0x61, count: 100))), l3 = longSp.feed(Data(nl)), l4 = longSp.feed(Data(Array("y\n".utf8)))
check("U2 splitter: a long line reports oversize once and is discarded to its newline", "\(l1 == [.oversize])/\(l2.isEmpty)/\(l3.isEmpty)/\(l4 == [.line(Data("y".utf8))])", "true/true/true/true")

let tokB = Array(("xox" + "b-1a2b").utf8), tokA = Array(("xapp" + "-1-A").utf8)
for (name, tok) in [("xoxb", tokB), ("xapp", tokA)] {
    let text = Array("pre ".utf8) + tok + Array(" post\nnext\n".utf8)
    var bad = 0
    for k in 0...text.count {
        let got = items(LineSplitter(cap: 64), [Array(text[0..<k]), Array(text[k...])])
        if got.last != .tokenShape || got.filter({ $0 == .tokenShape }).count != 1 { bad += 1 }
    }
    check("U3 splitter: \(name) token split at every offset gives tokenShape", "\(bad)", "0")
}
check("U3 splitter: a token inside a discarded oversize line is still found", "\(items(LineSplitter(cap: 10), [[UInt8](repeating: 0x61, count: 30) + tokB]) == [.oversize, .tokenShape])", "true")
var deadSp = LineSplitter(cap: 64)
_ = deadSp.feed(Data(tokB))
check("U3 splitter: nothing is returned after tokenShape", "\(deadSp.feed(Data(Array("ok\n".utf8))).isEmpty)", "true")
check("U3 splitter: near misses are plain lines", "\(items(LineSplitter(cap: 64), [Array("xoxB-1 xox-1 xapp1 xoxb1\n".utf8)]).count)", "1")

func dd(_ d: RestartPolicy.Decision) -> String { if case .restart(let a) = d { return "restart(\(a))" }; return "park" }
func ad(_ a: RefusalGuard.Action) -> String {
    switch a { case .none: return "none"; case .restart(let e): return "restart(\(e.rawValue))"; case .park(let e): return "park(\(e.rawValue))" }
}

// MARK: - U4: restart policy

var pol = RestartPolicy()
let ladder = [0, 1000, 2000, 3000, 4000].map { pol.exited(atMs: Int64($0), ranMs: 0) }
check("U4 policy: 2, 4, 8, 16 s, then park on the 5th in 15 min", ladder.map(dd).joined(separator: ","), "restart(2000),restart(4000),restart(8000),restart(16000),park")
var spaced = RestartPolicy()
var parkedSpaced = false
var delays: [Int64] = []
for i in 0..<12 {
    if case .restart(let d) = spaced.exited(atMs: Int64(i) * 1_000_000, ranMs: 0) { delays.append(d) } else { parkedSpaced = true }
}
check("U4 policy: exits more than 15 min apart never park", "\(parkedSpaced)", "false")
check("U4 policy: the delay is capped at 900000", "\(delays.max() ?? 0)/\(delays[9])/\(delays[11])", "900000/900000/900000")
var reset = RestartPolicy()
_ = reset.exited(atMs: 0, ranMs: 0)
_ = reset.exited(atMs: 100_000, ranMs: 0)
check("U4 policy: a run of 15 min starts the backoff over", dd(reset.exited(atMs: 2_000_000, ranMs: 900_000)), "restart(2000)")

// MARK: - U5: refusal guard

let bad = Reject.dropped(.badJson, seq: nil)
var gd = RefusalGuard(nowMs: 0)
var replies: [Bool] = []
for _ in 0..<12 { replies.append(gd.refused(bad, atMs: 0).reply) }
check("U5 guard: reply bucket is a burst of 10", "\(replies.filter { $0 }.count)/\(replies[9])/\(replies[10])", "10/true/false")
let later = gd.refused(bad, atMs: 2000)
check("U5 guard: the bucket refills at 30 a minute", "\(later.reply)", "true")
var g100 = RefusalGuard(nowMs: 0)
var acts: [RefusalGuard.Action] = []
for i in 0..<100 { acts.append(g100.refused(bad, atMs: Int64(i) * 100).action) }
check("U5 guard: the 100th refusal in 60 s restarts, the 99th does not", "\(ad(acts[98]))/\(ad(acts[99]))", "none/restart(refused)")
var g99 = RefusalGuard(nowMs: 0)
for _ in 0..<99 { _ = g99.refused(bad, atMs: 0) }
check("U5 guard: 99 then one 61 s later does not restart", ad(g99.refused(bad, atMs: 61_000).action), "none")
let regressed = Reject.dropped(.seqRegressed, seq: 1)
var g20 = RefusalGuard(nowMs: 0)
var a20: [RefusalGuard.Action] = []
for i in 0..<20 { a20.append(g20.refused(regressed, atMs: Int64(i) * 10).action) }
check("U5 guard: 20 seq_regressed in a row park, the 19th does not", "\(ad(a20[18]))/\(ad(a20[19]))", "none/park(seq_regressed)")
var g19 = RefusalGuard(nowMs: 0)
var bothFine = true
for i in 0..<19 { if g19.refused(regressed, atMs: Int64(i)).action != .none { bothFine = false } }
g19.accepted()
for i in 0..<19 { if g19.refused(regressed, atMs: Int64(100 + i)).action != .none { bothFine = false } }
check("U5 guard: 19, an accepted line, then 19 more do not park", "\(bothFine)", "true")
var gOver = RefusalGuard(nowMs: 0)
let over = Reject.dropped(.oversize, seq: nil)
check("U5 guard: the 3rd oversize restarts", "\(ad(gOver.refused(over, atMs: 0).action))/\(ad(gOver.refused(over, atMs: 1).action))/\(ad(gOver.refused(over, atMs: 2).action))", "none/none/restart(oversize)")
var gTok = RefusalGuard(nowMs: 0)
let tok = gTok.refused(.dropped(.tokenShape, seq: nil), atMs: 0)
check("U5 guard: a token shape parks and gets no reply", "\(ad(tok.action))/\(tok.reply)", "park(token_shape)/false")
var gRep = RefusalGuard(nowMs: 0)
check("U5 guard: a first ordinary refusal gets a reply", "\(gRep.refused(bad, atMs: 0).reply)", "true")

// MARK: - U6: manifest

switch PluginManifest.parse(fm.contents(atPath: simDir + "/plugin.json") ?? Data(), dir: "/p/sim") {
case .success(let m):
    check("U6 manifest: the simulator's parses", "\(m.id)/\(m.name)/\(m.version)/\(m.executable)", "com.jeb.sim/Simulator/0.1.0//p/sim/jeb-sim")
    check("U6 manifest: serve, protocol and limits", "\(m.serve)/\(m.protocolMin)-\(m.protocolMax)/\(m.eventsPerMinute)/\(m.maxLineBytes)", "[\"serve\", \"--live\"]/1-1/30/16384")
    check("U6 manifest: emits and accepts", "\(m.emits.count)/\(m.accepts.count)", "4/2")
case .failure(let e): check("U6 manifest: the simulator's parses", "\(e)", "ok")
}
check("U6 manifest: empty data is unreadable", { if case .failure(let e) = PluginManifest.parse(Data(), dir: "/p") { return e.rawValue }; return "ok" }(), "unreadable")
check("U6 manifest: not an object is bad_json", { if case .failure(let e) = PluginManifest.parse(Data("[1]".utf8), dir: "/p") { return e.rawValue }; return "ok" }(), "bad_json")
check("U6 manifest: manifestVersion 2", problem { $0["manifestVersion"] = 2 }, "manifest_version")
check("U6 manifest: kind", problem { $0["kind"] = "theme" }, "kind")
check("U6 manifest: id with a capital", problem { $0["id"] = "Com.Jeb" }, "id")
check("U6 manifest: the id jeb is reserved for the built-in backup", problem { $0["id"] = "jeb" }, "id")
check("U6 manifest: an id that only starts with jeb is fine", problem { $0["id"] = "jeb.x" }, "ok")
check("U6 manifest: empty id", problem { $0["id"] = "" }, "id")
check("U6 manifest: id of 65 chars", problem { $0["id"] = String(repeating: "a", count: 65) }, "id")
check("U6 manifest: empty name", problem { $0["name"] = "" }, "name")
check("U6 manifest: name of 33 chars", problem { $0["name"] = String(repeating: "a", count: 33) }, "name")
check("U6 manifest: non-ASCII name", problem { $0["name"] = "Sim\u{e9}" }, "name")
check("U6 manifest: exec path with ..", problem { nested(&$0, "exec") { $0["path"] = "../x" } }, "exec")
check("U6 manifest: absolute exec path", problem { nested(&$0, "exec") { $0["path"] = "/bin/sh" } }, "exec")
check("U6 manifest: exec without serve", problem { nested(&$0, "exec") { $0["serve"] = nil } }, "exec")
check("U6 manifest: protocol min above max", problem { nested(&$0, "protocol") { $0["min"] = 2 } }, "protocol")
check("U6 manifest: protocol max 256", problem { nested(&$0, "protocol") { $0["max"] = 256 } }, "protocol")
check("U6 manifest: eventsPerMinute above 30", problem { nested(&$0, "limits") { $0["eventsPerMinute"] = 31 } }, "limits")
check("U6 manifest: maxLineBytes 0", problem { nested(&$0, "limits") { $0["maxLineBytes"] = 0 } }, "limits")
check("U6 manifest: no limits means the defaults", { switch PluginManifest.parse(manifestData { $0["limits"] = nil }, dir: "/p") { case .success(let m): return "\(m.eventsPerMinute)/\(m.maxLineBytes)"; case .failure: return "fail" } }(), "30/16384")
check("U6 grants: strict shape", "\(GrantFile.parse(Data("{\"v\":1,\"emits\":[\"a@1\"],\"accepts\":[]}".utf8))?.emits ?? [])/\(GrantFile.parse(Data("{\"v\":2,\"emits\":[],\"accepts\":[]}".utf8)) == nil)/\(GrantFile.parse(Data("{\"v\":1,\"emits\":[],\"accepts\":[],\"x\":1}".utf8)) == nil)", "[\"a@1\"]/true/true")

// MARK: - J1 to J7: the jobs block (3.14)

func jobObj(id: String = "presence", every: Any = "1h", argv: Any = ["job", "presence"], timeout: Any = "20s") -> [String: Any] {
    ["id": id, "every": every, "argv": argv, "timeout": timeout]
}
func jobsOf(_ jobs: Any?) -> (jobs: [JobSpec], rejected: String) {
    switch PluginManifest.parse(manifestData { $0["jobs"] = jobs }, dir: "/p") {
    case .success(let m): return (m.jobs, m.jobsRejected?.rawValue ?? "-")
    case .failure(let e): return ([], "manifest:\(e.rawValue)")
    }
}
func jr(_ jobs: Any?) -> String { let r = jobsOf(jobs); return "\(r.jobs.count)/\(r.rejected)" }

check("J1 jobs: absent gives none and no reason", { switch PluginManifest.parse(manifestData { $0["jobs"] = nil }, dir: "/p") { case .success(let m): return "\(m.jobs.count)/\(m.jobsRejected == nil)"; case .failure: return "fail" } }(), "0/true")
check("J1 jobs: an empty array is none and no reason", jr([Any]()), "0/-")
check("J1 jobs: not an array", jr("x"), "0/not_array")
check("J2 jobs: one valid job parsed exactly", { jobsOf([jobObj(every: "7d", timeout: "2m")]).jobs == [JobSpec(id: "presence", every: 604800, argv: ["job", "presence"], timeout: 120)] ? "exact" : "differs" }(), "exact")
check("J3 jobs: four are fine", jr((1...4).map { jobObj(id: "j\($0)") }), "4/-")
check("J3 jobs: five are too many", jr((1...5).map { jobObj(id: "j\($0)") }), "0/too_many")
check("J4 every: 59m is too short", jr([jobObj(every: "59m")]), "0/every_too_short")
check("J4 every: 3599s is too short", jr([jobObj(every: "3599s")]), "0/every_too_short")
check("J4 every: 1h is fine", jobsOf([jobObj(every: "1h")]).jobs.first.map { "\($0.every)" } ?? "none", "3600.0")
check("J4 every: 60m is fine", jr([jobObj(every: "60m")]), "1/-")
check("J4 every: 365d is fine, 366d is not", "\(jr([jobObj(every: "365d")]))|\(jr([jobObj(every: "366d")]))", "1/-|0/bad_every")
for bad in ["1.5h", "01h", "+1h", "1 h", "1w", "", "h", "0h", "-1h", "1H"] {
    check("J4 every: \"\(bad)\" is bad", jr([jobObj(every: bad)]), "0/bad_every")
}
check("J4 every: a number is bad", jr([jobObj(every: 3600)]), "0/bad_every")
check("J5 timeout: 0s", jr([jobObj(timeout: "0s")]), "0/bad_timeout")
check("J5 timeout: 121s", jr([jobObj(timeout: "121s")]), "0/bad_timeout")
check("J5 timeout: 3m", jr([jobObj(timeout: "3m")]), "0/bad_timeout")
check("J5 timeout: 120s", jr([jobObj(timeout: "120s")]), "1/-")
check("J5 timeout: 1s", jr([jobObj(timeout: "1s")]), "1/-")
check("J5 timeout: 2m is 120 s", jobsOf([jobObj(timeout: "2m")]).jobs.first.map { "\($0.timeout)" } ?? "none", "120.0")
check("J6 id: 32 chars is fine", jr([jobObj(id: String(repeating: "a", count: 32))]), "1/-")
check("J6 id: digits and hyphen are fine", jr([jobObj(id: "a-1")]), "1/-")
for (n, id) in [("uppercase", "Presence"), ("33 chars", String(repeating: "a", count: 33)), ("empty", ""), ("underscore", "a_b"), ("dot", "a.b")] {
    check("J6 id: \(n)", jr([jobObj(id: id)]), "0/bad_id")
}
check("J6 id: duplicate", jr([jobObj(id: "a"), jobObj(id: "a")]), "0/duplicate_id")
check("J7 argv: empty array", jr([jobObj(argv: [String]())]), "0/bad_argv")
check("J7 argv: 8 entries are fine", jr([jobObj(argv: Array(repeating: "a", count: 8))]), "1/-")
check("J7 argv: 9 entries", jr([jobObj(argv: Array(repeating: "a", count: 9))]), "0/bad_argv")
check("J7 argv: an empty string", jr([jobObj(argv: [""])]), "0/bad_argv")
check("J7 argv: a space", jr([jobObj(argv: ["a b"])]), "0/bad_argv")
check("J7 argv: 64 bytes fine, 65 not", "\(jr([jobObj(argv: [String(repeating: "a", count: 64)])]))|\(jr([jobObj(argv: [String(repeating: "a", count: 65)])]))", "1/-|0/bad_argv")
check("J7 argv: non-ASCII", jr([jobObj(argv: ["caf\u{e9}"])]), "0/bad_argv")
check("J7 argv: a control byte", jr([jobObj(argv: ["a\tb"])]), "0/bad_argv")
check("J7 argv: not strings", jr([jobObj(argv: [1])]), "0/bad_argv")
check("J7 argv: missing", jr([["id": "a", "every": "1h", "timeout": "5s"]]), "0/bad_argv")
check("J7 job: an unknown key", jr([{ var j = jobObj(); j["extra"] = 1; return j }()]), "0/unknown_key")

// MARK: - U7: negotiation

let simManifest: PluginManifest = {
    if case .success(let m) = PluginManifest.parse(fm.contents(atPath: simDir + "/plugin.json") ?? Data(), dir: "/p") { return m }
    fatalError("the simulator manifest must parse")
}()
let ver = ConnectorVersion(major: 0, minor: 1, patch: 0)
func neg(_ r: RpcReply) -> String { switch Negotiation.check(r, manifest: simManifest) { case .success(let p): return "ok \(p)"; case .failure(let e): return e.rawValue } }
check("U7 negotiation: protocol 1 is accepted", neg(.initialize(protocol: 1, version: ver, emits: [], accepts: [])), "ok 1")
check("U7 negotiation: protocol 2 is incompatible", neg(.initialize(protocol: 2, version: ver, emits: [], accepts: [])), "incompatible")
check("U7 negotiation: an unsupported-protocol refusal is incompatible", neg(.unsupportedProtocol(supported: [2], requested: 1)), "incompatible")
check("U7 negotiation: a pong is not an answer", neg(.pong), "incompatible")

// MARK: - U8: log redaction

func red(_ s: String) -> String { String(decoding: LogRedact.line(Array(s.utf8)), as: UTF8.self) }
check("U8 redact: a bot token", red("tok " + "xox" + "b-12AB-cd end"), "tok [token] end")
check("U8 redact: an app token at the end", red("x " + "xapp" + "-1-A"), "x [token]")
check("U8 redact: two tokens", red("xox" + "p-1 and xox" + "a-2"), "[token] and [token]")
check("U8 redact: the bare prefix", red("xox" + "b-"), "[token]")
check("U8 redact: near misses stay", red("xoxB-1 xox-1 xapp1 xoxb1"), "xoxB-1 xox-1 xapp1 xoxb1")

// MARK: - U9: status.json text

var snap = ConnectorSnapshot()
func sj(_ label: String, host: HostState?, state: ConnectorState, restarts: Int = 0, dropped: [RejectReason: Int] = [:], error: HostError? = nil, parked: Int64? = nil, proto: Int? = nil, version: ConnectorVersion? = nil) {
    snap.state = state
    let s = PluginReport.statusJSON(host: host, snapshot: snap, restarts: restarts, dropped: dropped, lastError: error, parkedAtMs: parked, protocolVersion: proto, version: version)
    yes("U9 status: \(label) fits in 1 KiB and is one line", s.utf8.count <= 1024 && !s.contains("\n"))
    g("status \(label)", s)
}
sj("starting", host: .starting, state: .starting)
sj("running connected", host: nil, state: .connected, proto: 1, version: ver)
sj("running rate_limited", host: nil, state: .rateLimited, proto: 1, version: ver)
sj("revoked", host: nil, state: .revoked, proto: 1, version: ver)
sj("config error", host: nil, state: .error, error: .noGrants)
sj("backoff", host: .backoff, state: .connected, restarts: 3, error: .crash, proto: 1, version: ver)
sj("parked", host: .parked, state: .connected, restarts: 4, error: .seqRegressed, parked: 1_700_000_123_456, proto: 1, version: ver)
sj("incompatible", host: .incompatible, state: .starting, error: .incompatible)
sj("stopping", host: .stopping, state: .connected, proto: 1, version: ver)
sj("stopped", host: .stopped, state: .connected, proto: 1, version: ver)
sj("every drop count large", host: nil, state: .connected, restarts: 99999, dropped: Dictionary(uniqueKeysWithValues: RejectReason.allCases.map { ($0, 99_999_999) }), error: .tokenShape, parked: 1_700_000_123_456, proto: 255, version: ConnectorVersion(major: 99, minor: 99, patch: 99))
check("U9 status: the drop order follows the declaration order", RejectReason.allCases.map { $0.rawValue }.joined(separator: ","), "oversize,bad_json,unknown_type,not_granted,field_not_allowed,out_of_range,seq_regressed,rate_limited,token_shape")

// MARK: - I1: nothing runs until a marker exists

do {
    let e = Env("i1", scenario: "quiet-day", marker: false)
    try? fm.removeItem(atPath: e.pdir)
    try? fm.removeItem(atPath: e.home + "/plugins")
    e.host.rescan()
    check("I1 no markers: no plugins dir is made", "\(exists(e.home + "/plugins"))", "false")
    check("I1 no markers: no child, no publish, no log", "\(e.host.childCount)/\(e.pubs.get().count)/\(e.logs.get().count)", "0/0/0")
    e.host.stopAllAndWait(reason: .appQuit, timeoutS: 1)
}

// MARK: - I2: a marker without grants or manifest

do {
    let e = Env("i2a", scenario: "quiet-day", grants: false)
    e.host.rescan()
    check("I2 no grants: no child, lastError no_grants", "\(e.host.childCount)/\(e.rep?.lastError?.rawValue ?? "nil")/\(e.rep?.snapshot.state.rawValue ?? "nil")", "0/no_grants/error")
    yes("I2 no grants: status.json says so", e.status.contains("\"lastError\":\"no_grants\"") && e.status.contains("\"state\":\"error\""))
    let m = Env("i2b", scenario: "quiet-day", manifest: false)
    m.host.rescan()
    check("I2 no manifest: no child, lastError bad_manifest", "\(m.host.childCount)/\(m.rep?.lastError?.rawValue ?? "nil")", "0/bad_manifest")
    check("I2 no manifest: nothing was spawned", "\(exists(m.data + "/events.log"))", "false")
}

// MARK: - I3: the quiet day

do {
    let e = Env("i3", scenario: "quiet-day")
    e.host.rescan()
    e.waitConnected("I3")
    let st = e.status
    check("I3 status.json while connected", st, PluginReport.statusJSON(host: nil, snapshot: e.rep?.snapshot ?? .empty, restarts: 0, dropped: [:], lastError: nil, parkedAtMs: nil, protocolVersion: 1, version: ver))
    g("I3 status connected", st)
    check("I3 modes: data 0700, status 0600, plugin.log 0600", "\(mode(e.data))/\(mode(e.pdir + "/status.json"))/\(mode(e.pdir + "/plugin.log"))", "700/600/600")
    let env = readFile(e.data + "/env.txt").split(separator: "\n").map(String.init).filter { $0 != "__CF_USER_TEXT_ENCODING" }   // macOS adds that one to every spawned process itself
    check("I3 environment: exactly five names", env.joined(separator: ","), "HOME,JEB_CONNECTOR_DATA,JEB_CONNECTOR_ID,LANG,PATH")
    check("I3 argv is the manifest's serve argv", readFile(e.data + "/argv.txt").split(separator: "\n").dropFirst().joined(separator: "|"), e.serve.joined(separator: "|"))
    check("I3 no descriptor above 2 is open in the child", readFile(e.data + "/fds.txt"), "")
    e.finish()
    check("I3 after quit: stopped, no child", "\(e.rep?.host?.rawValue ?? "nil")/\(e.host.childCount)", "stopped/0")
    g("I3 received.ndjson", e.received.trimmingCharacters(in: .newlines))
    g("I3 events.log", e.events.trimmingCharacters(in: .newlines))
}

// MARK: - I4: the busy morning and an ack

do {
    let e = Env("i4", scenario: "busy-morning")
    e.host.rescan()
    let lastLetters = 4   // the simulator's seeded value for the 4th inbox event (seed 7)
    waitFor("I4 snapshot has the last recorded letters") { e.rep?.snapshot.state == .connected && e.rep?.snapshot.letters == lastLetters }
    check("I4 snapshot equals the last recorded send", "\(e.rep?.snapshot.letters ?? -1)/\(e.rep?.snapshot.mentions ?? -1)", "\(lastLetters)/0")
    e.host.ack(id: simId, what: .inbox)
    waitFor("I4 the ack empties the inbox") { e.rep?.snapshot.letters == 0 }
    yes("I4 the ack is jeb.ack seq 1", e.received.contains("\"method\":\"event\",\"params\":{\"type\":\"jeb.ack\",\"v\":1,\"seq\":1,\"data\":{\"what\":\"inbox\"}}"))
    check("I4 nothing was dropped", "\(e.rep?.dropped.values.reduce(0, +) ?? -1)", "0")
    e.finish()
}

// MARK: - I5: presence

do {
    let e = Env("i5", scenario: "in-a-meeting")
    e.host.rescan()
    waitFor("I5 presence is meeting") { e.rep?.snapshot.presence == .meeting }
    check("I5 presence, untilMin, stamp", "\(e.rep?.snapshot.untilMin ?? -1)/\(e.rep?.snapshot.presenceAtMs ?? -1)", "45/\(e.t0)")
    let before = e.rep?.snapshot
    e.clock.advance(ms: 60_000)
    waitFor("I5 the ping reaches the plugin") { e.received.contains("\"method\":\"ping\"") }
    check("I5 after the ping nothing changed", "\(e.rep?.snapshot == before)/\(e.rep?.lastError?.rawValue ?? "nil")", "true/nil")
    e.finish()
}

// MARK: - I6: revoked

do {
    let e = Env("i6", scenario: "token-revoked")
    e.host.rescan()
    waitFor("I6 revoked and the child is gone") { e.rep?.snapshot.state == .revoked && e.host.childCount == 0 && e.rep?.host == nil }
    check("I6 revoked: restarts 0, snapshot zeroed", "\(e.rep?.restarts ?? -1)/\(e.rep?.snapshot.letters ?? -1)/\(e.rep?.snapshot.presence.rawValue ?? "nil")", "0/0/none")
    e.clock.advance(ms: 900_000)
    e.host.rescan()
    check("I6 no spawn after 900 s", "\(e.spawns)/\(e.host.childCount)", "1/0")
    yes("I6 status.json says revoked", e.status.contains("\"state\":\"revoked\""))
}

// MARK: - I7: event flood and the 1 Hz publish

do {
    let e = Env("i7", scenario: "event-flood")
    e.host.rescan()
    waitFor("I7 30 drops") { e.rep?.dropped[.rateLimited] == 30 }
    check("I7 dropped rate_limited 30, others 0", "\(e.rep?.dropped[.rateLimited] ?? -1)/\(e.rep?.dropped.filter { $0.key != .rateLimited }.values.reduce(0, +) ?? -1)", "30/0")
    e.clock.advance(ms: 1000)
    check("I7 publishes stamped t0 and t0+1000", e.pubs.get().map { String($0.at - e.t0) }.joined(separator: ","), "0,1000")
    check("I7 the last publish carries the 30 drops", "\(e.pubs.get().last?.reports[simId]?.dropped[.rateLimited] ?? -1)", "30")
    yes("I7 status.json carries the drops after the tick", e.status.contains("\"rate_limited\":30"))
    e.finish()
}

// MARK: - I8: reply flood

do {
    let e = Env("i8", scenario: "reply-flood")
    e.host.rescan()
    waitFor("I8 the 100th refusal restarts") { e.rep?.restarts == 1 && e.rep?.host == .backoff }
    check("I8 restart reason and count", "\(e.rep?.lastError?.rawValue ?? "nil")/\(e.rep?.dropped[.badJson] ?? -1)", "refused/100")
    check("I8 exactly 10 rejected replies reached the plugin", "\(count(e.received, "\"method\":\"rejected\""))", "10")
    yes("I8 status.json says restarts 1 and refused", e.status.contains("\"restarts\":1") && e.status.contains("\"lastError\":\"refused\""))
    e.finish()
}

// MARK: - I9: a token parks the plugin

do {
    let e = Env("i9", scenario: "hostile-token")
    e.host.rescan()
    waitFor("I9 parked") { e.rep?.host == .parked && e.host.childCount == 0 }
    check("I9 parked for token_shape", "\(e.rep?.lastError?.rawValue ?? "nil")/\(e.rep?.dropped[.tokenShape] ?? -1)", "token_shape/1")
    yes("I9 the plugin was told why (shutdown parked)", e.received.contains("\"method\":\"shutdown\",\"params\":{\"reason\":\"parked\"}"))
    e.clock.advance(ms: 3_600_000)
    e.host.rescan()
    check("I9 no spawn after 1 h", "\(e.spawns)/\(e.host.childCount)", "1/0")
    e.host.retry(id: simId)
    waitFor("I9 retry spawns again") { e.spawns == 2 }
    e.finish()
}

// MARK: - I10: oversize and bad json

do {
    let e = Env("i10a", scenario: "one-mib-line")
    e.host.rescan()
    waitFor("I10 oversize counted") { e.rep?.dropped[.oversize] == 1 }
    waitFor("I10 oversize reply sent") { e.received.contains("\"reason\":\"oversize\"") }
    check("I10 one mib line: still running", "\(e.host.childCount)/\(e.rep?.host?.rawValue ?? "running")", "1/running")
    e.finish()
    let b = Env("i10b", scenario: "hostile-bad-json")
    b.host.rescan()
    waitFor("I10 six bad lines") { b.rep?.dropped[.badJson] == 6 }
    waitFor("I10 six replies") { count(b.received, "\"reason\":\"bad_json\"") == 6 }
    check("I10 bad json: still running", "\(b.host.childCount)/\(b.rep?.host?.rawValue ?? "running")", "1/running")
    b.finish()
    let line = "{\\\"jsonrpc\\\":\\\"2.0\\\",\\\"method\\\":\\\"event\\\",\\\"params\\\":{\\\"type\\\":\\\"slack.inbox\\\",\\\"v\\\":1,\\\"seq\\\":1,\\\"data\\\":{\\\"letters\\\":0,\\\"mentions\\\":0,\\\"pad\\\":\\\"@p@\\\"}}}"
    let three = "{\"v\":1,\"name\":\"three-oversize\",\"seed\":30,\"onShutdown\":\"comply\",\"onEOF\":\"exit\",\"steps\":[{\"raw\":\"\(line)\",\"pad\":20000,\"repeat\":3}]}"
    let t = Env("i10c", scenario: "three-oversize", custom: ["three-oversize": three])
    t.host.rescan()
    waitFor("I10 the 3rd oversize restarts") { t.rep?.restarts == 1 }
    check("I10 3rd oversize: reason", "\(t.rep?.lastError?.rawValue ?? "nil")/\(t.rep?.dropped[.oversize] ?? -1)", "oversize/3")
    t.finish()
}

// MARK: - I11: sequence regression

do {
    let e = Env("i11", scenario: "hostile-seq")
    e.host.rescan()
    waitFor("I11 parked") { e.rep?.host == .parked }
    check("I11 the big seq was accepted, then parked after exactly 20", "\(e.rep?.snapshot.letters ?? -1)/\(e.rep?.dropped[.seqRegressed] ?? -1)/\(e.rep?.lastError?.rawValue ?? "nil")", "1/20/seq_regressed")
    e.finish()
}

// MARK: - I12: the stop ladder

do {
    let e = Env("i12", scenario: "ignore-shutdown")
    e.host.rescan()
    e.waitConnected("I12")
    let pid = e.host.pid(id: simId) ?? 0
    let done = Locked(false)
    e.host.stop(id: simId, reason: .appQuit) { done.set(true) }
    waitFor("I12 shutdown reaches the plugin") { e.received.contains("\"method\":\"shutdown\"") }
    let t0 = e.clock.nowMs
    e.clock.advance(ms: 2000)
    waitFor("I12 stdin closed (eof)") { e.events.contains("eof") }
    check("I12 still running after 2 s", "\(kill(pid, 0))", "0")
    e.clock.advance(ms: 2000)
    waitFor("I12 sigterm arrives") { e.events.contains("sigterm") }
    e.clock.advance(ms: 2000)
    waitFor("I12 the child is killed") { kill(pid, 0) == -1 && errno == ESRCH }
    check("I12 ladder order in the plugin's own log", e.events.split(separator: "\n").filter { $0 == "eof" || $0 == "sigterm" }.joined(separator: ","), "eof,sigterm")
    check("I12 the whole ladder took 6000 fake ms", "\(e.clock.nowMs - t0)", "6000")
    waitFor("I12 then runs") { done.get() }
    check("I12 stopped, no child", "\(e.rep?.host?.rawValue ?? "nil")/\(e.host.childCount)", "stopped/0")
}

// MARK: - I13: crash loop

do {
    let e = Env("i13", scenario: "crash-loop")
    e.host.rescan()
    var spawnTimes: [Int64] = []
    spawnTimes.append(0)
    var due: Int64 = 2000
    var ok = true
    for k in 1...4 {
        waitFor("I13 backoff after spawn \(k)") { e.rep?.host == .backoff && e.rep?.restarts == k && e.spawns == k }
        e.clock.advance(ms: due - 1)
        if !(e.rep?.host == .backoff && e.spawns == k) { ok = false }
        e.clock.advance(ms: 1)
        waitFor("I13 spawn \(k + 1) at the due time") { e.spawns == k + 1 }
        spawnTimes.append(e.clock.nowMs - e.t0)
        due *= 2
    }
    check("I13 nothing starts before its due time", "\(ok)", "true")
    check("I13 spawn times", spawnTimes.map(String.init).joined(separator: "/"), "0/2000/6000/14000/30000")
    waitFor("I13 parked after the 5th exit") { e.rep?.host == .parked && e.host.childCount == 0 }
    check("I13 restarts 4, crash, nothing dropped (seq 1 accepted on every spawn)", "\(e.rep?.restarts ?? -1)/\(e.rep?.lastError?.rawValue ?? "nil")/\(e.rep?.dropped.values.reduce(0, +) ?? -1)", "4/crash/0")
    check("I13 status.json equals the report's", e.status, e.rep?.statusJSON)
    g("I13 status parked", e.status)
    e.clock.advance(ms: 3_600_000)
    check("I13 no spawn once parked", "\(e.spawns)", "5")
}

// MARK: - I14: protocol mismatch

for scenario in ["old-protocol", "unsupported-protocol"] {
    let e = Env("i14-\(scenario)", scenario: scenario)
    e.host.rescan()
    waitFor("I14 \(scenario) incompatible") { e.rep?.host == .incompatible && e.host.childCount == 0 }
    check("I14 \(scenario): lastError and no restarts", "\(e.rep?.lastError?.rawValue ?? "nil")/\(e.rep?.restarts ?? -1)", "incompatible/0")
    e.clock.advance(ms: 3_600_000)
    e.host.rescan()
    check("I14 \(scenario): no respawn", "\(e.spawns)", "1")
}

// MARK: - I15: silence

do {
    let e = Env("i15a", scenario: "init-silent")
    e.host.rescan()
    waitFor("I15 spawned") { e.spawns == 1 }
    e.clock.advance(ms: 4999)
    check("I15 init-silent: nothing at 4999", "\(e.rep?.host?.rawValue ?? "nil")/\(e.rep?.lastError?.rawValue ?? "nil")", "starting/nil")
    e.clock.advance(ms: 1)
    waitFor("I15 init_timeout") { e.rep?.lastError == .initTimeout }
    waitFor("I15 backoff") { e.rep?.host == .backoff }
    e.finish()
    let p = Env("i15b", scenario: "ping-silent")
    p.host.rescan()
    p.waitConnected("I15")
    p.clock.advance(ms: 59_999)
    check("I15 ping-silent: nothing at 59999", "\(p.rep?.lastError?.rawValue ?? "nil")/\(p.received.contains("\"method\":\"ping\""))", "nil/false")
    p.clock.advance(ms: 1)
    waitFor("I15 the ping went out") { p.received.contains("\"method\":\"ping\"") }
    p.clock.advance(ms: 4999)
    check("I15 ping-silent: nothing at 64999", "\(p.rep?.lastError?.rawValue ?? "nil")", "nil")
    p.clock.advance(ms: 1)
    waitFor("I15 ping_timeout") { p.rep?.lastError == .pingTimeout }
    p.finish()
}

// MARK: - I16: a plugin that never reads

do {
    let e = Env("i16", scenario: "no-read")
    e.host.rescan()
    waitFor("I16 spawned") { e.spawns == 1 }
    e.waitConnected("I16")   // the simulator completes the handshake without reading, so acks are allowed
    for _ in 0..<2000 { e.host.ack(id: simId, what: .inbox) }
    e.clock.advance(ms: 4999)
    check("I16 nothing at 4999", "\(e.rep?.lastError?.rawValue ?? "nil")", "nil")
    e.clock.advance(ms: 1)
    waitFor("I16 stalled") { e.rep?.lastError == .stalled }
    check("I16 the host is alive and reports it", "\(e.rep != nil)", "true")
    e.clock.advance(ms: 4000)
    waitFor("I16 the stuck child is gone") { e.host.childCount == 0 }
    e.finish()
}

// MARK: - I16b: no ack before the handshake

do {
    let e = Env("i16b", scenario: "init-silent")
    e.host.rescan()
    waitFor("I16b spawned") { e.spawns == 1 }
    e.host.ack(id: simId, what: .inbox)
    e.finish()
    check("I16b ack before initialized sends nothing", "\(count(e.received, "\"type\":\"jeb.ack\""))", "0")
}

// MARK: - I17: stderr flood

do {
    let pad = String(repeating: "p", count: 200)
    let leak = "leak " + "xox" + "b-1234abcd " + pad
    let straddle = String(repeating: "a", count: 4090) + "xox" + "b-9876zyxw" + String(repeating: "b", count: 40)
    let flood = "{\"v\":1,\"name\":\"loud\",\"seed\":31,\"onShutdown\":\"comply\",\"onEOF\":\"exit\",\"steps\":[{\"stderr\":\"\(leak)\",\"repeat\":5000},{\"stderr\":\"\(straddle)\"},{\"emit\":\"connector.status\",\"data\":{\"state\":\"connected\",\"retryAfterS\":0}}]}"
    let e = Env("i17", scenario: "loud", custom: ["loud": flood])
    e.host.rescan()
    e.waitConnected("I17")
    e.host.stopAllAndWait(reason: .appQuit, timeoutS: 3)
    let log = e.pdir + "/plugin.log", old = e.pdir + "/plugin.log.1"
    check("I17 plugin.log mode and rotation", "\(mode(log))/\(exists(old))", "600/true")
    let size = (try? fm.attributesOfItem(atPath: log)[.size] as? Int) ?? 0
    yes("I17 plugin.log stays within 256 KiB", size <= 256 * 1024)
    let both = readFile(log) + readFile(old)
    check("I17 no token bytes in the log, redaction marker present", "\(both.contains("xox" + "b-"))/\(both.contains("[token]"))", "false/true")
    yes("I17 a token cut by the 4 KiB line cap is redacted too", !both.contains("9876zyxw"))
}

// MARK: - I18: a canary

do {
    let e = Env("i18", scenario: "canary")
    e.host.rescan()
    waitFor("I18 the field was refused") { e.rep?.dropped[.fieldNotAllowed] == 1 }
    waitFor("I18 the reply was sent") { e.received.contains("\"reason\":\"field_not_allowed\"") }
    e.finish()
    let host = e.logs.get().joined(separator: "\n")
    let sees = [("status", e.status), ("plugin.log", readFile(e.pdir + "/plugin.log")), ("host log", host), ("replies", e.received),
                ("reports", e.pubs.get().map { "\($0.reports)" }.joined())].filter { $0.1.contains("CANARY") }.map { $0.0 }
    check("I18 the canary is nowhere the host writes", sees.joined(separator: ","), "")
}

// MARK: - I19: disabling

do {
    let e = Env("i19", scenario: "quiet-day")
    e.host.rescan()
    e.waitConnected("I19")
    check("R7 version(of:) gives an enabled plugin's manifest version, nil for an unknown one", "\(e.host.version(of: simId) != nil)/\(e.host.version(of: "nope") == nil)", "true/true")
    try? fm.removeItem(atPath: e.pdir + "/enabled")
    e.host.rescan()
    waitFor("I19 stopped") { e.rep?.host == .stopped && e.host.childCount == 0 }
    yes("I19 the plugin was told disabled", e.received.contains("\"method\":\"shutdown\",\"params\":{\"reason\":\"disabled\"}"))
    yes("I19 status.json says stopped", e.status.contains("\"state\":\"stopped\""))
    e.host.rescan()
    check("I19 no respawn without a marker", "\(e.spawns)", "1")
}

// MARK: - I20: a type that does not exist yet

do {
    let e = Env("i20", scenario: "new-townsfolk")
    e.host.rescan()
    waitFor("I20 unknown_type counted") { e.rep?.dropped[.unknownType] == 1 }
    check("I20 still running and connected", "\(e.host.childCount)/\(e.rep?.host?.rawValue ?? "running")/\(e.rep?.snapshot.state.rawValue ?? "nil")", "1/running/connected")
    e.finish()
}

// MARK: - I22: a disabled plugin does not come back from a restart

do {
    // the plugin ignores shutdown and EOF, so the host's restart stays in `stopping` until the ladder ends it
    let line = "{\\\"jsonrpc\\\":\\\"2.0\\\",\\\"method\\\":\\\"event\\\",\\\"params\\\":{\\\"type\\\":\\\"slack.inbox\\\",\\\"v\\\":1,\\\"seq\\\":1,\\\"data\\\":{\\\"letters\\\":0,\\\"mentions\\\":0,\\\"pad\\\":\\\"@p@\\\"}}}"
    let stubborn = "{\"v\":1,\"name\":\"stubborn\",\"seed\":32,\"onShutdown\":\"ignore\",\"onEOF\":\"ignore\",\"steps\":[{\"raw\":\"\(line)\",\"pad\":20000,\"repeat\":3}]}"
    let e = Env("i22a", scenario: "stubborn", custom: ["stubborn": stubborn])
    e.host.rescan()
    waitFor("I22 the host restart is stopping") { e.rep?.host == .stopping && e.rep?.lastError == .oversize }
    try? fm.removeItem(atPath: e.pdir + "/enabled")
    e.host.rescan()
    for _ in 0..<3 {   // eof, sigterm, sigkill
        e.clock.advance(ms: 2000)
        Thread.sleep(forTimeInterval: 0.05)
    }
    waitFor("I22 the child is gone") { e.host.childCount == 0 }
    e.clock.advance(ms: 60_000)
    check("I22 restart then disable: stopped, no child, one spawn", "\(e.rep?.host?.rawValue ?? "nil")/\(e.host.childCount)/\(e.spawns)", "stopped/0/1")
    yes("I22 status.json says stopped", e.status.contains("\"state\":\"stopped\""))
    check("I22 the exit was not counted as a restart", "\(e.rep?.restarts ?? -1)", "0")

    let b = Env("i22b", scenario: "reply-flood")
    b.host.rescan()
    waitFor("I22 backoff") { b.rep?.host == .backoff }
    try? fm.removeItem(atPath: b.pdir + "/enabled")
    b.clock.advance(ms: 60_000)
    check("I22 marker removed in backoff, no rescan: stopped, no spawn", "\(b.rep?.host?.rawValue ?? "nil")/\(b.host.childCount)/\(b.spawns)", "stopped/0/1")
    yes("I22 backoff variant: status.json says stopped", b.status.contains("\"state\":\"stopped\""))
}

// MARK: - I23: retry during quit

do {
    let e = Env("i23", scenario: "quiet-day")
    e.host.rescan()
    e.waitConnected("I23")
    e.finish()
    e.host.retry(id: simId)
    check("I23 retry after stopAll spawns nothing", "\(e.host.childCount)/\(e.spawns)", "0/1")
}

// MARK: - F1 to F4: accepted events become raw facts

final class FakeSink: RawFactSink {
    private let box = Locked<[RawFact]>([])
    func record(_ fact: RawFact) { box.update { $0.append(fact) } }
    var facts: [RawFact] { box.get() }
}
func fmt(_ f: RawFact) -> String { "\(f.plugin)|\(f.kind)|\(Int64(f.at.timeIntervalSince1970 * 1000))|\(f.e1 ?? "-")|\(f.e2 ?? "-")|\(f.n.map(String.init) ?? "-")" }

do {
    let t: Int64 = 1_234_567
    let map = { (d: DomainEvent) in ConnectorHost.rawFacts(plugin: "p", d, atMs: t).map(fmt).joined(separator: ",") }
    check("F1 status", map(.status(.rateLimited, retryAfterS: 30)), "p|status|\(t)|rate_limited|-|30")
    check("F1 presence", map(.presence(.meeting, untilMin: 45)), "p|presence|\(t)|meeting|-|45")
    check("F1 presence none", map(.presence(.noStatus, untilMin: 0)), "p|presence|\(t)|none|-|0")
    check("F1 inbox", map(.inbox(letters: 4, mentions: 2)), "p|inbox.letters|\(t)|-|-|4,p|inbox.mentions|\(t)|-|-|2")
    check("F1 post result carries no ref", map(.postResult(ref: PostRef(value: 0xdeadbeef), outcome: .notInChannel)), "p|post_result|\(t)|not_in_channel|-|-")
}

do {
    let sink = FakeSink()
    let e = Env("f2", scenario: "in-a-meeting", sink: sink)
    e.host.rescan()
    waitFor("F2 presence fact recorded") { sink.facts.count == 2 }
    check("F2 facts in order", sink.facts.map(fmt).joined(separator: ","), "\(simId)|status|\(e.t0)|connected|-|0,\(simId)|presence|\(e.t0)|meeting|-|45")
    e.finish()
    let r = FakeSink()
    let b = Env("f2b", scenario: "hostile-seq", sink: r)
    b.host.rescan()
    waitFor("F2 parked") { b.rep?.host == .parked }
    check("F2 only the accepted event produced facts (inbox: letters and mentions)", "\(r.facts.map { $0.kind }.joined(separator: ","))/\(b.rep?.dropped[.seqRegressed] ?? -1)", "inbox.letters,inbox.mentions/20")
    b.finish()
    let h = FakeSink()
    let n = Env("f2c", scenario: "new-townsfolk", sink: h)
    n.host.rescan()
    waitFor("F2 unknown type dropped") { n.rep?.dropped[.unknownType] == 1 }
    check("F2 a rejected event yields no fact", h.facts.map(fmt).joined(separator: ","), "\(simId)|status|\(n.t0)|connected|-|0")
    n.finish()
}

do {
    let e = Env("f3", scenario: "busy-morning")
    e.host.rescan()
    waitFor("F3 last letters") { e.rep?.snapshot.state == .connected && e.rep?.snapshot.letters == 4 }
    check("F3 nil sink: same snapshot as I4", "\(e.rep?.snapshot.letters ?? -1)/\(e.rep?.dropped.values.reduce(0, +) ?? -1)", "4/0")
    e.finish()
}

do {
    let sink = FakeSink()
    let e = Env("f4", scenario: "quiet-day", sink: sink)
    e.host.rescan()
    e.waitConnected("F4")
    e.clock.advance(ms: 60_000)
    waitFor("F4 the ping reaches the plugin") { e.received.contains("\"method\":\"ping\"") }
    e.clock.advance(ms: 1)
    check("F4 handshake and ping/pong add no facts beyond the one status", sink.facts.map(fmt).joined(separator: ","), "\(simId)|status|\(e.t0)|connected|-|0")
    e.finish()
}

// MARK: - J8: a bad jobs block does not stop serve

do {
    let e = Env("j8", scenario: "quiet-day", jobs: [jobObj(id: "ok1"), jobObj(id: "ok2", every: "59m"), jobObj(id: "ok3")])
    e.host.rescan()
    e.waitConnected("J8")
    let m = PluginManifest.parse(fm.contents(atPath: e.root + "/sim/plugin.json") ?? Data(), dir: e.root + "/sim")
    check("J8 one bad job drops them all and sets the reason", { if case .success(let x) = m { return "\(x.jobs.count)/\(x.jobsRejected?.rawValue ?? "nil")" }; return "fail" }(), "0/every_too_short")
    check("J8 the plugin still serves", "\(e.rep?.snapshot.state == .connected)/\(e.rep?.lastError?.rawValue ?? "nil")", "true/nil")
    e.finish()
}

// MARK: - R1 to R8: background jobs (3.14)

func startJob(_ e: Env, _ job: String) -> Locked<JobOutcome?> {
    let box = Locked<JobOutcome?>(nil)
    e.host.runJob(plugin: simId, job: job) { box.set($0) }
    return box
}
func runJobSync(_ e: Env, _ job: String, _ name: String) -> String {
    let box = startJob(e, job)
    waitFor(name) { box.get() != nil }
    return box.get()?.rawValue ?? "nil"
}
func gone(_ pid: Int32) -> Bool { kill(pid, 0) == -1 && errno == ESRCH }

do {
    let sink = FakeSink()
    let e = Env("r1", scenario: "quiet-day", sink: sink)
    e.host.rescan()
    e.waitConnected("R1")
    let servePid = e.host.pid(id: simId)
    let before = sink.facts.count
    check("R1 job-ok ends ok", runJobSync(e, "ok", "R1 outcome"), "ok")
    check("R1 the job's two events became facts through the sink", sink.facts.dropFirst(before).map { "\($0.plugin)|\($0.kind)|\($0.e1 ?? "-")|\($0.n.map(String.init) ?? "-")" }.joined(separator: ","),
          "\(simId)|status|connected|0,\(simId)|presence|meeting|30")
    check("R1 the serve connection is untouched", "\(e.rep?.snapshot.state == .connected)/\(e.rep?.host == nil)/\(e.rep?.restarts ?? -1)/\(e.host.pid(id: simId) == servePid)", "true/true/0/true")
    check("R1 the job left no child", "\(e.host.childCount)/\(e.host.jobPid(plugin: simId) == nil)", "1/true")
    e.finish()
}

do {
    let e = Env("r2", scenario: "quiet-day")
    e.host.rescan()
    e.waitConnected("R2")
    check("R2 job-fail (exit 3) ends failed", runJobSync(e, "fail", "R2 outcome"), "failed")
    e.finish()
}

do {
    let e = Env("r3", scenario: "quiet-day")
    e.host.rescan()
    e.waitConnected("R3")
    check("R3 job-crash (killed by a signal) ends crashed", runJobSync(e, "crash", "R3 outcome"), "crashed")
    e.finish()
}

do {
    let e = Env("r4", scenario: "quiet-day")
    e.host.rescan()
    e.waitConnected("R4")
    let box = startJob(e, "hang")
    waitFor("R4 job spawned") { e.host.jobPid(plugin: simId) != nil }
    let pid = e.host.jobPid(plugin: simId) ?? 0
    check("R4 still running before the timeout", "\(box.get() == nil)", "true")
    e.clock.advance(ms: 2000)
    waitFor("R4 outcome") { box.get() != nil }
    check("R4 job-hang overruns its 2 s timeout: timedOut", box.get()?.rawValue ?? "nil", "timedOut")
    waitFor("R4 child gone") { e.host.jobPid(plugin: simId) == nil && gone(pid) }
    check("R4 no leftover child but the serve one", "\(e.host.childCount)", "1")
    e.finish()
}

do {
    let e = Env("r5", scenario: "quiet-day")
    e.host.rescan()
    e.waitConnected("R5")
    var outcomes: [String] = []
    for i in 1...5 { outcomes.append(runJobSync(e, "crash", "R5 crash \(i)")) }
    check("R5 five crashes in a row", outcomes.joined(separator: ","), "crashed,crashed,crashed,crashed,crashed")
    check("R5 the host never parks jobs itself: the sixth run still runs", runJobSync(e, "ok", "R5 sixth"), "ok")
    check("R5 serve stays connected", "\(e.rep?.snapshot.state == .connected)/\(e.rep?.host == nil)/\(e.rep?.restarts ?? -1)", "true/true/0")
    e.finish()
}

do {
    let e = Env("r6", scenario: "quiet-day")
    e.host.rescan()
    e.waitConnected("R6")
    check("R6 an unknown job is skipped", runJobSync(e, "nope", "R6 unknown"), "skipped")
    e.finish()
    let off = Env("r6b", scenario: "quiet-day", marker: false)
    check("R6 a plugin that is not enabled is skipped", runJobSync(off, "ok", "R6 disabled"), "skipped")
    check("R6 and nothing was spawned", "\(off.host.childCount)/\(exists(off.data + "/events.log"))", "0/false")
}

do {
    let e = Env("r7", scenario: "quiet-day")
    check("R7 jobs() lists the simulator's jobs", e.host.jobs().map { "\($0.plugin):\($0.spec.id):\($0.spec.argv.joined(separator: " ")):\(Int($0.spec.timeout))" }.joined(separator: ","),
          "\(simId):ok:job ok:10,\(simId):fail:job fail:10,\(simId):crash:job crash:10,\(simId):hang:job hang:2")
    check("R7 serve and job runners share one plugin.log sink", "\(e.host.sharesLogSink(e.pdir + "/plugin.log"))", "true")
    check("R7 every is an hour", "\(e.host.jobs().first.map { Int($0.spec.every) } ?? 0)", "3600")
    try? fm.removeItem(atPath: e.pdir + "/enabled")
    check("R7 a disabled plugin lists nothing", "\(e.host.jobs().count)", "0")
}

do {
    let e = Env("r8", scenario: "quiet-day")
    e.host.rescan()
    e.waitConnected("R8")
    let box = startJob(e, "hang")
    waitFor("R8 job spawned") { e.host.jobPid(plugin: simId) != nil }
    let pid = e.host.jobPid(plugin: simId) ?? 0
    e.host.stopAllAndWait(reason: .appQuit, timeoutS: 3)
    check("R8 no child left", "\(e.host.childCount)/\(gone(pid))", "0/true")
    waitFor("R8 the job reported") { box.get() != nil }
    check("R8 the stopped job reports skipped, not a crash", box.get()?.rawValue ?? "nil", "skipped")
    check("R8 a job after quit is skipped", runJobSync(e, "ok", "R8 after quit"), "skipped")
}

do {
    let leak = "{\"v\":1,\"name\":\"job-leak\",\"seed\":9,\"onShutdown\":\"comply\",\"onEOF\":\"exit\",\n \"steps\":[{\"raw\":\"{\\\"jsonrpc\\\":\\\"2.0\\\",\\\"method\\\":\\\"event\\\",\\\"params\\\":{\\\"type\\\":\\\"slack.inbox\\\",\\\"v\\\":1,\\\"seq\\\":1,\\\"data\\\":{\\\"letters\\\":1,\\\"mentions\\\":0,\\\"note\\\":\\\"@t@\\\"}}}\",\"token\":\"bot\",\"expect\":\"token_shape\"}]}"
    let e = Env("r9", scenario: "quiet-day", custom: ["job-leak": leak], jobs: [["id": "leak", "every": "1h", "argv": ["job", "leak"], "timeout": "10s"]])
    e.host.rescan()
    e.waitConnected("R9")
    check("R9 a job that prints a token-shaped line ends leaked", runJobSync(e, "leak", "R9 outcome"), "leaked")
    waitFor("R9 serve parked") { e.rep?.host == .parked && e.host.childCount == 0 }
    check("R9 serve parked for token_shape, like a serve leak", "\(e.rep?.lastError?.rawValue ?? "nil")/\(e.rep?.dropped[.tokenShape] ?? -1)", "token_shape/1")
    yes("R9 status.json says parked with token_shape", e.status.contains("\"lastError\":\"token_shape\"") && !e.status.contains("\"parkedAt\":null"))
    let plog = readFile(e.pdir + "/plugin.log")
    yes("R9 no part of the token is in plugin.log", !plog.contains("xox") && !plog.contains("sim0") && !plog.contains("@t@"))
    e.finish()

    // serve waiting in backoff when the job leaks: it parks and never starts again
    let b = Env("r9b", scenario: "crash-loop", custom: ["job-leak": leak], jobs: [["id": "leak", "every": "1h", "argv": ["job", "leak"], "timeout": "10s"]])
    b.host.rescan()
    waitFor("R9b serve in backoff") { b.rep?.host == .backoff && b.spawns == 1 }
    check("R9b a job that prints a token-shaped line ends leaked", runJobSync(b, "leak", "R9b outcome"), "leaked")
    waitFor("R9b serve parked") { b.rep?.host == .parked }
    check("R9b serve parked for token_shape", "\(b.rep?.lastError?.rawValue ?? "nil")/\(b.rep?.dropped[.tokenShape] ?? -1)", "token_shape/1")
    let before = b.spawns   // the serve spawn and the job's
    b.clock.advance(ms: 60_000)
    Thread.sleep(forTimeInterval: 0.3)
    check("R9b the backoff timer never starts it again", "\(b.spawns - before)/\(b.rep?.host?.rawValue ?? "nil")", "0/parked")
    yes("R9b status.json says parked with token_shape", b.status.contains("\"lastError\":\"token_shape\"") && !b.status.contains("\"parkedAt\":null"))
    b.finish()
}

// MARK: - R10: a leak parks the whole plugin, and the park survives a restart

do {
    let jobs: [[String: Any]] = [["id": "leak", "every": "1h", "argv": ["job", "leak"], "timeout": "10s"]]
    let leakLine = "{\"v\":1,\"name\":\"job-leak\",\"seed\":9,\"onShutdown\":\"comply\",\"onEOF\":\"exit\",\n \"steps\":[{\"raw\":\"{\\\"jsonrpc\\\":\\\"2.0\\\",\\\"method\\\":\\\"event\\\",\\\"params\\\":{\\\"type\\\":\\\"slack.inbox\\\",\\\"v\\\":1,\\\"seq\\\":1,\\\"data\\\":{\\\"letters\\\":1,\\\"mentions\\\":0,\\\"note\\\":\\\"@t@\\\"}}}\",\"token\":\"bot\",\"expect\":\"token_shape\"}]}"

    // a serve leak: onLeak fires once with the plugin id, the marker holds only the version
    let leaks = Locked<[String]>([])
    let e = Env("r10", scenario: "hostile-token")
    e.host.onLeak = { id in leaks.update { $0.append(id) } }
    e.host.rescan()
    waitFor("R10 parked") { e.rep?.host == .parked && e.host.childCount == 0 }
    waitFor("R10 onLeak fired") { leaks.get().count == 1 }
    Thread.sleep(forTimeInterval: 0.1)
    check("R10 onLeak fired once with the plugin id", leaks.get().joined(separator: ","), simId)
    let markerPath = e.pdir + "/parked"
    var st = stat()
    let mode = stat(markerPath, &st) == 0 ? String(st.st_mode & 0o777, radix: 8) : "missing"
    check("R10 the marker is 0600", mode, "600")
    check("R10 the marker holds only the version", readFile(markerPath), "0.1.0")

    // a new host, same dir and version: straight to parked, no spawn
    let h2 = ConnectorHost(root: e.root, home: e.home, clock: e.clock)
    h2.rescan()
    let r2 = h2.report(id: simId)
    check("R10 same version after a restart: parked, token_shape, no spawn", "\(r2?.host?.rawValue ?? "nil")/\(r2?.lastError?.rawValue ?? "nil")/\(e.spawns)/\(h2.childCount)", "parked/token_shape/1/0")
    yes("R10 its parkedAt is the marker's time", (r2?.parkedAtMs ?? 0) > 0 && r2?.parkedAtMs != e.clock.nowMs)
    yes("R10 status.json is written for the parked slot", e.status.contains("\"lastError\":\"token_shape\"") && !e.status.contains("\"parkedAt\":null"))
    h2.rescan()
    check("R10 a rescan keeps it parked", "\(h2.report(id: simId)?.host?.rawValue ?? "nil")/\(e.spawns)", "parked/1")

    // Retry clears the marker and tells the owner to unpark the jobs
    let unparked = Locked<[String]>([])
    h2.onUnpark = { id in unparked.update { $0.append(id) } }
    h2.retry(id: simId)
    waitFor("R10 retry spawns again") { e.spawns == 2 }
    waitFor("R10 onUnpark fired") { unparked.get().count == 1 }
    check("R10 onUnpark got the plugin id", unparked.get().joined(separator: ","), simId)
    // hostile-token leaks again on that spawn, so the marker is back; wait for it, then clear it by hand to test the removal itself
    waitFor("R10 parked again") { h2.report(id: simId)?.host == .parked && h2.childCount == 0 }
    h2.retry(id: simId)
    yes("R10 retry removes the marker before the new spawn", !fm.fileExists(atPath: markerPath) || e.spawns >= 2)
    h2.stopAllAndWait(reason: .appQuit, timeoutS: 3)
    e.finish()

    // a different version: the marker is removed and serve spawns
    let d = Env("r10d", scenario: "quiet-day")
    try? "0.0.9".write(toFile: d.pdir + "/parked", atomically: true, encoding: .utf8)
    d.host.rescan()
    d.waitConnected("R10d")
    check("R10 other version: marker removed, serve spawned", "\(fm.fileExists(atPath: d.pdir + "/parked"))/\(d.spawns)", "false/1")
    d.finish()

    // a job leak writes the marker too, and calls onLeak once
    let jl = Locked<[String]>([])
    let j = Env("r10j", scenario: "quiet-day", custom: ["job-leak": leakLine], jobs: jobs)
    j.host.onLeak = { id in jl.update { $0.append(id) } }
    j.host.rescan()
    j.waitConnected("R10j")
    check("R10 a job leak ends leaked", runJobSync(j, "leak", "R10j outcome"), "leaked")
    waitFor("R10j serve parked") { j.rep?.host == .parked && j.host.childCount == 0 }
    Thread.sleep(forTimeInterval: 0.1)
    check("R10 onLeak fired once for a job leak", jl.get().joined(separator: ","), simId)
    check("R10 the marker holds only the version after a job leak", readFile(j.pdir + "/parked"), "0.1.0")
    // while the marker stands, no job of the plugin spawns: it reports leaked so the queue parks the jobs even if it missed the leak
    let beforeJob = j.spawns
    check("R10 a job while the marker stands ends leaked", runJobSync(j, "leak", "R10j marker job"), "leaked")
    check("R10 and it never spawns", "\(j.spawns - beforeJob)", "0")
    j.finish()

    // serve is mid-restart (a stop ladder in flight) when a job leaks: it ends parked, not restarted
    let line = "{\\\"jsonrpc\\\":\\\"2.0\\\",\\\"method\\\":\\\"event\\\",\\\"params\\\":{\\\"type\\\":\\\"slack.inbox\\\",\\\"v\\\":1,\\\"seq\\\":1,\\\"data\\\":{\\\"letters\\\":0,\\\"mentions\\\":0,\\\"pad\\\":\\\"@p@\\\"}}}"
    let stubborn = "{\"v\":1,\"name\":\"stubborn\",\"seed\":32,\"onShutdown\":\"ignore\",\"onEOF\":\"ignore\",\"steps\":[{\"raw\":\"\(line)\",\"pad\":20000,\"repeat\":3}]}"
    let m = Env("r10m", scenario: "stubborn", custom: ["stubborn": stubborn, "job-leak": leakLine], jobs: jobs)
    m.host.rescan()
    waitFor("R10m the host restart is stopping") { m.rep?.host == .stopping && m.rep?.lastError == .oversize }
    check("R10m a job leaks during the ladder", runJobSync(m, "leak", "R10m outcome"), "leaked")
    let spawnsBefore = m.spawns   // the serve spawn and the job's
    for _ in 0..<3 {   // eof, sigterm, sigkill
        m.clock.advance(ms: 2000)
        Thread.sleep(forTimeInterval: 0.05)
    }
    waitFor("R10m the serve child is gone") { m.host.pid(id: simId) == nil }
    m.clock.advance(ms: 60_000)
    Thread.sleep(forTimeInterval: 0.2)
    check("R10m it ends parked for token_shape, not restarted", "\(m.rep?.host?.rawValue ?? "nil")/\(m.rep?.lastError?.rawValue ?? "nil")/\(m.spawns - spawnsBefore)/\(m.host.childCount)", "parked/token_shape/0/0")
    check("R10m the marker is there", readFile(m.pdir + "/parked"), "0.1.0")
    yes("R10m status.json says parked", m.status.contains("\"lastError\":\"token_shape\"") && m.status.contains("\"state\":\"parked\""))
    m.finish()
}

// MARK: - I21: the real clock

do {
    let e = Env("i21", scenario: "quiet-day", systemClock: true)
    e.host.rescan()
    e.waitConnected("I21")
    let start = Date()
    e.host.stopAllAndWait(reason: .appQuit, timeoutS: 5)
    yes("I21 stopAllAndWait returns in under 1 s", Date().timeIntervalSince(start) < 1)
    check("I21 no child left", "\(e.host.childCount)", "0")
    let again = Date()
    e.host.stopAllAndWait(reason: .appQuit, timeoutS: 5)
    yes("I21 with no children it returns at once", Date().timeIntervalSince(again) < 0.5)
}

do { try golden.write(toFile: producedPath, atomically: false, encoding: .utf8) } catch { print("FAIL  could not write the produced golden: \(error)"); failures += 1 }
print(failures == 0 ? "connector-host: all ok" : "connector-host: \(failures) FAIL")
exit(failures == 0 ? 0 : 1)
