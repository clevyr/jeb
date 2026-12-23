// Job queue test (S8, tests 29-37 plus the waiting cap). Plain swiftc; prints "ok" / "FAIL" rows.
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
var failed = 0
func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
    if cond { print("ok    \(name)") } else { failed += 1; print("FAIL  \(name) \(detail())") }
}

final class FakeClock: HostClock {
    var nowMs: Int64 = 1_000_000_000_000
    var pending: [(ms: Int64, fire: () -> Void, q: DispatchQueue)] = []
    final class T: HostTimer { func cancel() {} }
    func after(ms: Int64, on queue: DispatchQueue, _ fire: @escaping () -> Void) -> HostTimer {
        pending.append((ms, fire, queue)); return T()
    }
    func advance(_ s: TimeInterval) { nowMs += Int64(s * 1000) }
}

final class FakeConditions: JobConditions {
    var asleep = false, lowPower = false
    var thermal = "nominal"
    var onChange: (() -> Void)?
    var canStart: Bool { !asleep && !lowPower && thermal != "serious" && thermal != "critical" }
}

final class FakeRunner: JobRunner {
    var spawns: [String] = []
    var active: [(String, (JobOutcome) -> Void)] = []
    var maxConcurrent = 0
    func runJob(plugin: String, job: String, completion: @escaping (JobOutcome) -> Void) {
        spawns.append("\(plugin)/\(job)")
        active.append(("\(plugin)/\(job)", completion))
        maxConcurrent = max(maxConcurrent, active.count)
    }
    func complete(_ outcome: JobOutcome = .ok) {
        let (_, c) = active.removeFirst()
        c(outcome)
    }
}

final class Versions { var map: [String: String] = [:] }
final class Lines { var lines: [String] = [] }

final class FakeState: JobStateStore {
    var recs: [String: JobRecord] = [:]
    func load(plugin: String, job: String) -> JobRecord? { recs["\(plugin)/\(job)"] }
    func save(plugin: String, job: String, _ record: JobRecord) { recs["\(plugin)/\(job)"] = record }
}

func spec(_ id: String, every: TimeInterval = 100) -> JobSpec { JobSpec(id: id, every: every, argv: ["job", id], timeout: 10) }

struct Rig {
    let runner = FakeRunner(), state = FakeState(), cond = FakeConditions(), clock = FakeClock()
    var queue: JobQueue
    let versions = Versions()
    let logs = Lines()
    init(_ jobs: [(String, JobSpec)], backup: JobQueue.Backup? = nil) {
        let r = runner, s = state, c = cond, k = clock, v = versions, l = logs
        queue = JobQueue(runner: r, jobs: { jobs.map { (plugin: $0.0, spec: $0.1) } }, state: s, conditions: c, clock: k, backup: backup,
                         version: { v.map[$0] }, log: { l.lines.append($0) })
    }
    /// A second queue on the same state store, as after an app restart.
    func restarted(_ jobs: [(String, JobSpec)]) -> (queue: JobQueue, runner: FakeRunner) {
        let r2 = FakeRunner(), v = versions
        return (JobQueue(runner: r2, jobs: { jobs.map { (plugin: $0.0, spec: $0.1) } }, state: state, conditions: cond, clock: clock,
                         version: { v.map[$0] }, log: { _ in }), r2)
    }
    func finish(_ o: JobOutcome = .ok) { runner.complete(o); _ = queue.snapshot }   // snapshot syncs the queue behind the completion
    func setLast(_ k: String, ago: TimeInterval) {
        let p = k.split(separator: "/").map(String.init)
        state.save(plugin: p[0], job: p[1], JobRecord(lastRun: Date(timeIntervalSince1970: Double(clock.nowMs) / 1000 - ago), lastOutcome: .ok, crashes: 0, parked: false, version: nil))
    }
}

func waitIdle(_ q: JobQueue) {
    for _ in 0..<500 { let s = q.snapshot; if s.running == nil && s.waiting.isEmpty { return }; usleep(10_000) }
}

