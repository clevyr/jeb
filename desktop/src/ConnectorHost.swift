// The connector host (docs/design/connectors.md, 3.2 and section 5, chunk 2): finds the plugins the user turned
// on, runs each as a child process, speaks the wire to it, and keeps it healthy. Everything a plugin sends goes
// through Sanitize.accept; only the typed result is kept (a ConnectorSnapshot of enums and counts).
//
// Boundary (intentional): this file is Foundation only. It does NOT use main.swift's `env`, Heartbeat.swift's
// `jebHome` or `writePrivate`, or any other app global, so the host test compiles it with just ConnectorWire.swift
// and Sanitize.swift. The private-file helper below is the host's own. Nothing runs in `init`: no file is read,
// no directory made, no process or thread started until `rescan()` finds an `enabled` marker.
//
// Threading: every piece of state lives on one private serial queue. The public methods hop onto it with
// `sync`, so they must not be called from `onPublish`, `log` or a `then` callback (those already run on it).
// Time comes only from the injected HostClock, so a test drives every timeout with a fake one.
//
// Layout of a plugin's files (all under `home`): plugins/<id>/{enabled, grants.json, status.json, plugin.log,
// plugin.log.1, data/}. The host only reads `enabled` and `grants.json`; it writes the rest, all 0600 (data/ 0700).

import Foundation

// MARK: - Clock

protocol HostTimer: AnyObject { func cancel() }

protocol HostClock: AnyObject {
    var nowMs: Int64 { get }
    /// Runs `fire` once on `queue`, no sooner than `ms` from now, unless cancelled first.
    func after(ms: Int64, on queue: DispatchQueue, _ fire: @escaping () -> Void) -> HostTimer
}

final class SystemClock: HostClock {
    private final class Timer: HostTimer {
        var source: DispatchSourceTimer?
        var live = true
        func cancel() {
            live = false
            source?.cancel()
            source = nil
        }
    }

    init() {}

    var nowMs: Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

    func after(ms: Int64, on queue: DispatchQueue, _ fire: @escaping () -> Void) -> HostTimer {
        let t = Timer()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + .milliseconds(Int(max(0, min(ms, 86_400_000)))))
        source.setEventHandler { [weak t] in
            guard let t = t, t.live else { return }
            t.live = false
            t.source?.cancel()
            t.source = nil
            fire()
        }
        t.source = source
        source.resume()
        return t
    }
}

// MARK: - Manifest

enum ManifestProblem: String, Error {
    case unreadable
    case badJson = "bad_json"
    case manifestVersion = "manifest_version"
    case kind, id, name, exec
    case protocolRange = "protocol"
    case limits
}

/// plugins/<name>/plugin.json (3.3), checked as far as the host needs. `network`, `secrets` and `reaches` are
/// declarations for `jebctl` to show; the host ignores them.
struct PluginManifest: Equatable {
    let id: String
    let name: String
    let version: String
    let dir: String
    /// The manifest directory joined with `exec.path` (lexically clean; the spawn also resolves symlinks).
    let executable: String
    let serve: [String]
    let setup: [String]
    let forget: [String]
    let emits: [String]
    let accepts: [String]
    let protocolMin: Int
    let protocolMax: Int
    let eventsPerMinute: Int
    let maxLineBytes: Int

    static func parse(_ data: Data, dir: String) -> Result<PluginManifest, ManifestProblem> {
        func bad(_ p: ManifestProblem) -> Result<PluginManifest, ManifestProblem> { .failure(p) }
        if data.isEmpty { return bad(.unreadable) }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return bad(.badJson) }
        guard let mv = obj["manifestVersion"] as? Int, mv == 1 else { return bad(.manifestVersion) }
        guard let kind = obj["kind"] as? String, kind == "connector" else { return bad(.kind) }
        guard let id = obj["id"] as? String, (1...64).contains(id.utf8.count), let first = id.utf8.first, isLowerAlnum(first),
              id.utf8.allSatisfy({ isLowerAlnum($0) || $0 == 0x2E || $0 == 0x2D }) else { return bad(.id) }
        guard let name = obj["name"] as? String, (1...32).contains(name.utf8.count), name.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else { return bad(.name) }
        guard let exec = obj["exec"] as? [String: Any], let path = exec["path"] as? String, let relative = cleanRelative(path),
              let serve = exec["serve"] as? [String], serve.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else { return bad(.exec) }
        let setup = exec["setup"] as? [String] ?? [], forget = exec["forget"] as? [String] ?? []
        guard let proto = obj["protocol"] as? [String: Any], let lo = proto["min"] as? Int, let hi = proto["max"] as? Int, 1 <= lo, lo <= hi, hi <= 255 else { return bad(.protocolRange) }
        var perMinute = ConnectorWire.eventsPerMinute, maxLine = ConnectorWire.maxLineBytes
        if let raw = obj["limits"] {
            guard let l = raw as? [String: Any], let e = l["eventsPerMinute"] as? Int, let m = l["maxLineBytes"] as? Int,
                  (1...ConnectorWire.eventsPerMinute).contains(e), (1...ConnectorWire.maxLineBytes).contains(m) else { return bad(.limits) }
            perMinute = e
            maxLine = m
        }
        guard let emits = (obj["emits"] ?? []) as? [String], let accepts = (obj["accepts"] ?? []) as? [String] else { return bad(.badJson) }
        let version = obj["version"] as? String ?? "0.0.0"
        return .success(PluginManifest(id: id, name: name, version: version, dir: dir, executable: dir + "/" + relative, serve: serve, setup: setup, forget: forget,
                                       emits: emits, accepts: accepts, protocolMin: lo, protocolMax: hi, eventsPerMinute: perMinute, maxLineBytes: maxLine))
    }

    private static func isLowerAlnum(_ c: UInt8) -> Bool { (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) }

    /// A relative path with no `..`, no absolute start and no NUL, with "." parts dropped; nil otherwise.
    private static func cleanRelative(_ p: String) -> String? {
        guard !p.isEmpty, p.utf8.count <= 255, !p.hasPrefix("/"), !p.utf8.contains(0) else { return nil }
        let parts = p.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }
}

