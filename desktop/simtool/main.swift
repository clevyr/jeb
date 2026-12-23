// jebsim: the story sim from the command line (dev only, never shipped; docs/design/story-engine.md chunk 3.14).
//   jebsim day <script.json>                       a sim-day script (JebSim's SimDay, as the tests run it)
//   jebsim day <recording.jsonl>                   a dev recording replayed on a manual clock (DevReplay)
//   jebsim play --days N --seed S [--creative]     a synthetic player and the director loop (SimPlay)
//   jebsim compare <before> <after>                what changed between two play outputs (SimCompare): exit 0 no change, 1 changed, 2 bad input
// The zone is the process's (TZ). The "audit" section of a script needs the app's art and is not run here.
import Foundation
import JebSim

struct Fit30: TextFit { func lines(_ s: String) -> [String] { bubbleLines(s, chars: 30) } }

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func usage() -> Never {
    fail("usage: jebsim day <script.json|recording.jsonl> | jebsim play --days N --seed S [--creative] | jebsim compare <before> <after>", code: 2)
}

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = .current

func runScript(_ path: String) {
    guard let data = FileManager.default.contents(atPath: path), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let name = o["name"] as? String, let start = (o["start"] as? String).flatMap({ simLocal($0, calendar: calendar) }) else {
        fail("jebsim: cannot read the script \(path)", code: 1)
    }
    // The fixtures a script names are relative to desktop/ (JEB_SIMDAY_ROOT, else two folders above the script's own).
    let url = URL(fileURLWithPath: path)
    let root = ProcessInfo.processInfo.environment["JEB_SIMDAY_ROOT"] ?? url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
    var env: [String: String] = [:]
    if let side = try? String(contentsOfFile: (path as NSString).deletingPathExtension + ".env", encoding: .utf8) {
        for pair in side.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { env[kv[0]] = kv[1] }
        }
    }
    let config = SimConfig(placeSeed: env["JEB_PLACE"], placeSince: env["JEB_PLACE_SINCE"].flatMap(Double.init))
    let clock = ManualSimClock(now: start, calendar: calendar)
    let sim = Sim(clock: clock, config: config, stateStore: InMemoryStoryStateStore(), textFit: Fit30(), canonStore: InMemoryCanonStore())
    print("== \(name)")
    let sections = SimSections(calendar: calendar, out: { print($0) }, listDir: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }, readStore: { p in
        guard let d = FileManager.default.contents(atPath: p), let store = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        var live: [String: Any] = [:]
        for (k, v) in store where k.hasPrefix("live:") { live[String(k.dropFirst(5))] = v }
        return (store["farm"] as? [String: Any], live, store["areas"] as? [String: Any], store["story"] != nil)
    })
    let day = SimDay(clock: clock, sim: sim, out: { print($0) }, fixture: { rel in
        guard let d = FileManager.default.contents(atPath: root + "/" + rel), let store = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        var live: [String: [String: Any]] = [:]
        for (k, v) in store where k.hasPrefix("live:") { if let r = v as? [String: Any] { live[String(k.dropFirst(5))] = r } }
        return (live, store["areas"] as? [String: Any] ?? [:])
    }, section: { n, o in
        if !sections.run(n, o, root: root) { print(n == "audit" ? "audit: needs the app" : "unknown section") }
    })
    for op in (o["ops"] as? [Any] ?? []).compactMap({ $0 as? [String: Any] }) { day.op(op) }
}

func runReplay(_ path: String) {
    let made: (ManualSimClock) -> Sim = { Sim(clock: $0, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), canonStore: InMemoryCanonStore()) }
    guard DevReplay.run(path: path, makeSim: made, out: { print($0) }) != nil else { fail("jebsim: cannot replay \(path) (unreadable, or no start line)", code: 1) }
}

func runPlay(_ args: [String]) {
    var days: Int?, seed: UInt64?, creative = false
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--days": i += 1; days = i < args.count ? Int(args[i]) : nil; if days == nil || days! < 1 { usage() }
        case "--seed": i += 1; seed = i < args.count ? UInt64(args[i]) : nil; if seed == nil { usage() }
        case "--creative": creative = true
        default: usage()
        }
        i += 1
    }
    guard let days, let seed else { usage() }
    SimPlay.run(days: days, seed: seed, creative: creative, calendar: calendar, out: { print($0) })
}

func runCompare(_ before: String, _ after: String) {
    let read: (String) -> String = { path in
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("jebsim: cannot read \(path)", code: 2) }
        return text
    }
    switch SimCompare.compare(before: read(before), after: read(after)) {
    case .same: print("no change")
    case .changed(let lines): lines.forEach { print($0) }; exit(1)
    case .invalid(let why): fail("jebsim: cannot compare: \(why)", code: 2)
    }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "day":
    guard args.count == 2 else { usage() }
    if args[1].hasSuffix(".jsonl") { runReplay(args[1]) } else if args[1].hasSuffix(".json") { runScript(args[1]) } else { usage() }
case "play": runPlay(Array(args.dropFirst()))
case "compare":
    guard args.count == 3 else { usage() }
    runCompare(args[1], args[2])
default: usage()
}