// 29 one at a time across two plugins
do {
    let r = Rig([("a", spec("x")), ("a", spec("y")), ("b", spec("z"))])
    r.queue.tickSync()
    check("29 one job running, others wait", r.runner.spawns == ["a/x"] && r.queue.snapshot.waiting == ["a/y", "b/z"], "\(r.runner.spawns) \(r.queue.snapshot)")
    r.finish(); r.queue.tickSync()
    check("29 next starts only after the first finishes", r.runner.spawns == ["a/x", "a/y"])
    r.finish()
    check("29 third", r.runner.spawns == ["a/x", "a/y", "b/z"])
    r.finish()
    check("29 strict serialisation, never two at once", r.runner.maxConcurrent == 1 && r.queue.snapshot == JobQueue.Snapshot(running: nil, waiting: []))
}

// 30-32 conditions
do {
    let r = Rig([("a", spec("x"))])
    r.cond.asleep = true; r.queue.tickSync()
    check("30 no start while asleep", r.runner.spawns.isEmpty)
    r.cond.asleep = false; r.cond.lowPower = true; r.queue.tickSync()
    check("31 no start in Low Power", r.runner.spawns.isEmpty)
    r.cond.lowPower = false; r.cond.thermal = "serious"; r.queue.tickSync()
    check("32 no start at serious thermal", r.runner.spawns.isEmpty)
    r.cond.thermal = "critical"; r.queue.tickSync()
    check("32 no start at critical thermal", r.runner.spawns.isEmpty)
    r.cond.thermal = "fair"; r.queue.tickSync()
    check("32 fair thermal is allowed", r.runner.spawns == ["a/x"])
}
do {
    let r = Rig([("a", spec("x")), ("a", spec("y"))])
    r.queue.tickSync()
    r.cond.asleep = true
    r.finish()
    check("32 running job finishes when conditions turn bad; nothing new starts", r.runner.spawns == ["a/x"] && r.state.recs["a/x"]?.lastOutcome == .ok)
    r.queue.start(); r.cond.asleep = false; r.cond.onChange?(); _ = r.queue.snapshot
    check("32 onChange resumes the queue", r.runner.spawns == ["a/x", "a/y"], "\(r.runner.spawns)")
}

// 33 overdue jobs run once each after conditions clear
do {
    let r = Rig([("a", spec("x", every: 10)), ("b", spec("y", every: 10))])
    r.setLast("a/x", ago: 100); r.setLast("b/y", ago: 5000)
    r.cond.asleep = true; r.queue.tickSync(); r.queue.tickSync()
    r.cond.asleep = false; r.queue.tickSync()
    r.finish(); r.finish(); r.queue.tickSync(); r.queue.tickSync()
    check("33 each overdue job runs exactly once (10x and 500x overdue)", r.runner.spawns.sorted() == ["a/x", "b/y"], "\(r.runner.spawns)")
}

// 34 oldest due first
do {
    let r = Rig([("a", spec("new", every: 10)), ("a", spec("old", every: 10)), ("a", spec("mid", every: 10))])
    r.setLast("a/new", ago: 20); r.setLast("a/old", ago: 900); r.setLast("a/mid", ago: 200)
    r.queue.tickSync()
    check("34 oldest due first", r.runner.spawns == ["a/old"] && r.queue.snapshot.waiting == ["a/mid", "a/new"], "\(r.runner.spawns) \(r.queue.snapshot)")
}

// 35 never queued twice
do {
    let r = Rig([("a", spec("x")), ("a", spec("y"))])
    r.cond.asleep = true
    for _ in 0..<5 { r.queue.tickSync() }
    check("35 queued once however many ticks", r.queue.snapshot.waiting == ["a/x", "a/y"])
    r.cond.asleep = false; r.queue.tickSync()
    check("35 running job is not queued again", r.queue.snapshot == JobQueue.Snapshot(running: "a/x", waiting: ["a/y"]))
}

