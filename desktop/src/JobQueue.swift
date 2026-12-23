// The Jeb job queue (docs/design/connectors.md, 3.14): one worker, one job at a time across every plugin and the
// built-in backup. Oldest due first; a job is in the queue at most once; at most `waitingCap` jobs wait, and a due job
// that does not fit stays due and is considered again at the next tick. Missed runs are never replayed (a job overdue by
// many intervals runs once, because completion stamps lastRun with the start time). Nothing starts while `conditions`
// says no; a running job is left to finish. Foundation only; time comes from the injected HostClock.
//
// Threading: all state lives on one private serial queue. Public methods hop onto it with `sync`; do not call them from
// a JobRunner completion (that completion may run anywhere and is re-dispatched here).

import Foundation

protocol JobConditions: AnyObject {
    /// True when a job or backup may start now. A running job is never interrupted by this turning false.
    var canStart: Bool { get }
    /// Called (on an arbitrary thread) whenever the answer may have changed.
    var onChange: (() -> Void)? { get set }
}

final class JobQueue {
    static let waitingCap = 8
    static let tickMs: Int64 = 60_000
    static let backupRetryMs: Int64 = 3_600_000
    /// Crashes or timeouts in a row that park every job of a plugin.
    static let parkAfter = 3

    /// The built-in backup: plugin "jeb", job "backup", run in-process.
    struct Backup {
        let due: (Date) -> Bool
        let run: () -> JobOutcome
    }

    struct Snapshot: Equatable {
        var running: String?
        var waiting: [String]
    }

    static let builtInPlugin = "jeb"
    static let backupJob = "backup"

    private let q = DispatchQueue(label: "jeb.job-queue")
    private let runner: JobRunner
    private let jobs: () -> [(plugin: String, spec: JobSpec)]
    private let state: JobStateStore
    private let conditions: JobConditions
    private let clock: HostClock
    private let backup: Backup?
    private let version: (String) -> String?
    private let log: (String) -> Void

    private var waiting: [String] = []          // keys "plugin/job", head runs next
    private var running: String?
    private var stopped = false
    private var timer: HostTimer?
    private var lastBackupAttemptMs: Int64?

    init(runner: JobRunner, jobs: @escaping () -> [(plugin: String, spec: JobSpec)], state: JobStateStore,
         conditions: JobConditions, clock: HostClock, backup: Backup? = nil,
         version: @escaping (String) -> String? = { _ in nil }, log: @escaping (String) -> Void = { _ in }) {
        self.runner = runner
        self.jobs = jobs
        self.state = state
        self.conditions = conditions
        self.clock = clock
        self.backup = backup
        self.version = version
        self.log = log
    }

    func start() {
        q.sync {
            stopped = false
            guard timer == nil else { return }
            conditions.onChange = { [weak self] in self?.tick() }
            arm()
            evaluate()
        }
    }

    func stop() {
        q.sync {
            stopped = true
            timer?.cancel()
            timer = nil
            conditions.onChange = nil
            waiting.removeAll()
        }
    }

    /// Async: callers include system notifications on the main thread, which must never wait behind q (it can be blocked on the world store).
    func tick() { q.async { [weak self] in self?.evaluate() } }

    /// Synchronous tick, for tests that read state straight after it.
    func tickSync() { q.sync { evaluate() } }

    /// Parks every job of a plugin (it printed a secret-shaped line): waiting entries dropped, version saved, until the version changes.
    /// Call it off the main thread and off the host queue; it waits for q.
    func parkPlugin(_ id: String) {
        q.sync {
            if parkOthers(plugin: id, except: nil) { log("\(id) parked: it printed a secret-shaped line") }
        }
    }

    /// Clears parked and crashes on every job of a plugin (Retry on a leak park). Same threading as parkPlugin.
    func unparkPlugin(_ id: String) {
        q.sync {
            let current = version(id)
            for (p, spec) in jobs() where p == id {
                guard var rec = state.load(plugin: p, job: spec.id) else { continue }
                rec.parked = false
                rec.crashes = 0
                rec.version = current
                state.save(plugin: p, job: spec.id, rec)
            }
        }
    }

    var snapshot: Snapshot { q.sync { Snapshot(running: running, waiting: waiting) } }

    // MARK: Private (on q)

    private func key(_ plugin: String, _ job: String) -> String { plugin + "/" + job }

    private func arm() {
        timer = clock.after(ms: Self.tickMs, on: q) { [weak self] in
            guard let self = self, !self.stopped else { return }
            self.arm()
            self.evaluate()
        }
    }