/// grants.json, written by jebctl: {"v":1,"emits":[..],"accepts":[..]}. Anything else is nil.
enum GrantFile {
    static func parse(_ data: Data) -> (emits: [String], accepts: [String])? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], obj.count == 3, obj["v"] as? Int == 1,
              let e = obj["emits"] as? [String], let a = obj["accepts"] as? [String],
              e.count <= 16, a.count <= 16, (e + a).allSatisfy({ $0.utf8.count <= 64 }) else { return nil }
        return (e, a)
    }
}

// MARK: - Line splitter

/// Cuts a plugin's stdout into lines. A line of up to `cap + 1` bytes is forwarded (Sanitize judges the size; the one
/// spare byte is for a CR); a longer one gives one `.oversize` and the rest of it is discarded up to the newline. The
/// token screen (3.8, check 0) runs over every byte, forwarded or discarded, with a 4-byte carry across chunks, and
/// after `.tokenShape` the splitter returns nothing more.
struct LineSplitter {
    enum Item: Equatable { case line(Data), oversize, tokenShape }

    let cap: Int
    private var buffer: [UInt8] = []
    private var discarding = false
    private var dead = false
    private var c0: UInt8 = 0, c1: UInt8 = 0, c2: UInt8 = 0, c3: UInt8 = 0   // the 4 bytes before the current one

    init(cap: Int) { self.cap = cap }

    mutating func feed(_ chunk: Data) -> [Item] {
        if dead { return [] }
        var items: [Item] = []
        for b in chunk {
            if b == 0x2D, c0 == 0x78 {   // x ... -
                let xox = c1 == 0x6F && c2 == 0x78 && c3 >= 0x61 && c3 <= 0x7A
                let xapp = c1 == 0x61 && c2 == 0x70 && c3 == 0x70
                if xox || xapp {
                    dead = true
                    buffer = []
                    items.append(.tokenShape)
                    return items
                }
            }
            c0 = c1; c1 = c2; c2 = c3; c3 = b
            if b == 0x0A {
                if discarding { discarding = false } else { items.append(.line(Data(buffer))) }
                buffer.removeAll(keepingCapacity: true)
            } else if !discarding {
                if buffer.count >= cap + 1 {
                    items.append(.oversize)
                    discarding = true
                    buffer = []
                } else {
                    buffer.append(b)
                }
            }
        }
        return items
    }
}

// MARK: - Restart policy and refusal guard

/// When to start a plugin again after it exited abnormally (a host-triggered restart counts as one). Backoff 2, 4, 8 s and
/// so on to 900 s; a run of 15 minutes or more starts it over; 5 abnormal exits within 15 minutes park the plugin.
struct RestartPolicy {
    enum Decision: Equatable { case restart(afterMs: Int64), park }
    static let baseMs: Int64 = 2000
    static let capMs: Int64 = 900_000
    static let windowMs: Int64 = 900_000
    static let longRunMs: Int64 = 900_000
    static let parkAt = 5

    private var streak = 0
    private var exits: [Int64] = []

    init() {}

    mutating func exited(atMs: Int64, ranMs: Int64) -> Decision {
        if ranMs >= Self.longRunMs { streak = 0 }
        exits.removeAll { atMs - $0 >= Self.windowMs }
        exits.append(atMs)
        if exits.count >= Self.parkAt { return .park }
        streak += 1
        return .restart(afterMs: min(Self.capMs, Self.baseMs << Int64(min(streak - 1, 20))))
    }
}

/// What the host does about a plugin that keeps sending lines Sanitize refuses (3.2). One per spawn.
struct RefusalGuard {
    enum Action: Equatable { case none, restart(HostError), park(HostError) }
    static let replyPerMinute = 30, replyBurst = 10
    static let refusalLimit = 100
    static let refusalWindowMs: Int64 = 60_000
    static let regressionLimit = 20
    static let oversizeLimit = 3

    private var replies: RateBucket
    private var refusals: [Int64] = []
    private var regressions = 0
    private var oversizes = 0

    init(nowMs: Int64) { replies = RateBucket.full(burst: Self.replyBurst, atMs: nowMs) }

    /// `reply` is whether the host may write the refusal back (the reply bucket has room and no action is taken).
    mutating func refused(_ r: Reject, atMs: Int64) -> (reply: Bool, action: Action) {
        refusals.removeAll { atMs - $0 >= Self.refusalWindowMs }
        refusals.append(atMs)
        var action = Action.none
        if r.parks {
            action = .park(.tokenShape)
        } else if case .dropped(let reason, _) = r {
            regressions = reason == .seqRegressed ? regressions + 1 : 0
            if reason == .oversize { oversizes += 1 }
            if regressions >= Self.regressionLimit { action = .park(.seqRegressed) }
            else if oversizes >= Self.oversizeLimit { action = .restart(.oversize) }
        } else {
            regressions = 0
        }
        if action == .none, refusals.count >= Self.refusalLimit { action = .restart(.refused) }
        guard action == .none else { return (false, action) }
        let refilled = replies.refilled(nowMs: atMs, perMinute: Self.replyPerMinute, burst: Self.replyBurst)
        if refilled.units >= RateBucket.tokenUnits {
            replies = refilled
            replies.units -= RateBucket.tokenUnits
            return (true, .none)
        }
        replies = refilled
        return (false, .none)
    }