// 36 completion saves the record
do {
    let r = Rig([("a", spec("x", every: 1))])
    r.queue.tickSync()
    let startS = Double(r.clock.nowMs) / 1000
    r.clock.advance(30)
    r.finish(.ok)
    var rec = r.state.recs["a/x"]
    check("36 lastRun is the start time, outcome ok, crashes 0", rec?.lastRun == Date(timeIntervalSince1970: startS) && rec?.lastOutcome == .ok && rec?.crashes == 0, "\(String(describing: rec))")
    r.clock.advance(5); r.queue.tickSync(); r.finish(.crashed)
    rec = r.state.recs["a/x"]
    check("36 crashed increments crashes", rec?.lastOutcome == .crashed && rec?.crashes == 1)
    r.clock.advance(5); r.queue.tickSync(); r.finish(.timedOut)
    rec = r.state.recs["a/x"]
    check("36 timedOut increments crashes", rec?.lastOutcome == .timedOut && rec?.crashes == 2)
    r.clock.advance(5); r.queue.tickSync(); r.finish(.failed)
    rec = r.state.recs["a/x"]
    check("36 failed does not increment crashes", rec?.lastOutcome == .failed && rec?.crashes == 2)
}

// 37 built-in backup
do {
    var lastBackup: Date? = nil
    var runs: [String] = []
    let clockRef = FakeClock()
    let state = FakeState(), cond = FakeConditions(), runner = FakeRunner()
    let backup = JobQueue.Backup(
        due: { now in lastBackup.map { now.timeIntervalSince($0) >= 7 * 86_400 } ?? true },
        run: { runs.append("backup"); lastBackup = Date(timeIntervalSince1970: Double(clockRef.nowMs) / 1000); return .ok })
    let q = JobQueue(runner: runner, jobs: { [] }, state: state, conditions: cond, clock: clockRef, backup: backup)
    cond.lowPower = true; q.tickSync()
    check("37 backup does not start in Low Power", runs.isEmpty && q.snapshot.waiting == ["jeb/backup"])
    cond.lowPower = false; q.tickSync(); waitIdle(q)
    check("37 backup due when none exists, runs once through the queue", runs == ["backup"] && q.snapshot == JobQueue.Snapshot(running: nil, waiting: []))
    q.tickSync(); clockRef.advance(6 * 86_400); q.tickSync(); waitIdle(q)
    check("37 not due again before 7 days", runs.count == 1)
    clockRef.advance(86_400 + 1); q.tickSync(); waitIdle(q)
    check("37 due again after 7 days", runs.count == 2)
    // same concurrency: backup waits behind a running plugin job
    let r = Rig([("a", spec("x"))], backup: JobQueue.Backup(due: { _ in true }, run: { runs.append("b2"); return .ok }))
    r.queue.tickSync()
    check("37 backup waits behind a running job", runs.count == 2 && r.queue.snapshot == JobQueue.Snapshot(running: "a/x", waiting: ["jeb/backup"]))
    r.finish()
    r.queue.tickSync(); waitIdle(r.queue)
    check("37 backup runs after the job finishes", runs.count == 3 && runs.last == "b2", "\(runs)")
}

// 37b a long backup does not block the queue's callers
do {
    let gate = DispatchSemaphore(value: 0)
    let started = DispatchSemaphore(value: 0)
    let r = Rig([("a", spec("x"))], backup: JobQueue.Backup(due: { _ in true }, run: { started.signal(); gate.wait(); return .ok }))
    r.state.save(plugin: "a", job: "x", JobRecord(lastRun: Date(timeIntervalSince1970: Double(r.clock.nowMs) / 1000), lastOutcome: .ok, crashes: 0, parked: false, version: nil))
    let t0 = Date()
    r.queue.tickSync()
    _ = started.wait(timeout: .now() + 5)
    r.queue.tickSync()
    let s = r.queue.snapshot
    check("37b tick and snapshot return promptly while a backup runs", Date().timeIntervalSince(t0) < 2)
    check("37b the backup is the running job and nothing else starts", s.running == "jeb/backup" && r.runner.spawns.isEmpty, "\(s)")
    gate.signal(); waitIdle(r.queue)
    check("37b backup completes and frees the slot", r.queue.snapshot.running == nil)
}

// 38 waiting cap
do {
    let jobs = (0..<10).map { ("p", spec(String(format: "j%02d", $0), every: 1000)) }
    let r = Rig(jobs)
    r.queue.tickSync()
    var s = r.queue.snapshot
    check("38 cap: one running, 8 waiting, 1 left due", s.running == "p/j00" && s.waiting.count == 8, "\(s)")
    var seen = Set(r.runner.spawns)
    for _ in 0..<12 where !r.runner.active.isEmpty {
        r.clock.advance(1)
        r.finish()
        r.queue.tickSync()
        s = r.queue.snapshot
        check("38 waiting never exceeds 8", s.waiting.count <= 8)
        r.runner.spawns.forEach { seen.insert($0) }
    }
    check("38 none dropped: all 10 ran once", r.runner.spawns.count == 10 && Set(r.runner.spawns).count == 10, "\(r.runner.spawns)")
}

