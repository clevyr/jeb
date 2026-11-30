// Checks the connector simulator (plugins/sim). Compiled by run-sim-test.sh with the simulator's sources (not its
// main.swift), desktop/src/ConnectorWire.swift and Sanitize.swift, so the real Sanitize judges what the simulator writes.
// Arguments: the repo root, and the path of a freshly built jeb-sim.
//
// S1 scenario files load and the full set is present      S2 the core is deterministic
// S3 the core's lines go through Sanitize.accept          S4 live mode's stream is valid, rising and slow enough
// S5 the built binary over pipes                          S6 repo rules (never bundled, no token literal)
// Mechanics only: no check reads the content of a generated value.

import Foundation

var failures = 0
var checks = 0
func check(_ name: String, _ got: String?, _ want: String?) {
    checks += 1
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got ?? "nil"), want \(want ?? "nil")"); failures += 1 }
}
func yes(_ name: String, _ condition: Bool) { check(name, condition ? "yes" : "no", "yes") }

let root = CommandLine.arguments[1]
let binary = CommandLine.arguments[2]
let scenarioDir = root + "/plugins/sim/scenarios"
let fm = FileManager.default

// MARK: - S1 scenarios

let required = ["quiet-day", "busy-morning", "in-a-meeting", "new-townsfolk", "token-revoked", "event-flood", "reply-flood", "hostile-token",
                "hostile-oversize-token", "hostile-bad-json", "hostile-seq", "one-mib-line", "ignore-shutdown", "crash-loop", "old-protocol",
                "init-silent", "ping-silent", "no-read", "stderr-flood", "canary", "job-ok", "job-hang", "job-crash", "job-fail"]
