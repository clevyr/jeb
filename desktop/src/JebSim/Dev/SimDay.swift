// The sim-day driver (measuring and tests only): a scripted day on a manual clock. It drives the real Sim
// (the player stream, the clock's wakes) from a script's ops and writes one deterministic line per step to a sink. All I/O comes in
// as closures (the sink, the fixture reader, the section handler), so the app's Bench mode and the JebSim test run the
// same code. The script is a JSON object { "name", "start": "yyyy-MM-dd HH:mm:ss" (local time), "ops": [...] }.
//
//   live      records: {token: {store fields}} replaces the live set (a token left out is a session that ended). "_ago": seconds
//             back for `at` (default: now), "_said": seconds back for `saidAt`. "areas": {key: {area}} replaces the areas read.
//   patch     token + set: merge fields into one record (a null deletes a field), then ingest.
//   load      file: a fixture store: its live records and areas, then ingest.
//   wait      s: seconds to move on, firing each wake in order; beat: seconds between store re-writes (records re-stamped).
//   jump      to: set the clock to a local time (no wakes fire).
//   print     tag: a step line now.
//   story     file: the replies the loader returns for that name, each applied to the sim (no Slack names are stored), then a line
//             "story applied=<n> admitted=<count>".
//   section   name: handed to the section handler (the rule sections that need the app).

import Foundation

/// A local time "yyyy-MM-dd[ HH:mm[:ss]]" in the calendar, or nil.
public func simLocal(_ s: String, calendar: Calendar) -> Date? {
    let n = s.split(whereSeparator: { " -:T".contains($0) }).compactMap { Int($0) }
    guard n.count >= 3 else { return nil }
    return calendar.date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: n.count > 3 ? n[3] : 0, minute: n.count > 4 ? n[4] : 0, second: n.count > 5 ? n[5] : 0))
}

/// "yyyy-MM-dd HH:mm:ss" of a moment in the calendar.
public func simStamp(_ d: Date, calendar: Calendar) -> String {
    let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
    return String(format: "%04d-%02d-%02d %02d:%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
}

public final class SimDay {
    public typealias Fixture = (live: [String: [String: Any]], areas: [String: Any])

    public let clock: ManualSimClock
    public let sim: Sim
    let start: Date
    let out: (String) -> Void
    let fixture: (String) -> Fixture?
    let section: (String, [String: Any]) -> Void
    let replies: (String) -> [DirectorReply]
    var raw: [String: [String: Any]] = [:]
    var changed = false
    var lastDebug = ""

    /// `out` takes one line; `fixture` reads a fixture store by the script's file name; `section` runs a named section
    /// after its "-- name" line (it prints through the same sink).
    public init(clock: ManualSimClock, sim: Sim, out: @escaping (String) -> Void,
                fixture: @escaping (String) -> Fixture?, section: @escaping (String, [String: Any]) -> Void,
                replies: @escaping (String) -> [DirectorReply] = { _ in [] }) {
        self.clock = clock
        self.sim = sim
        start = clock.now
        self.out = out
        self.fixture = fixture
        self.section = section
        self.replies = replies
        sim.onEvent { [unowned self] e in if case .storyChanged = e { changed = true } }
    }

    func step(_ tag: String) {
        let d = sim.snapshot().debug
        lastDebug = d
        out("\(simStamp(clock.now, calendar: clock.calendar)) +\(String(format: "%.3f", clock.now.timeIntervalSince(start))) \(tag)\(changed ? " *" : "") \(d)")
        changed = false
    }

    /// The records as the mod would have written them now.
    func records() -> [String: LiveRecord] {
        let nowMs = clock.now.timeIntervalSince1970 * 1000
        var result: [String: LiveRecord] = [:]
        for (token, r) in raw {
            var d = r
            d["v"] = 1
            if d["frame"] == nil { d["frame"] = 0 }
            d["at"] = nowMs - ((d.removeValue(forKey: "_ago") as? NSNumber)?.doubleValue ?? 0) * 1000
            if let said = (d.removeValue(forKey: "_said") as? NSNumber)?.doubleValue { d["saidAt"] = nowMs - said * 1000 }
            if let rec = LiveRecord(d) { result[token] = rec }
        }
        return result
    }

    func ingest() { sim.ingest(.live(records())) }

    func wait(_ seconds: Double, beat: Double?) {
        let target = clock.now.addingTimeInterval(seconds)
        var nextBeat = beat.map { clock.now.addingTimeInterval($0) }
        while true {
            let wake = clock.nextWake.flatMap { $0 <= target ? $0 : nil }
            let b = nextBeat.flatMap { $0 <= target ? $0 : nil }
            if let w = wake, b == nil || w <= b! {
                clock.advanceToNextWake()
                step("wake")
            } else if let t = b {
                clock.now = max(clock.now, t)
                nextBeat = t.addingTimeInterval(beat ?? 1)
                ingest()
                if sim.snapshot().debug != lastDebug { step("beat") }
            } else {
                clock.now = max(clock.now, target)
                break
            }
        }
    }

    public func op(_ o: [String: Any]) {
        switch o["op"] as? String ?? "" {
        case "live":
            raw = (o["records"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
            if let a = o["areas"] as? [String: Any] { sim.ingest(.areas(readAreas(a))) }
            ingest()
            step(o["tag"] as? String ?? "live")
        case "patch":
            let token = o["token"] as? String ?? ""
            var r = raw[token] ?? [:]
            for (k, v) in (o["set"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) { if v is NSNull { r[k] = nil } else { r[k] = v } }
            raw[token] = r
            ingest()
            step(o["tag"] as? String ?? "patch \(token)")
        case "load":
            guard let f = fixture(o["file"] as? String ?? "") else { out("load: cannot read \(o["file"] ?? "")"); return }
            raw = f.live
            sim.ingest(.areas(readAreas(f.areas)))
            ingest()
            step(o["tag"] as? String ?? "load")
        case "wait":
            wait((o["s"] as? NSNumber)?.doubleValue ?? 0, beat: (o["beat"] as? NSNumber)?.doubleValue)
        case "jump":
            if let d = (o["to"] as? String).flatMap({ simLocal($0, calendar: clock.calendar) }) { clock.now = d }
            step(o["tag"] as? String ?? "jump")
        case "print":
            step(o["tag"] as? String ?? "print")
        case "story":
            let list = replies(o["file"] as? String ?? "")
            let admitted = list.reduce(0) { $0 + sim.applyReply($1, slackHit: { _ in false }).admitted.count }
            out("story applied=\(list.count) admitted=\(admitted)")
        case "section":
            let name = o["name"] as? String ?? ""
            out("-- \(name)")
            section(name, o)
        default:
            out("unknown op \(o["op"] ?? "")")
        }
    }
}