// start/stop and the periodic timer
do {
    let r = Rig([("a", spec("x"))])
    r.queue.start()
    check("start ticks immediately and arms a 60s timer", r.runner.spawns == ["a/x"] && r.clock.pending.count == 1 && r.clock.pending[0].ms == 60_000)
    r.finish(); r.clock.advance(200)
    let t = r.clock.pending.removeFirst(); t.fire(); _ = r.queue.snapshot
    check("timer fire runs the due job and re-arms", r.runner.spawns.count == 2 && r.clock.pending.count == 1)
    r.queue.stop()
    r.finish(); r.clock.advance(200)
    r.queue.tickSync()
    check("stop: nothing new starts", r.runner.spawns.count == 2)
}

// 39 three crashes or timeouts in a row park every job of that plugin, and only that plugin
do {
    let jobs = [("a", spec("x", every: 1)), ("a", spec("y", every: 100_000)), ("b", spec("z", every: 500))]
    let r = Rig(jobs)
    r.versions.map = ["a": "1.0.0", "b": "1.0.0"]
    r.setLast("a/y", ago: 0); r.setLast("b/z", ago: 0)      // only a/x is due at first
    r.queue.tickSync()
    check("39 a/x runs", r.runner.spawns == ["a/x"])
    r.finish(.crashed)
    r.clock.advance(5); r.queue.tickSync(); r.finish(.timedOut)
    check("39 two in a row do not park", r.state.recs["a/x"]?.parked == false && r.state.recs["a/y"]?.parked == false)
    r.clock.advance(5); r.queue.tickSync(); r.finish(.crashed)
    waitIdle(r.queue)
    check("39 the third parks every job of the plugin", r.state.recs["a/x"]?.parked == true && r.state.recs["a/y"]?.parked == true && r.state.recs["b/z"]?.parked != true, "\(r.state.recs)")
    check("39 parking stores the version", r.state.recs["a/y"]?.version == "1.0.0" && r.state.recs["a/x"]?.crashes == 3)
    check("39 one log line, ids only", r.logs.lines == ["a parked after 3 failures in a row"], "\(r.logs.lines)")
    let before = r.runner.spawns.count
    r.clock.advance(600); r.queue.tickSync(); waitIdle(r.queue)
    check("39 another plugin's job keeps running, the parked ones do not", Array(r.runner.spawns.dropFirst(before)) == ["b/z"], "\(r.runner.spawns)")
    r.finish(.ok)
    r.clock.advance(100); r.queue.tickSync(); waitIdle(r.queue)
    check("39 the parked jobs are still skipped", !r.runner.spawns.dropFirst(before).contains { $0.hasPrefix("a/") })
}

// 39b leaked parks every job of the plugin at once
do {
    let r = Rig([("a", spec("x", every: 1)), ("a", spec("y")), ("b", spec("z"))])
    r.setLast("a/y", ago: 0); r.setLast("b/z", ago: 0)
    r.queue.tickSync()
    check("39b a/x runs", r.runner.spawns == ["a/x"])
    r.finish(.leaked)
    waitIdle(r.queue)
    check("39b one leak parks every job of the plugin, not another plugin's", r.state.recs["a/x"]?.parked == true && r.state.recs["a/y"]?.parked == true && r.state.recs["b/z"]?.parked != true, "\(r.state.recs)")
    check("39b it does not count as a crash", r.state.recs["a/x"]?.crashes == 0 && r.state.recs["a/x"]?.lastOutcome == .leaked, "\(String(describing: r.state.recs["a/x"]))")
    check("39b the log line", r.logs.lines == ["a parked: it printed a secret-shaped line"], "\(r.logs.lines)")
    let before = r.runner.spawns.count
    r.clock.advance(1000); r.queue.tickSync(); waitIdle(r.queue)
    check("39b parked jobs do not run, the other plugin's does", Array(r.runner.spawns.dropFirst(before)) == ["b/z"], "\(r.runner.spawns)")
}