var scenarios: [String: SimScenario] = [:]
let files = ((try? fm.contentsOfDirectory(atPath: scenarioDir)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
yes("S1 scenario files found", !files.isEmpty)
for f in files {
    let name = String(f.dropLast(5))
    do {
        let s = try SimScenario.load(name: name, dir: scenarioDir)
        check("S1 load \(name)", s.name, name)
        scenarios[name] = s
    } catch {
        check("S1 load \(name)", "error \(error)", "loaded")
    }
}
for r in required { yes("S1 present \(r)", scenarios[r] != nil) }
yes("S1 name with a slash is refused", (try? SimScenario.load(name: "../quiet-day", dir: scenarioDir)) == nil)
yes("S1 name with capitals is refused", (try? SimScenario.load(name: "Quiet-Day", dir: scenarioDir)) == nil)
yes("S1 missing file is refused", (try? SimScenario.load(name: "no-such-scenario", dir: scenarioDir)) == nil)
yes("S1 41-character name is refused", !SimScenario.validName(String(repeating: "a", count: 41)))

let manifestData = fm.contents(atPath: root + "/plugins/sim/plugin.json") ?? Data()
let manifest = (try? JSONSerialization.jsonObject(with: manifestData)) as? [String: Any] ?? [:]
check("S1 manifest id", manifest["id"] as? String, "com.jeb.sim")
check("S1 manifest kind", manifest["kind"] as? String, "connector")
check("S1 manifest emits", (manifest["emits"] as? [String]).map { $0.joined(separator: ",") }, SimWire.emits.joined(separator: ","))
check("S1 manifest accepts", (manifest["accepts"] as? [String]).map { $0.joined(separator: ",") }, SimWire.accepts.joined(separator: ","))
check("S1 manifest serve", ((manifest["exec"] as? [String: Any])?["serve"] as? [String]).map { $0.joined(separator: " ") }, "serve --live")

check("S1 parse scenario", SimOptions.parse(["serve", "--scenario", "quiet-day", "--seed", "5"]).map { "\($0.mode) \($0.seed ?? -1)" }, "scenario(\"quiet-day\") 5")
check("S1 parse live", SimOptions.parse(["serve", "--live"])?.mode == .live ? "live" : "other", "live")
check("S1 parse setup", SimOptions.parse(["setup"])?.mode == .setup ? "setup" : "other", "setup")
yes("S1 parse refuses no mode", SimOptions.parse(["serve"]) == nil)
yes("S1 parse refuses unknown flag", SimOptions.parse(["serve", "--live", "--bogus", "1"]) == nil)

// MARK: - the Sanitize side

let hostGrants = Grants.offer(connectorId: SimWire.connectorId, manifestEmits: SimWire.emits, manifestAccepts: SimWire.accepts,
                              grantedEmits: SimWire.emits, grantedAccepts: ["jeb.ack@1"], eventsPerMinute: 30, maxLineBytes: 16384)
let declaredEmits = EventType.allCases.filter { $0.inbound }
let declaredAccepts = EventType.allCases.filter { !$0.inbound }
let realGrants = hostGrants.narrowed(emits: declaredEmits, accepts: declaredAccepts)
// the same grants with a bucket no scenario can empty, so the rate limit does not hide a reject the scenario expects
let roomyGrants = Grants(connectorId: realGrants.connectorId, offeredEmits: realGrants.offeredEmits, offeredAccepts: realGrants.offeredAccepts,
                         emits: realGrants.emits, accepts: realGrants.accepts, eventsPerMinute: 30, burst: 1_000_000, maxLineBytes: 16384)
let t0: Int64 = 1_000_000
let issuedIds: [Int: IssuedRequest] = [1: .initialize, 10: .ping, 11: .ping, 20: .shutdown]

func lineBytes(_ d: Data?) -> [UInt8] { Array((d ?? Data()).dropLast()) }

/// What the host would send, in order: initialize, two pings, three acks, shutdown; then the input ends.
func drive(_ s: SimScenario, seed: Int? = nil) -> [SimOut] {
    var core = SimCore(scenario: s, seed: seed)
    var outs = core.start()
    let hostLines: [[UInt8]] = [
        lineBytes(ConnectorWire.initialize(id: 1, hostVersion: "1.10.0", grants: hostGrants)),
        lineBytes(ConnectorWire.ping(id: 10)), lineBytes(ConnectorWire.ping(id: 11)),
        lineBytes(ConnectorWire.ack(seq: 1, what: .inbox)), lineBytes(ConnectorWire.ack(seq: 2, what: .inbox)), lineBytes(ConnectorWire.ack(seq: 3, what: .inbox)),
        lineBytes(ConnectorWire.shutdown(id: 20, reason: .appQuit)),
    ]
    for l in hostLines { outs += core.received(l) }
    outs += core.eof()
    return outs
}

/// Runs the written lines through Sanitize.accept. Returns (accepted, rejected reasons in order, mismatches against `expect:` records).
func judge(_ outs: [SimOut], grants: Grants) -> (accepted: Int, rejected: [String], mismatches: Int) {
    var state = SeqState(nowMs: t0, issued: issuedIds, bucket: RateBucket.full(burst: grants.burst, atMs: t0))
    var expect: String?
    var accepted = 0, rejected: [String] = [], mismatches = 0
    for out in outs {
        switch out {
        case .record(let r) where r.hasPrefix("expect:"): expect = String(r.dropFirst(7))
        case .write(let bytes):
            switch Sanitize.accept(line: Data(bytes.dropLast()), grants: grants, last: state) {
            case .success(let a):
                accepted += 1
                state = a.next
                if expect != nil { mismatches += 1 }
            case .failure(let reject):
                var reason = "other"
                if case .dropped(let why, _) = reject { reason = why.rawValue }
                rejected.append(reason)
                if expect != reason { mismatches += 1 }
            }
            expect = nil
        default: break
        }
    }
    return (accepted, rejected, mismatches)
}

// MARK: - S2 determinism, S3 Sanitize

for name in scenarios.keys.sorted() {
    let s = scenarios[name]!
    yes("S2 \(name) is identical on two runs", drive(s) == drive(s))
    yes("S2 \(name) is identical on two runs with seed 99", drive(s, seed: 99) == drive(s, seed: 99))
    let outs = drive(s)
    let wanted = outs.filter { if case .record(let r) = $0 { return r.hasPrefix("expect:") } else { return false } }.count
    let result = judge(outs, grants: roomyGrants)
    check("S3 \(name): lines match their expectation", "\(result.mismatches)", "0")
    check("S3 \(name): expected rejects happened", "\(result.rejected.count)", "\(wanted)")
}
// under the real rate (burst 10, no refill here) the first 10 of the 40 events pass and the other 30 are rate_limited
let flood = judge(drive(scenarios["event-flood"]!), grants: realGrants)
check("S3 event-flood under the real rate: rejects", "\(flood.rejected.count)", "\(40 - ConnectorWire.burst)")
yes("S3 event-flood under the real rate: all rate_limited", flood.rejected.allSatisfy { $0 == "rate_limited" })

// MARK: - S4 live mode

for seed in 1...3 {
    var gen = SimLiveGen(seed: UInt64(seed))
    var state = SeqState(nowMs: t0)
    var lastSeq: UInt32?
    var bad = 0, slow = 0, notRising = 0
    var firstReject: String?
    for i in 0..<500 {
        if i % 37 == 36 { gen.ack() }
        let step = gen.next()
        if step.delayMs < 2000 { slow += 1 }
        state.nowMs += Int64(step.delayMs)
        switch Sanitize.accept(line: Data(step.line.dropLast()), grants: realGrants, last: state) {
        case .success(let a):
            state = a.next
            if case .event(let seq, _) = a.event {
                if let l = lastSeq, seq <= l { notRising += 1 }
                lastSeq = seq
            }
        case .failure(let r):
            bad += 1
            if firstReject == nil { firstReject = "\(r)" }
        }
    }
    check("S4 seed \(seed): lines accepted", "\(bad) \(firstReject ?? "")", "0 ")
    check("S4 seed \(seed): seq strictly rises", "\(notRising)", "0")
    check("S4 seed \(seed): delays at least 2000 ms", "\(slow)", "0")
}
var twinA = SimLiveGen(seed: 5), twinB = SimLiveGen(seed: 5)
var twinSame = true
for _ in 0..<50 { if twinA.next().line != twinB.next().line { twinSame = false } }
yes("S4 the same seed gives the same stream", twinSame)

// MARK: - S5 the built binary

struct RunResult { var out: [UInt8]; var status: Int32; var secs: Double }

func runSim(_ args: [String], input: [UInt8] = [], env: [String: String] = [:], cwd: String, timeout: Double = 15) -> RunResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: binary)
    p.arguments = args
    p.environment = ["PATH": "/usr/bin:/bin"].merging(env) { _, new in new }
    p.currentDirectoryURL = URL(fileURLWithPath: cwd)
    let stdin = Pipe(), stdout = Pipe()
    p.standardInput = stdin
    p.standardOutput = stdout
    p.standardError = FileHandle.nullDevice
    let started = Date()
    do { try p.run() } catch { return RunResult(out: [], status: -1, secs: 0) }
    let pid = p.processIdentifier
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { kill(pid, SIGKILL) } }
    try? stdin.fileHandleForWriting.write(contentsOf: Data(input))
    try? stdin.fileHandleForWriting.close()
    let out = stdout.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return RunResult(out: [UInt8](out), status: p.terminationStatus, secs: Date().timeIntervalSince(started))
}

