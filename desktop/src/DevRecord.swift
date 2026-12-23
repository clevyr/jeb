// DevRecord.swift: the dev build's recorder and replay (docs/design/story-engine.md chunk 3.14). The recorder writes what the sim was fed
// (store reads, signals, the minute, local plans, accepted replies, time skips) as one JSON object per line under <home>/dev-record/, with
// the sim time `t` in ms. DevReplay.run reads such a file back, starts a sim on a manual clock with an empty canon and feeds it the same
// events in order, printing the sim-day style snapshot lines.
// The recorder is on only with JEB_DEV=1 and JEB_RECORD=1, never from an app bundle and never on the installed home; the folder is 0700 and
// each file 0600, and it stops writing at a size cap. Lines hold local text (a session's line): the files never leave the machine.
// Nothing in this file touches the network. The whole file is wrapped in #if JEB_DEV_BUILD, which only dev/run sets, so a release binary
// carries none of it (dev/release/devscan.sh checks that). Tested by desktop/tests/run-devrecord-test.sh (D2, D5).
#if JEB_DEV_BUILD
import Foundation
import JebSim

/// The mark of a dev build. main.swift logs it at launch, so a dev binary always carries this string and the DevBuild symbols;
/// dev/release/devscan.sh fails a binary that holds either, and its positive control (run-simday-test.sh) checks it finds them.
enum DevBuild {
    static let marker = "JEB_DEV_BUILD_PRESENT"
}

final class DevRecord {
    /// The recorder the app writes to (set by main.swift in a dev build; nil when off).
    static var shared: DevRecord?

    /// The most one recording holds; past it nothing more is written.
    static let maxBytes = 4_000_000
    static let folder = "dev-record"

    let path: String
    /// True once a line would have passed the size cap: nothing is written after that.
    private(set) var isFull = false
    private let fd: Int32
    private let now: () -> Date
    private let maxBytes: Int
    private var bytes = 0