// 39c parkPlugin parks every job of that plugin only; unparkPlugin clears parked and crashes
do {
    let r = Rig([("a", spec("x", every: 1)), ("a", spec("y")), ("b", spec("z", every: 1))])
    r.versions.map = ["a": "1", "b": "1"]
    r.state.save(plugin: "a", job: "x", JobRecord(lastRun: nil, lastOutcome: .crashed, crashes: 2, parked: false, version: "1"))
    r.queue.parkPlugin("a")
    check("39c parkPlugin parks every job of the plugin with its version", r.state.recs["a/x"]?.parked == true && r.state.recs["a/y"]?.parked == true && r.state.recs["a/y"]?.version == "1", "\(r.state.recs)")
    check("39c not another plugin's", r.state.recs["b/z"] == nil, "\(r.state.recs)")
    check("39c the log line", r.logs.lines == ["a parked: it printed a secret-shaped line"], "\(r.logs.lines)")
    r.queue.tickSync()
    check("39c only the other plugin's job runs", r.runner.spawns == ["b/z"], "\(r.runner.spawns)")
    r.queue.unparkPlugin("a")
    check("39c unparkPlugin clears parked and crashes", r.state.recs["a/x"]?.parked == false && r.state.recs["a/x"]?.crashes == 0 && r.state.recs["a/y"]?.parked == false, "\(r.state.recs)")
    check("39c unparkPlugin leaves the other plugin alone", r.state.recs["b/z"] == nil, "\(r.state.recs)")
}

// 40 ok resets the count; failed neither counts nor resets
do {
    let r = Rig([("a", spec("x", every: 1)), ("a", spec("y", every: 100_000))])
    r.setLast("a/y", ago: 0)
    func run(_ o: JobOutcome) { r.clock.advance(5); r.queue.tickSync(); r.finish(o); waitIdle(r.queue) }
    for o: JobOutcome in [.crashed, .crashed, .ok, .crashed, .crashed] { run(o) }
    check("40 crash, crash, ok, crash, crash is not parked", r.state.recs["a/x"]?.parked == false && r.state.recs["a/x"]?.crashes == 2, "\(String(describing: r.state.recs["a/x"]))")
    run(.failed)
    check("40 failed neither counts nor resets", r.state.recs["a/x"]?.crashes == 2 && r.state.recs["a/x"]?.parked == false)
    run(.skipped)
    check("40 skipped leaves the count", r.state.recs["a/x"]?.crashes == 2)
    run(.timedOut)
    check("40 the next one after the failed parks", r.state.recs["a/x"]?.parked == true && r.state.recs["a/y"]?.parked == true)
}

// 41 parking survives a restart; a version change unparks
do {
    let jobs = [("a", spec("x", every: 1)), ("a", spec("y", every: 100_000))]
    let r = Rig(jobs)
    r.versions.map = ["a": "1.0.0"]
    r.setLast("a/y", ago: 0)
    for _ in 0..<3 { r.clock.advance(5); r.queue.tickSync(); r.finish(.crashed) }
    waitIdle(r.queue)
    let (q2, runner2) = r.restarted(jobs)
    r.clock.advance(100); q2.tickSync(); waitIdle(q2)
    check("41 a new queue on the same store stays parked", runner2.spawns.isEmpty && r.state.recs["a/x"]?.parked == true)
    r.versions.map = ["a": "1.0.1"]
    q2.tickSync()
    check("41 a new version unparks and runs", runner2.spawns.contains("a/x") && r.state.recs["a/y"]?.parked == false && r.state.recs["a/y"]?.crashes == 0, "\(runner2.spawns) \(r.state.recs)")
    check("41 the record carries the new version", r.state.recs["a/y"]?.version == "1.0.1")
    runner2.complete(.crashed); _ = q2.snapshot
    check("41 and the count starts again from zero", r.state.recs["a/x"]?.crashes == 1 && r.state.recs["a/x"]?.parked == false, "\(String(describing: r.state.recs["a/x"]))")
}

print(failed == 0 ? "job-queue: all ok" : "job-queue: \(failed) failed")
exit(failed == 0 ? 0 : 1)