func scratch(_ name: String) -> String {
    let d = NSTemporaryDirectory() + "jeb-sim-test-\(getpid())-\(name)"
    try? fm.removeItem(atPath: d)
    try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}

let initLine = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocol\":1}}\n"
let pingLine = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n"
let sent = Array((initLine + pingLine).utf8)
let scenarioArgs = ["--scenarios", scenarioDir]

let quietCwd = scratch("cwd")
let quiet = runSim(["serve", "--scenario", "quiet-day"] + scenarioArgs, input: sent, cwd: quietCwd)
let expectedQuiet = [
    #"{"jsonrpc":"2.0","id":1,"result":{"protocol":1,"connector":{"id":"com.jeb.sim","version":"0.1.0"},"capabilities":{"emits":["connector.status@1","slack.presence@1","slack.inbox@1","slack.post.result@1"],"accepts":["jeb.ack@1","jeb.post@1"]}}}"#,
    #"{"jsonrpc":"2.0","method":"initialized","params":{}}"#,
    #"{"jsonrpc":"2.0","method":"event","params":{"type":"connector.status","v":1,"seq":1,"data":{"retryAfterS":0,"state":"connected"}}}"#,
    #"{"jsonrpc":"2.0","id":2,"result":{}}"#,
].map { $0 + "\n" }.joined()
check("S5 quiet-day stdout", String(decoding: quiet.out, as: UTF8.self), expectedQuiet)
check("S5 quiet-day exit status", "\(quiet.status)", "0")
yes("S5 quiet-day under 2 s", quiet.secs < 2)
check("S5 no data dir: nothing written to the working directory", ((try? fm.contentsOfDirectory(atPath: quietCwd)) ?? ["?"]).joined(separator: ","), "")

let dataDir = scratch("data")
_ = runSim(["serve", "--scenario", "quiet-day"] + scenarioArgs, input: sent, env: ["JEB_CONNECTOR_DATA": dataDir], cwd: quietCwd)
func dataFile(_ n: String) -> String? { fm.contents(atPath: dataDir + "/" + n).map { String(decoding: $0, as: UTF8.self) } }
check("S5 events.log", dataFile("events.log"), "spawn\neof\nexit 0\n")
check("S5 received.ndjson is every byte from the host", dataFile("received.ndjson"), initLine + pingLine)
yes("S5 argv.txt names the scenario", dataFile("argv.txt")?.contains("quiet-day") ?? false)
let envNames = (dataFile("env.txt") ?? "").split(separator: "\n").map(String.init)
yes("S5 env.txt holds names", envNames.contains("PATH") && envNames.contains("JEB_CONNECTOR_DATA"))
yes("S5 env.txt holds no values", !(dataFile("env.txt") ?? "").contains("/usr/bin") && !(dataFile("env.txt") ?? "").contains(dataDir))
yes("S5 fds.txt exists", dataFile("fds.txt") != nil)