    private func evaluate() {
        enqueueDue()
        startHead()
        enqueueDue()      // the head left the waiting list, so a due job that did not fit before may fit now
    }

    private func enqueueDue() {
        let nowMs = clock.nowMs
        let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        var due: [(key: String, at: Date, order: Int)] = []
        var order = 0
        for (plugin, spec) in jobs() {
            order += 1
            let k = key(plugin, spec.id)
            if k == running || waiting.contains(k) { continue }
            var rec = state.load(plugin: plugin, job: spec.id)
            if rec?.parked == true {
                // parked until the plugin's version changes
                guard let r = rec, version(plugin) != r.version else { continue }
                var fresh = r
                fresh.parked = false
                fresh.crashes = 0
                fresh.version = version(plugin)
                state.save(plugin: plugin, job: spec.id, fresh)
                rec = fresh
            }
            if let last = rec?.lastRun {
                let at = last.addingTimeInterval(spec.every)
                if at <= now { due.append((k, at, order)) }
            } else {
                due.append((k, Date(timeIntervalSince1970: 0), order))
            }
        }
        if let b = backup {
            let k = key(Self.builtInPlugin, Self.backupJob)
            let recent = lastBackupAttemptMs.map { nowMs - $0 < Self.backupRetryMs } ?? false
            if k != running, !waiting.contains(k), !recent, b.due(now) {
                due.append((k, Date(timeIntervalSince1970: 0), Int.max))
            }
        }
        due.sort { ($0.at, $0.order) < ($1.at, $1.order) }
        for d in due where waiting.count < Self.waitingCap { waiting.append(d.key) }
    }

    private func startHead() {
        guard !stopped, running == nil, conditions.canStart, !waiting.isEmpty else { return }
        let k = waiting.removeFirst()
        running = k
        let startMs = clock.nowMs
        let parts = k.split(separator: "/", maxSplits: 1).map(String.init)
        let plugin = parts[0], job = parts[1]
        if plugin == Self.builtInPlugin, job == Self.backupJob, let b = backup {
            lastBackupAttemptMs = startMs
            // Off the queue: a backup takes seconds and snapshot (q.sync) may be called from the main thread, and tick() is async for the same reason. It still holds the one running slot.
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let outcome = b.run()
                self?.q.async { self?.finish(plugin: plugin, job: job, startMs: startMs, outcome: outcome, record: false) }
            }
            return
        }
        runner.runJob(plugin: plugin, job: job) { [weak self] outcome in
            self?.q.async { self?.finish(plugin: plugin, job: job, startMs: startMs, outcome: outcome, record: true) }
        }
    }

    /// Parks every job of `plugin` but `except`, and drops its waiting entries. On q.
    /// True when a job was parked that was not already.
    @discardableResult
    private func parkOthers(plugin: String, except: String?) -> Bool {
        var changed = false
        let current = version(plugin)
        for (p, spec) in jobs() where p == plugin && spec.id != except {
            var other = state.load(plugin: p, job: spec.id) ?? JobRecord(lastRun: nil, lastOutcome: nil, crashes: 0, parked: false, version: current)
            if !other.parked { changed = true }
            other.parked = true
            other.version = current
            state.save(plugin: p, job: spec.id, other)
        }
        waiting.removeAll { $0.hasPrefix(plugin + "/") }
        return changed
    }

    private func finish(plugin: String, job: String, startMs: Int64, outcome: JobOutcome, record: Bool) {
        if record {
            let current = version(plugin)
            var rec = state.load(plugin: plugin, job: job) ?? JobRecord(lastRun: nil, lastOutcome: nil, crashes: 0, parked: false, version: current)
            rec.lastRun = Date(timeIntervalSince1970: Double(startMs) / 1000)
            rec.lastOutcome = outcome
            rec.version = current
            switch outcome {
            case .crashed, .timedOut: rec.crashes += 1
            case .ok: rec.crashes = 0
            case .failed, .skipped, .leaked: break
            }
            if outcome == .leaked || rec.crashes >= Self.parkAfter {
                parkOthers(plugin: plugin, except: job)
                if !rec.parked {
                    log(outcome == .leaked ? "\(plugin) parked: it printed a secret-shaped line" : "\(plugin) parked after \(Self.parkAfter) failures in a row")
                }
                rec.parked = true
            }
            state.save(plugin: plugin, job: job, rec)
        }
        running = nil
        if !stopped { evaluate() }
    }
}