    /// A line was accepted: the regressions in a row start again.
    mutating func accepted() { regressions = 0 }
}

// MARK: - Negotiation and log redaction

enum Negotiation {
    /// The host's check of the plugin's answer to `initialize` (3.2): the protocol it chose must be inside the manifest's
    /// range and the host's own supported set. A refusal (-32010) or anything else is `incompatible`.
    static func check(_ r: RpcReply, manifest: PluginManifest) -> Result<Int, HostError> {
        guard case .initialize(let p, _, _, _) = r, (manifest.protocolMin...manifest.protocolMax).contains(p),
              ConnectorWire.supportedProtocols.contains(p) else { return .failure(.incompatible) }
        return .success(p)
    }
}

enum LogRedact {
    /// Every run that starts `xox<a-z>-` or `xapp-` and goes on through letters, digits and "-" becomes `[token]`.
    static func line(_ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var i = 0
        while i < b.count {
            if b[i] == 0x78, i + 4 < b.count,
               (b[i + 1] == 0x6F && b[i + 2] == 0x78 && b[i + 3] >= 0x61 && b[i + 3] <= 0x7A && b[i + 4] == 0x2D)
                || (b[i + 1] == 0x61 && b[i + 2] == 0x70 && b[i + 3] == 0x70 && b[i + 4] == 0x2D) {
                var j = i + 5
                while j < b.count, isTokenChar(b[j]) { j += 1 }
                out.append(contentsOf: Array("[token]".utf8))
                i = j
            } else {
                out.append(b[i])
                i += 1
            }
        }
        return out
    }

    static func isTokenChar(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2D
    }
}

// MARK: - State and report

enum HostState: String { case starting, backoff, parked, incompatible, stopping, stopped }

enum HostError: String, Error {
    case crash
    case spawnFailed = "spawn_failed"
    case initTimeout = "init_timeout"
    case pingTimeout = "ping_timeout"
    case oversize, refused
    case seqRegressed = "seq_regressed"
    case tokenShape = "token_shape"
    case stalled, incompatible
    case badManifest = "bad_manifest"
    case noGrants = "no_grants"
}

/// What the host knows about one plugin, as a value: the app's menu and the 1 Hz publish read this.
struct PluginReport: Equatable {
    let id: String
    /// nil while the plugin runs normally (or ended by revocation); `.starting` until the handshake is done.
    let host: HostState?
    let snapshot: ConnectorSnapshot
    let restarts: Int
    let dropped: [RejectReason: Int]
    let lastError: HostError?
    let parkedAtMs: Int64?
    let protocolVersion: Int?
    let version: ConnectorVersion?
    let statusJSON: String

    /// The status.json text (under 1 KiB, fixed key order). `state` is the host's state when it has one, else the plugin's own.
    static func statusJSON(host: HostState?, snapshot: ConnectorSnapshot, restarts: Int, dropped: [RejectReason: Int], lastError: HostError?,
                           parkedAtMs: Int64?, protocolVersion: Int?, version: ConnectorVersion?) -> String {
        let state = host?.rawValue ?? snapshot.state.rawValue
        let drops = RejectReason.allCases.map { "\"\($0.rawValue)\":\(dropped[$0] ?? 0)" }.joined(separator: ",")
        let parked = parkedAtMs.map { String($0 / 1000) } ?? "null"
        let error = lastError.map { "\"\($0.rawValue)\"" } ?? "null"
        let proto = protocolVersion.map(String.init) ?? "null"
        let ver = version.map { "\"\($0.major).\($0.minor).\($0.patch)\"" } ?? "null"
        return "{\"v\":1,\"state\":\"\(state)\",\"restarts\":\(restarts),\"parkedAt\":\(parked),\"dropped\":{\(drops)},\"lastError\":\(error),\"protocol\":\(proto),\"version\":\(ver)}"
    }
}

// MARK: - Files

private enum HostFiles {
    /// tmp + rename, mode 0600. False when the directory is missing or the write fails.
    static func writePrivate(_ path: String, _ data: Data) -> Bool {
        let tmp = path + ".tmp"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return false }
        _ = fchmod(fd, 0o600)
        var ok = true
        data.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count, ok {
                let n = write(fd, buf.baseAddress! + off, buf.count - off)
                if n < 0 { if errno != EINTR { ok = false } } else { off += n }
            }
        }
        close(fd)
        guard ok, rename(tmp, path) == 0 else { unlink(tmp); return false }
        return true
    }

    static func isDir(_ path: String) -> Bool {
        var s = stat()
        return lstat(path, &s) == 0 && (s.st_mode & S_IFMT) == S_IFDIR
    }

    static func isFile(_ path: String) -> Bool {
        var s = stat()
        return lstat(path, &s) == 0 && (s.st_mode & S_IFMT) == S_IFREG
    }

    static func makePipe() -> (read: Int32, write: Int32)? {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return (fds[0], fds[1])
    }

    static func validId(_ id: String) -> Bool {
        guard (1...64).contains(id.utf8.count), let f = id.utf8.first, (f >= 0x61 && f <= 0x7A) || (f >= 0x30 && f <= 0x39) else { return false }
        return id.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E || $0 == 0x2D }
    }
}

/// plugin.log: 0600, rotated once to plugin.log.1 when the next line would pass 256 KiB.
private final class LogSink {
    static let maxBytes = 256 * 1024
    let path: String
    private var fd: Int32 = -1
    private var size = 0

    init(path: String) {
        self.path = path
        openFile()
    }

    private func openFile() {
        fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        _ = fchmod(fd, 0o600)
        var s = stat()
        size = fstat(fd, &s) == 0 ? Int(s.st_size) : 0
    }