    /// nil unless JEB_DEV and JEB_RECORD are both "1", `bundleID` is nil (not an app bundle), `home` is a folder and not an installed home
    /// (compared by path), and the file can be made (a name taken gets a numbered one).
    init?(home: String, env: [String: String], now: @escaping () -> Date, timeZone: TimeZone = .current, bundleID: String? = Bundle.main.bundleIdentifier,
          installed: [String] = DevTrace.installedHomes(), stamp: String = DevRecord.wallStamp(), maxBytes: Int = DevRecord.maxBytes) {
        guard env["JEB_DEV"] == "1", env["JEB_RECORD"] == "1", bundleID == nil, !DevTrace.isInstalled(home, installed: installed) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: home, isDirectory: &isDir), isDir.boolValue else { return nil }
        let dir = home + "/" + Self.folder
        let fm = FileManager.default
        guard (try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              (try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)) != nil else { return nil }
        var opened: (Int32, String)?
        for n in 1...9 {
            let file = dir + "/" + stamp + (n == 1 ? "" : "-\(n)") + ".jsonl"
            let fd = Darwin.open(file, O_WRONLY | O_CREAT | O_EXCL | O_APPEND, 0o600)
            if fd >= 0 { opened = (fd, file); break }
            if errno != EEXIST { return nil }
        }
        guard let (fd, file) = opened else { return nil }
        fchmod(fd, 0o600)
        self.fd = fd; path = file; self.now = now; self.maxBytes = maxBytes
        write(["k": "start", "t": Self.ms(now()), "tz": timeZone.identifier, "v": 1])
    }

    deinit { Darwin.close(fd) }

    /// "yyyyMMdd-HHmmss" of the wall clock, the default file name.
    static func wallStamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    static func ms(_ d: Date) -> Int { Int((d.timeIntervalSince1970 * 1000).rounded()) }

    // MARK: Events

    /// The store's live records as read (raw bytes per token) and the shift applied to them (the dev skew).
    func live(_ slices: [String: Data], shift: TimeInterval, at: Date? = nil) {
        var records: [String: Any] = [:]
        for (token, bytes) in slices { if let o = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] { records[token] = o } }
        write(["k": "live", "t": Self.ms(at ?? now()), "shift": shift, "records": records])
    }

    /// The store's `areas` value as read (nil when there is none).
    func areas(_ raw: Data?, at: Date? = nil) {
        let object = raw.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        write(["k": "areas", "t": Self.ms(at ?? now()), "areas": object])
    }

    func signal(_ s: Signal, at: Date? = nil) {
        write(["k": "signal", "t": Self.ms(at ?? now()), "kind": s.kind.rawValue, "source": s.source.rawValue, "count": s.count, "at": Self.ms(s.at)])
    }

    func minute(at: Date? = nil) { write(["k": "minute", "t": Self.ms(at ?? now())]) }

    /// A slot the local director planned.
    func plan(slot: String, at: Date? = nil) { write(["k": "plan", "t": Self.ms(at ?? now()), "slot": slot]) }

    /// A parsed reply the sim took in, as the ring entry it came from.
    func reply(_ r: DirectorReply, at: Date? = nil) {
        guard let entry = Self.entry(of: r) else { return }
        write(["k": "reply", "t": Self.ms(at ?? now()), "entry": entry])
    }

    /// The clock moved forward by `seconds` (the Dev menu's time skip).
    func skip(by seconds: TimeInterval, at: Date? = nil) { write(["k": "skip", "t": Self.ms(at ?? now()), "by": seconds]) }

    /// The reply as the ring entry the strict parser reads (StoryReply.entry); nil for a thread change the parser never gives (`keep`).
    static func entry(of r: DirectorReply) -> [String: Any]? {
        let thread: Any
        switch r.thread {
        case .keep: return nil
        case .close: thread = NSNull()
        case .open(let t): thread = t
        }
        let beats: [[String: Any]] = r.beats.map { b in
            var o: [String: Any] = ["cue": b.cue.text, "kind": b.kind.rawValue, "line": b.line, "short": b.short, "who": b.who]
            if let p = b.place { o["place"] = p }
            if let c = b.crowd { o["crowd"] = c }
            return o
        }
        let newcomers: [[String: Any]] = r.newcomers.map { n in
            var o: [String: Any] = ["kind": n.kind, "ref": n.ref, "role": n.role.rawValue, "trait": n.trait]
            if let kit = n.kit, let object = (try? JSONSerialization.jsonObject(with: Data(kit.json.utf8))) as? [String: Any] { o["kit"] = object }
            if let s = n.sprite { o["sprite"] = ["frames": s.frames, "h": s.h, "rows": s.rows, "w": s.w] as [String: Any] }
            return o
        }
        let plants: [[String: Any]] = r.plants.map { p in
            var o: [String: Any] = ["due_days": p.dueDays, "kind": p.kind, "payload": (try? JSONSerialization.jsonObject(with: Data(p.payload.utf8))) as? [String: Any] ?? [:]]
            if let t = p.target { o["target"] = t }
            return o
        }
        return ["beats": beats, "departs": r.departs, "id": r.id, "interpretations": r.interpretations.map { ["current": $0.current, "gist": $0.gist] },
                "newcomers": newcomers, "plants": plants, "summary": r.summary, "thread": thread, "v": 1, "wants": r.wants]
    }

    private func write(_ object: [String: Any]) {
        guard !isFull, var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        line.append(10)
        guard bytes + line.count <= maxBytes else { isFull = true; return }
        let done = line.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        if done { bytes += line.count } else { isFull = true }
    }
}

/// Replays a recording on a manual clock. Pure of the app: the sim is made by the caller (`makeSim`), lines go to `out`.
enum DevReplay {
    /// One snapshot line per step, as the sim-day driver prints them: "<local time> +<seconds since the start> <tag>[ *] <story debug>"
    /// (the star marks a story change since the last line).
    final class Stepper {
        let clock: ManualSimClock
        let sim: Sim
        private let start: Date
        private let out: (String) -> Void
        private var changed = false