let setupData = scratch("setup")
_ = runSim(["setup"], env: ["JEB_CONNECTOR_DATA": setupData], cwd: quietCwd)
_ = runSim(["forget"], env: ["JEB_CONNECTOR_DATA": setupData], cwd: quietCwd)
check("S5 setup and forget log their argv", fm.contents(atPath: setupData + "/argv.log").map { String(decoding: $0, as: UTF8.self) }, "setup\nforget\n")
let noDataSetup = runSim(["setup"], cwd: quietCwd)
check("S5 setup without a data dir exits 0", "\(noDataSetup.status)", "0")
check("S5 setup without a data dir writes nothing", ((try? fm.contentsOfDirectory(atPath: quietCwd)) ?? ["?"]).joined(separator: ","), "")

// job mode: `job <name>` runs the scenario job-<name> found beside the binary
check("S5 parse job", SimOptions.parse(["job", "ok"])?.mode == .job("ok") ? "job" : "other", "job")
yes("S5 job with no name is refused", SimOptions.parse(["job"]) == nil)
yes("S5 job with extra arguments is refused", SimOptions.parse(["job", "ok", "x"]) == nil)
let jobBeside = scratch("jobbin")
try? fm.createDirectory(atPath: jobBeside, withIntermediateDirectories: true)
try? fm.copyItem(atPath: binary, toPath: jobBeside + "/jeb-sim")
try? fm.copyItem(atPath: scenarioDir, toPath: jobBeside + "/scenarios")
func runJob(_ name: String) -> (status: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: jobBeside + "/jeb-sim")
    p.arguments = ["job", name]
    let o = Pipe(), i = Pipe()
    p.standardOutput = o
    p.standardInput = i
    p.standardError = FileHandle.nullDevice
    try? p.run()
    i.fileHandleForWriting.write(Data(initLine.utf8))
    let data = o.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    try? i.fileHandleForWriting.close()
    return (p.terminationReason == .uncaughtSignal ? -p.terminationStatus : p.terminationStatus, String(decoding: data, as: UTF8.self))
}
let jobOk = runJob("ok")
check("S5 job ok exits 0", "\(jobOk.status)", "0")
yes("S5 job ok writes the handshake and two events", jobOk.out.split(separator: "\n").count == 4 && jobOk.out.contains("slack.presence"))
check("S5 job fail exits 3", "\(runJob("fail").status)", "3")
check("S5 job crash dies by a signal", "\(runJob("crash").status)", "\(-SIGKILL)")
check("S5 an unknown job exits 2", "\(runJob("nope").status)", "2")

// the watchdog ends a simulator that ignores shutdown and end of input
let ignoreInput = Array((initLine + "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"shutdown\",\"params\":{\"reason\":\"app_quit\"}}\n").utf8)
let stubborn = runSim(["serve", "--scenario", "ignore-shutdown", "--lifetime-ms", "600"] + scenarioArgs, input: ignoreInput, cwd: quietCwd)
check("S5 ignore-shutdown is ended by the watchdog", "\(stubborn.status)", "124")
yes("S5 watchdog fires in real time (0.5 to 5 s)", stubborn.secs >= 0.5 && stubborn.secs < 5)
let badScenario = runSim(["serve", "--scenario", "../quiet-day"] + scenarioArgs, cwd: quietCwd)
check("S5 a bad scenario name exits 2", "\(badScenario.status)", "2")
let noArgs = runSim([], cwd: quietCwd)
check("S5 no arguments exits 2", "\(noArgs.status)", "2")

// MARK: - S6 repo rules

let bundles = String(decoding: fm.contents(atPath: root + "/dev/release/Bundles.swift") ?? Data(), as: UTF8.self)
yes("S6 Bundles.swift is readable", !bundles.isEmpty)
yes("S6 the release tree never names plugins/sim", !bundles.contains("plugins/sim"))
var tokenFiles: [String] = []
if let walker = fm.enumerator(atPath: root + "/plugins/sim") {
    for case let rel as String in walker {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root + "/plugins/sim/" + rel, isDirectory: &isDir), !isDir.boolValue,
              let data = fm.contents(atPath: root + "/plugins/sim/" + rel) else { continue }
        if Sanitize.hasTokenShape([UInt8](data)) { tokenFiles.append(rel) }
    }
}
check("S6 no file under plugins/sim holds a token-shaped string", tokenFiles.joined(separator: ","), "")
yes("S6 the binary is not left in the repo", !fm.fileExists(atPath: root + "/plugins/sim/jeb-sim"))

for d in [quietCwd, dataDir, setupData] { try? fm.removeItem(atPath: d) }
print("sim: \(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