    func write(_ bytes: [UInt8]) {
        guard fd >= 0 else { return }
        if size + bytes.count > Self.maxBytes {
            Darwin.close(fd)
            rename(path, path + ".1")
            openFile()
            guard fd >= 0 else { return }
        }
        let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        if n > 0 { size += n }
    }

    func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }
}

// MARK: - The host

final class ConnectorHost {
    /// Reports for every plugin the host knows, on the host queue, at most once a second.
    var onPublish: (([String: PluginReport]) -> Void)?
    /// Ids, enum names and counts only; never a plugin's text.
    var log: ((String) -> Void)?

    private let root: String
    private let home: String
    private let clock: HostClock
    private let hostVersion: String
    private let q = DispatchQueue(label: "com.jeb.connector-host")
    private var slots: [String: Slot] = [:]
    private var quitting = false
    private var lastPublishMs: Int64?
    private var publishTimer: HostTimer?
    private var waiters: [(id: String?, fire: () -> Void)] = []
    private var scratch = [UInt8](repeating: 0, count: 65536)

    private static let outboundCap = 256 * 1024
    private static let stderrLineCap = 4096
    private static let stallMs: Int64 = 5000
    private static let handshakeMs: Int64 = 5000
    private static let pongMs: Int64 = 5000
    private static let stepMs: Int64 = 2000
    private static let exitCapMs: Int64 = 2000

    /// No I/O here; `root` is where plugin folders live, `home` is the Jeb home that holds the markers and per-plugin files.
    init(root: String, home: String, clock: HostClock = SystemClock(), hostVersion: String = "dev") {
        self.root = root
        self.home = home
        self.clock = clock
        self.hostVersion = hostVersion
    }

    // MARK: public

    /// Looks at the markers: starts what is enabled and not running, stops what is no longer enabled. With no
    /// marker it reads one directory (which may not exist) and does nothing else.
    func rescan() { q.sync { rescanLocked() } }

    /// Starts a parked, incompatible, backing-off, failed or stopped plugin again with a fresh restart policy.
    func retry(id: String) {
        q.sync {
            guard !quitting, let slot = slots[id], slot.runner == nil, markerExists(id) else { return }
            switch slot.phase {
            case .parked, .incompatible, .backoff, .revoked, .failed, .stopped:
                slot.backoffTimer?.cancel()
                slot.backoffTimer = nil
                slot.policy = RestartPolicy()
                slot.held = false
                start(slot)
            default: break
            }
        }
    }

    /// Tells a running plugin the inbox was read.
    func ack(id: String, what: AckWhat) {
        q.sync {
            guard let slot = slots[id], let r = slot.runner, r.intent == .none else { return }
            // the effective set (declared, manifest and grants) is known only after `initialized`; nothing goes out before
            guard r.negotiated, r.grants.accepts.contains(.jebAck) else { return }
            let seq = r.outSeq
            r.outSeq &+= 1
            send(r, ConnectorWire.ack(seq: seq, what: what))
        }
    }

    /// Stops one plugin by the shutdown ladder; it stays stopped until `retry` or until its marker is removed and put back.
    func stop(id: String, reason: ShutdownReason, then: (() -> Void)? = nil) {
        q.sync {
            if let slot = slots[id] {
                slot.held = true
                stopSlot(slot, reason: reason)
            }
            if let then = then { waiters.append((id, then)) }
            releaseWaiters()
        }
    }

    /// Stops every plugin; the host starts nothing more. `then` runs on the host queue once no child is left.
    func stopAll(reason: ShutdownReason, then: (() -> Void)? = nil) {
        q.sync {
            quitting = true
            for slot in slots.values { stopSlot(slot, reason: reason) }
            if let then = then { waiters.append((nil, then)) }
            releaseWaiters()
        }
    }

    /// stopAll, waiting up to `timeoutS` for the children to go (then SIGKILL for the rest). Returns at once with no children.
    func stopAllAndWait(reason: ShutdownReason, timeoutS: Int) {
        let done = DispatchSemaphore(value: 0)
        stopAll(reason: reason) { done.signal() }
        if done.wait(timeout: .now() + .seconds(max(0, timeoutS))) == .timedOut {
            q.sync {
                for slot in slots.values { if let r = slot.runner, r.process.isRunning { kill(r.process.processIdentifier, SIGKILL) } }
            }
            _ = done.wait(timeout: .now() + .milliseconds(500))
        }
    }

    func report(id: String) -> PluginReport? { q.sync { slots[id].map(makeReport) } }

    /// Children that have not been fully reaped (a running one, or one whose exit is still being collected).
    var childCount: Int { q.sync { slots.values.filter { $0.runner != nil }.count } }

    /// The running child's process id, for tests that check it is gone.
    func pid(id: String) -> Int32? { q.sync { slots[id]?.runner.map { $0.process.processIdentifier } } }

    // MARK: types

    private enum Phase { case fresh, starting, running, backoff, stopping, parked, incompatible, stopped, revoked, failed }
    private enum Final { case stopped, parked, incompatible }
    private enum Intent: Equatable { case none, stop(Final), restart(HostError) }

    private final class Slot {
        let id: String
        var phase = Phase.fresh
        var runner: Runner?
        var snapshot = ConnectorSnapshot.empty
        var restarts = 0
        var dropped: [RejectReason: Int] = [:]
        var lastError: HostError?
        var parkedAtMs: Int64?
        var protocolVersion: Int?
        var version: ConnectorVersion?
        var policy = RestartPolicy()
        var held = false
        var dropsDirty = false
        var backoffTimer: HostTimer?
        init(id: String) { self.id = id }
    }