        init(clock: ManualSimClock, sim: Sim, out: @escaping (String) -> Void) {
            self.clock = clock; self.sim = sim; self.out = out
            start = clock.now
            sim.onEvent { [unowned self] e in if case .storyChanged = e { changed = true } }
        }

        func step(_ tag: String) {
            out("\(simStamp(clock.now, calendar: clock.calendar)) +\(String(format: "%.3f", clock.now.timeIntervalSince(start))) \(tag)\(changed ? " *" : "") \(sim.snapshot().debug)")
            changed = false
        }
    }

    /// The events of the recording at `path` applied in order, or nil when it cannot be read or does not begin with a start line.
    /// Returns how many events were applied (a line that does not read as an event is skipped). Replies are applied with no Slack name hit.
    @discardableResult
    static func run(path: String, makeSim: (ManualSimClock) -> Sim, out: @escaping (String) -> Void) -> Int? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return run(data: data, makeSim: makeSim, out: out)
    }

    @discardableResult
    static func run(data: Data, makeSim: (ManualSimClock) -> Sim, out: @escaping (String) -> Void) -> Int? {
        let objects = data.split(separator: 10, omittingEmptySubsequences: true).map { (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any] }
        guard let first = objects.first, let head = first, head["k"] as? String == "start", let t0 = time(head) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        if let tz = (head["tz"] as? String).flatMap(TimeZone.init(identifier:)) { cal.timeZone = tz }
        let clock = ManualSimClock(now: t0, calendar: cal)
        let sim = makeSim(clock)
        let stepper = Stepper(clock: clock, sim: sim, out: out)
        func advance(to target: Date) {
            while let w = clock.nextWake, w <= target { clock.advanceToNextWake(); stepper.step("wake") }
            if target > clock.now { clock.now = target }
        }
        var applied = 0
        for case let o? in objects.dropFirst() {
            guard let kind = o["k"] as? String, let t = time(o) else { continue }
            switch kind {
            case "live":
                advance(to: t)
                let shift = (o["shift"] as? NSNumber)?.doubleValue ?? 0
                var records: [String: LiveRecord] = [:]
                for (token, raw) in o["records"] as? [String: Any] ?? [:] { if let d = raw as? [String: Any], let r = LiveRecord(d) { records[token] = r.shifted(by: shift) } }
                sim.ingest(.live(records))
                stepper.step("live")
            case "areas":
                advance(to: t)
                sim.ingest(.areas(readAreas(o["areas"] as? [String: Any] ?? [:])))
                stepper.step("areas")
            case "signal":
                guard let k = (o["kind"] as? String).flatMap(SignalKind.init(rawValue:)), let s = (o["source"] as? String).flatMap(SourceKind.init(rawValue:)),
                      let n = (o["count"] as? NSNumber)?.intValue, let at = (o["at"] as? NSNumber).map({ Date(timeIntervalSince1970: $0.doubleValue / 1000) }) else { continue }
                advance(to: t)
                sim.ingest(.signal(Signal(kind: k, source: s, count: n, at: at)))
                stepper.step("signal")
            case "minute":
                advance(to: t)
                sim.ingest(.minute)
                stepper.step("minute")
            case "plan":
                guard let slot = o["slot"] as? String else { continue }
                advance(to: t)
                sim.planLocal(slot: slot)
                stepper.step("plan \(slot)")
            case "reply":
                guard let entry = o["entry"] as? [String: Any], case .reply(let r)? = StoryReply.entry(entry) else { continue }
                advance(to: t)
                sim.applyReply(r, slackHit: { _ in false })
                stepper.step("reply \(r.id)")
            case "skip":
                guard let by = (o["by"] as? NSNumber)?.doubleValue else { continue }
                advance(to: t)
                clock.skip(by: by)
                stepper.step("skip")
            default:
                continue
            }
            applied += 1
        }
        return applied
    }

    private static func time(_ o: [String: Any]) -> Date? {
        (o["t"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }
}
#endif