    private final class Runner {
        let process = Process()
        let manifest: PluginManifest
        let sink: LogSink
        var intent = Intent.none
        var splitter: LineSplitter
        var guardState: RefusalGuard
        var seqState: SeqState
        var grants: Grants
        var pendingNarrow: (emits: [EventType], accepts: [EventType])?
        var negotiated = false
        var outSeq: UInt32 = 1
        var nextId = 2
        var outbuf: [UInt8] = []
        var stdinFd: Int32
        var writeSource: DispatchSourceWrite?
        var outSource: DispatchSourceRead?
        var errSource: DispatchSourceRead?
        var errBuf: [UInt8] = []
        var outEOF = false
        var errEOF = false
        var terminated = false
        var timers: [String: HostTimer] = [:]
        var startMs: Int64

        init(manifest: PluginManifest, sink: LogSink, grants: Grants, stdinFd: Int32, nowMs: Int64) {
            self.manifest = manifest
            self.sink = sink
            self.grants = grants
            self.stdinFd = stdinFd
            splitter = LineSplitter(cap: grants.maxLineBytes)
            guardState = RefusalGuard(nowMs: nowMs)
            seqState = SeqState(nowMs: nowMs, issued: [1: .initialize])
            startMs = nowMs
        }

        func cancelTimers() {
            for t in timers.values { t.cancel() }
            timers = [:]
        }
    }

    // MARK: paths and markers

    private var pluginsDir: String { home + "/plugins" }
    private func pluginDir(_ id: String) -> String { pluginsDir + "/" + id }
    private func markerExists(_ id: String) -> Bool { HostFiles.isFile(pluginDir(id) + "/enabled") }

    private func markedIds() -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: pluginsDir) else { return [] }
        return names.filter { HostFiles.validId($0) && markerExists($0) }.sorted()
    }

    private func loadManifest(id: String) -> PluginManifest? {
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: root) else { return nil }
        for d in dirs.sorted() {
            let dir = root + "/" + d
            guard let data = FileManager.default.contents(atPath: dir + "/plugin.json"), case .success(let m) = PluginManifest.parse(data, dir: dir), m.id == id else { continue }
            return m
        }
        return nil
    }

    private func executableContained(_ m: PluginManifest) -> Bool {
        let base = URL(fileURLWithPath: m.dir).resolvingSymlinksInPath().path
        let exe = URL(fileURLWithPath: m.executable).resolvingSymlinksInPath().path
        return exe.hasPrefix(base + "/")
    }

    // MARK: rescan

    private func rescanLocked() {
        guard !quitting else { return }
        let ids = markedIds()
        for id in ids {
            let slot = slots[id] ?? { let s = Slot(id: id); slots[id] = s; return s }()
            switch slot.phase {
            case .fresh, .failed: start(slot)
            case .stopped where !slot.held && slot.runner == nil: start(slot)
            default: break
            }
        }
        for (id, slot) in slots where !ids.contains(id) { disable(slot) }
    }

    /// The marker is gone.
    private func disable(_ slot: Slot) {
        switch slot.phase {
        case .starting, .running: beginStop(slot, reason: .disabled, intent: .stop(.stopped))
        case .stopping:
            // a host restart in flight must not bring a disabled plugin back: end it as a plain stop
            if let r = slot.runner, case .restart = r.intent { r.intent = .stop(.stopped) }
        case .stopped where slot.runner == nil: slots[slot.id] = nil
        default:
            slot.backoffTimer?.cancel()
            slot.backoffTimer = nil
            if slot.runner == nil {
                slot.phase = .stopped
                writeStatus(slot)
                markDirty()
            }
        }
    }

    private func stopSlot(_ slot: Slot, reason: ShutdownReason) {
        switch slot.phase {
        case .starting, .running: beginStop(slot, reason: reason, intent: .stop(.stopped))
        case .backoff:
            slot.backoffTimer?.cancel()
            slot.backoffTimer = nil
            slot.phase = .stopped
            writeStatus(slot)
            markDirty()
        default: break
        }
    }

    // MARK: start

    private func fail(_ slot: Slot, _ error: HostError) {
        let changed = slot.phase != .failed || slot.lastError != error
        slot.phase = .failed
        slot.lastError = error
        slot.snapshot = ConnectorSnapshot()
        slot.snapshot.state = .error
        guard changed else { return }
        log?("\(slot.id) \(error.rawValue)")
        writeStatus(slot)
        markDirty()
    }

    private func start(_ slot: Slot) {
        guard !quitting else { return }
        guard markerExists(slot.id) else {
            slot.backoffTimer?.cancel()
            slot.backoffTimer = nil
            slot.phase = .stopped
            writeStatus(slot)
            markDirty()
            return
        }
        guard let m = loadManifest(id: slot.id), executableContained(m) else { fail(slot, .badManifest); return }
        guard let raw = FileManager.default.contents(atPath: pluginDir(slot.id) + "/grants.json"), let g = GrantFile.parse(raw) else { fail(slot, .noGrants); return }
        let dir = pluginDir(slot.id), dataDir = dir + "/data"
        try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = chmod(dataDir, 0o700)
        guard let inP = HostFiles.makePipe(), let outP = HostFiles.makePipe() else { abnormalStart(slot); return }
        guard let errP = HostFiles.makePipe() else {
            for fd in [inP.read, inP.write, outP.read, outP.write] { close(fd) }
            abnormalStart(slot)
            return
        }
        let grants = Grants.offer(connectorId: m.id, manifestEmits: m.emits, manifestAccepts: m.accepts, grantedEmits: g.emits, grantedAccepts: g.accepts,
                                  eventsPerMinute: m.eventsPerMinute, maxLineBytes: m.maxLineBytes)
        let r = Runner(manifest: m, sink: LogSink(path: dir + "/plugin.log"), grants: grants, stdinFd: inP.write, nowMs: clock.nowMs)
        let p = r.process
        p.executableURL = URL(fileURLWithPath: m.executable)
        p.arguments = m.serve
        p.currentDirectoryURL = URL(fileURLWithPath: dataDir)
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(),
                         "LANG": ProcessInfo.processInfo.environment["LANG"] ?? "en_US.UTF-8", "JEB_CONNECTOR_ID": m.id, "JEB_CONNECTOR_DATA": dataDir]
        p.standardInput = FileHandle(fileDescriptor: inP.read, closeOnDealloc: false)
        p.standardOutput = FileHandle(fileDescriptor: outP.write, closeOnDealloc: false)
        p.standardError = FileHandle(fileDescriptor: errP.write, closeOnDealloc: false)
        p.terminationHandler = { [weak self, weak r] _ in
            self?.q.async { if let r = r { self?.terminated(slot, r) } }
        }
        do { try p.run() } catch {
            for fd in [inP.read, inP.write, outP.read, outP.write, errP.read, errP.write] { close(fd) }
            r.sink.close()
            abnormalStart(slot)
            return
        }
        for fd in [inP.read, outP.write, errP.write] { close(fd) }   // the child's ends
        _ = fcntl(inP.write, F_SETFL, O_NONBLOCK)
        _ = fcntl(inP.write, F_SETNOSIGPIPE, 1)
        _ = fcntl(outP.read, F_SETFL, O_NONBLOCK)
        _ = fcntl(errP.read, F_SETFL, O_NONBLOCK)
        slot.runner = r
        slot.phase = .starting
        slot.snapshot = ConnectorSnapshot.empty
        slot.protocolVersion = nil
        slot.version = nil
        r.outSource = makeReader(fd: outP.read, slot: slot, runner: r, isErr: false)
        r.errSource = makeReader(fd: errP.read, slot: slot, runner: r, isErr: true)
        log?("\(slot.id) spawn")
        send(r, ConnectorWire.initialize(id: 1, hostVersion: hostVersion, grants: grants))
        arm(r, "init", Self.handshakeMs) { [weak self, weak slot, weak r] in
            guard let self = self, let slot = slot, let r = r else { return }
            self.restart(slot, r, r.outbuf.isEmpty ? .initTimeout : .stalled)
        }
        writeStatus(slot)
        markDirty()
    }

    /// A start that could not even spawn: counted like an abnormal exit.
    private func abnormalStart(_ slot: Slot) {
        slot.lastError = .spawnFailed
        log?("\(slot.id) spawn_failed")
        abnormal(slot, ranMs: 0)
        writeStatus(slot)
        markDirty()
    }

    // MARK: reading

    private func makeReader(fd: Int32, slot: Slot, runner: Runner, isErr: Bool) -> DispatchSourceRead {
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: q)
        src.setEventHandler { [weak self, weak slot, weak runner] in
            guard let self = self, let slot = slot, let runner = runner else { return }
            let n = read(fd, &self.scratch, self.scratch.count)
            if n > 0 {
                if isErr { self.stderrBytes(runner, self.scratch[0..<n]) } else { self.stdoutBytes(slot, runner, Data(self.scratch[0..<n])) }
            } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                if isErr {
                    runner.errEOF = true
                    if !runner.errBuf.isEmpty { self.flushStderr(runner, hold: false) }
                    runner.errSource?.cancel()
                    runner.errSource = nil
                } else {
                    runner.outEOF = true
                    runner.outSource?.cancel()
                    runner.outSource = nil
                }
                self.exitReady(slot, runner)
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        return src
    }

    private func stderrBytes(_ r: Runner, _ bytes: ArraySlice<UInt8>) {
        for b in bytes {
            if b == 0x0A {
                flushStderr(r, hold: false)
            } else {
                r.errBuf.append(b)
                if r.errBuf.count >= Self.stderrLineCap { flushStderr(r, hold: true) }
            }
        }
    }

    /// One log line, redacted. When a long line is cut at the cap, the last run of token characters (up to 128 bytes) waits for the next piece, so a token cannot be split across two redactions.
    private func flushStderr(_ r: Runner, hold: Bool) {
        var line = r.errBuf
        var carry: [UInt8] = []
        if hold {
            var k = line.count
            while k > 0, line.count - k < 128, LogRedact.isTokenChar(line[k - 1]) { k -= 1 }
            carry = Array(line[k...])
            line = Array(line[..<k])
        }
        r.errBuf = carry
        r.sink.write(LogRedact.line(line) + [0x0A])
    }

    private func stdoutBytes(_ slot: Slot, _ r: Runner, _ data: Data) {
        let items = r.splitter.feed(data)
        for item in items {
            guard r.intent == .none, slot.runner === r else { return }
            switch item {
            case .tokenShape: refuse(slot, r, .dropped(.tokenShape, seq: nil))
            case .oversize: refuse(slot, r, .dropped(.oversize, seq: nil))
            case .line(let line):
                r.seqState.nowMs = clock.nowMs
                switch Sanitize.accept(line: line, grants: r.grants, last: r.seqState) {
                case .success(let accepted):
                    r.seqState = accepted.next
                    r.guardState.accepted()
                    handle(slot, r, accepted.event)
                case .failure(let reject):
                    refuse(slot, r, reject)
                }
            }
        }
    }

    private func refuse(_ slot: Slot, _ r: Runner, _ reject: Reject) {
        let now = clock.nowMs
        if case .dropped(let reason, _) = reject {
            slot.dropped[reason, default: 0] += 1
            slot.dropsDirty = true
            markDirty()
        }
        let result = r.guardState.refused(reject, atMs: now)
        if result.reply, let line = ConnectorWire.reply(to: reject) { send(r, line) }
        switch result.action {
        case .none: break
        case .restart(let e): restart(slot, r, e)
        case .park(let e): park(slot, r, e)
        }
    }

    // MARK: accepted lines

    private func handle(_ slot: Slot, _ r: Runner, _ event: ConnectorEvent) {
        switch event {
        case .event(_, let domain):
            let before = slot.snapshot
            slot.snapshot = before.folding(domain, atMs: clock.nowMs)
            if slot.snapshot != before {
                if slot.snapshot.state != before.state { writeStatus(slot) }
                markDirty()
            }
        case .initialized:
            guard let narrow = r.pendingNarrow else { return }
            r.pendingNarrow = nil
            r.grants = r.grants.narrowed(emits: narrow.emits, accepts: narrow.accepts)
            r.negotiated = true
            r.timers["init"]?.cancel()
            r.timers["init"] = nil
            slot.phase = .running
            armPing(slot, r)
            writeStatus(slot)
            markDirty()
        case .response(_, let reply):
            switch reply {
            case .initialize(_, let version, let emits, let accepts):
                switch Negotiation.check(reply, manifest: r.manifest) {
                case .success(let p):
                    slot.protocolVersion = p
                    slot.version = version
                    r.pendingNarrow = (emits, accepts)
                case .failure(let e): park(slot, r, e)
                }
            case .unsupportedProtocol: park(slot, r, .incompatible)
            case .pong:
                r.timers["pong"]?.cancel()
                r.timers["pong"] = nil
            case .shutdownDone: break
            }
        }
    }

    private func armPing(_ slot: Slot, _ r: Runner) {
        arm(r, "ping", Int64(ConnectorWire.pingEveryS) * 1000) { [weak self, weak slot, weak r] in
            guard let self = self, let slot = slot, let r = r, r.intent == .none else { return }
            let id = r.nextId
            r.nextId += 1
            r.seqState.issued[id] = .ping
            self.send(r, ConnectorWire.ping(id: id))
            self.arm(r, "pong", Self.pongMs) { [weak self, weak slot, weak r] in
                guard let self = self, let slot = slot, let r = r else { return }
                self.restart(slot, r, r.outbuf.isEmpty ? .pingTimeout : .stalled)
            }
            self.armPing(slot, r)
        }
    }

    // MARK: writing

    private func send(_ r: Runner, _ data: Data?) {
        guard let data = data, r.stdinFd >= 0 else { return }
        if r.outbuf.count + data.count > Self.outboundCap {
            if let slot = slots[r.manifest.id], slot.runner === r { restart(slot, r, .stalled) }
            return
        }
        r.outbuf.append(contentsOf: data)
        flush(r)
    }

    private func flush(_ r: Runner) {
        guard r.stdinFd >= 0 else { return }
        while !r.outbuf.isEmpty {
            let n = r.outbuf.withUnsafeBytes { write(r.stdinFd, $0.baseAddress, $0.count) }
            if n > 0 {
                r.outbuf.removeFirst(n)
            } else if n < 0, errno == EINTR {
                continue
            } else if n < 0, errno == EAGAIN {
                if r.writeSource == nil {
                    let src = DispatchSource.makeWriteSource(fileDescriptor: r.stdinFd, queue: q)
                    src.setEventHandler { [weak self, weak r] in if let self = self, let r = r { self.flush(r) } }
                    src.resume()
                    r.writeSource = src
                }
                if r.timers["stall"] == nil, let slot = slots[r.manifest.id] {
                    arm(r, "stall", Self.stallMs) { [weak self, weak slot, weak r] in
                        guard let self = self, let slot = slot, let r = r, !r.outbuf.isEmpty else { return }
                        self.restart(slot, r, .stalled)
                    }
                }
                return
            } else {
                closeStdin(r)   // the plugin is gone (EPIPE) or the pipe is broken
                return
            }
        }
        r.writeSource?.cancel()
        r.writeSource = nil
        r.timers["stall"]?.cancel()
        r.timers["stall"] = nil
    }

    private func closeStdin(_ r: Runner) {
        r.writeSource?.cancel()
        r.writeSource = nil
        if r.stdinFd >= 0 { close(r.stdinFd) }
        r.stdinFd = -1
        r.outbuf = []
        r.timers["stall"]?.cancel()
        r.timers["stall"] = nil
    }

    private func arm(_ r: Runner, _ name: String, _ ms: Int64, _ fire: @escaping () -> Void) {
        r.timers[name]?.cancel()
        r.timers[name] = clock.after(ms: ms, on: q, fire)
    }

    // MARK: stopping and restarting

    private func park(_ slot: Slot, _ r: Runner, _ error: HostError) {
        guard r.intent == .none else { return }
        slot.lastError = error
        slot.parkedAtMs = clock.nowMs
        log?("\(slot.id) park \(error.rawValue)")
        beginStop(slot, reason: .parked, intent: .stop(error == .incompatible ? .incompatible : .parked))
    }

    private func restart(_ slot: Slot, _ r: Runner, _ error: HostError) {
        guard r.intent == .none, slot.runner === r else { return }
        slot.lastError = error
        log?("\(slot.id) restart \(error.rawValue)")
        beginStop(slot, reason: nil, intent: .restart(error))
    }

    /// The ladder on the host clock: `shutdown` (skipped when the host itself restarts the plugin), 2 s, close stdin, 2 s, SIGTERM, 2 s, SIGKILL while it still runs.
    private func beginStop(_ slot: Slot, reason: ShutdownReason?, intent: Intent) {
        guard let r = slot.runner, r.intent == .none else { return }
        r.intent = intent
        slot.phase = .stopping
        for name in ["init", "ping", "pong"] { r.timers[name]?.cancel(); r.timers[name] = nil }
        let step2: () -> Void = { [weak self, weak r] in
            guard let self = self, let r = r else { return }
            if !r.terminated { kill(r.process.processIdentifier, SIGTERM) }
            self.arm(r, "ladder", Self.stepMs) { [weak r] in
                guard let r = r, r.process.isRunning else { return }
                kill(r.process.processIdentifier, SIGKILL)
            }
        }
        if let reason = reason {
            let id = r.nextId
            r.nextId += 1
            r.seqState.issued[id] = .shutdown
            send(r, ConnectorWire.shutdown(id: id, reason: reason))
            arm(r, "ladder", Self.stepMs) { [weak self, weak r] in
                guard let self = self, let r = r else { return }
                self.closeStdin(r)
                self.arm(r, "ladder", Self.stepMs, step2)
            }
        } else {
            closeStdin(r)
            arm(r, "ladder", Self.stepMs, step2)
        }
        writeStatus(slot)
        markDirty()
    }

    // MARK: exit

    private func terminated(_ slot: Slot, _ r: Runner) {
        guard slot.runner === r else { return }
        r.terminated = true
        exitReady(slot, r)
    }

    /// The exit is handled once the process is gone and both pipes have ended, or 2 s after the process went.
    private func exitReady(_ slot: Slot, _ r: Runner) {
        guard slot.runner === r, r.terminated else { return }
        if r.outEOF && r.errEOF { finish(slot, r); return }
        if r.timers["exitcap"] == nil {
            arm(r, "exitcap", Self.exitCapMs) { [weak self, weak slot, weak r] in
                if let self = self, let slot = slot, let r = r, slot.runner === r { self.finish(slot, r) }
            }
        }
    }

    private func finish(_ slot: Slot, _ r: Runner) {
        r.cancelTimers()
        r.process.terminationHandler = nil
        closeStdin(r)
        r.outSource?.cancel()
        r.outSource = nil
        if !r.errBuf.isEmpty { flushStderr(r, hold: false) }
        r.errSource?.cancel()
        r.errSource = nil
        r.sink.close()
        slot.runner = nil
        let ranMs = clock.nowMs - r.startMs
        log?("\(slot.id) exit")
        switch r.intent {
        case .stop(let final):
            switch final {
            case .stopped: slot.phase = .stopped
            case .parked: slot.phase = .parked
            case .incompatible: slot.phase = .incompatible
            }
        case .restart: abnormal(slot, ranMs: ranMs)
        case .none:
            if slot.snapshot.state == .revoked {
                slot.phase = .revoked
            } else {
                slot.lastError = .crash
                abnormal(slot, ranMs: ranMs)
            }
        }
        writeStatus(slot)
        markDirty()
        releaseWaiters()
    }

    private func abnormal(_ slot: Slot, ranMs: Int64) {
        let now = clock.nowMs
        switch slot.policy.exited(atMs: now, ranMs: ranMs) {
        case .restart(let after):
            slot.restarts += 1
            slot.phase = .backoff
            log?("\(slot.id) backoff \(after)")
            slot.backoffTimer = clock.after(ms: after, on: q) { [weak self, weak slot] in
                guard let self = self, let slot = slot, slot.phase == .backoff else { return }
                slot.backoffTimer = nil
                self.start(slot)
            }
        case .park:
            slot.phase = .parked
            slot.parkedAtMs = now
            log?("\(slot.id) park crash_loop")
        }
    }

    private func releaseWaiters() {
        var keep: [(id: String?, fire: () -> Void)] = []
        var ready: [() -> Void] = []
        for w in waiters {
            let done = w.id.map { slots[$0]?.runner == nil } ?? !slots.values.contains { $0.runner != nil }
            if done { ready.append(w.fire) } else { keep.append(w) }
        }
        waiters = keep
        for f in ready { f() }
    }

    // MARK: report, status file, publish

    private func makeReport(_ slot: Slot) -> PluginReport {
        let host: HostState?
        switch slot.phase {
        case .starting: host = .starting
        case .backoff: host = .backoff
        case .stopping: host = .stopping
        case .parked: host = .parked
        case .incompatible: host = .incompatible
        case .stopped: host = .stopped
        case .fresh, .running, .revoked, .failed: host = nil
        }
        return PluginReport(id: slot.id, host: host, snapshot: slot.snapshot, restarts: slot.restarts, dropped: slot.dropped, lastError: slot.lastError,
                            parkedAtMs: slot.parkedAtMs, protocolVersion: slot.protocolVersion, version: slot.version,
                            statusJSON: PluginReport.statusJSON(host: host, snapshot: slot.snapshot, restarts: slot.restarts, dropped: slot.dropped, lastError: slot.lastError,
                                                                parkedAtMs: slot.parkedAtMs, protocolVersion: slot.protocolVersion, version: slot.version))
    }

    /// Written at once on a state, error or restart change. It never makes the plugin's directory.
    private func writeStatus(_ slot: Slot) {
        let dir = pluginDir(slot.id)
        guard HostFiles.isDir(dir) else { return }
        _ = HostFiles.writePrivate(dir + "/status.json", Data(makeReport(slot).statusJSON.utf8))
    }

    /// At most one publish a second: the first goes out at once, later changes wait for the tick (and carry the drop counts into status.json).
    private func markDirty() {
        guard publishTimer == nil else { return }
        let now = clock.nowMs
        if let last = lastPublishMs, now - last < 1000 {
            publishTimer = clock.after(ms: last + 1000 - now, on: q) { [weak self] in
                self?.publishTimer = nil
                self?.publish()
            }
            return
        }
        publish()
    }

    private func publish() {
        lastPublishMs = clock.nowMs
        for slot in slots.values where slot.dropsDirty {
            slot.dropsDirty = false
            writeStatus(slot)
        }
        onPublish?(slots.mapValues(makeReport))
    }
}
