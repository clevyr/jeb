// D2: the dev recorder and its replay (desktop/src/DevRecord.swift, compiled with -D JEB_DEV_BUILD by run-devrecord-test.sh).
// argv[1] is a temp folder; every home used here is under it. The installed home is only ever compared by path, never opened.
// `devrecord-test --replay <file>` only prints the replay of a recording (the runner runs it under both hashing modes and compares).
import Foundation
import JebSim

var failed = 0
func check(_ name: String, _ ok: Bool) { print("\(ok ? "PASS" : "FAIL")  \(name)"); if !ok { failed += 1 } }
func mode(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? NSNumber)?.intValue ?? -1 }
func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
func size(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.intValue ?? -1 }

struct Fit30: TextFit { func lines(_ s: String) -> [String] { bubbleLines(s, chars: 30) } }
var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "UTC")!

func makeSim(_ clock: ManualSimClock) -> Sim {
    Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), currentsSeed: 0x4A45_4253, canonStore: InMemoryCanonStore())
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--replay" {
    exit(DevReplay.run(path: CommandLine.arguments[2], makeSim: makeSim, out: { print($0) }) == nil ? 1 : 0)
}

let tmp = CommandLine.arguments[1]
let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10, minute: 0))!   // a Monday
let gate = ["JEB_DEV": "1", "JEB_RECORD": "1"]
func folder(_ name: String) -> String {
    let p = tmp + "/" + name
    try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
    return p
}
func recorder(_ home: String, env: [String: String] = gate, bundleID: String? = nil, installed: [String] = [], stamp: String = "t", maxBytes: Int = DevRecord.maxBytes,
              now: @escaping () -> Date = { t0 }) -> DevRecord? {
    DevRecord(home: home, env: env, now: now, timeZone: cal.timeZone, bundleID: bundleID, installed: installed, stamp: stamp, maxBytes: maxBytes)
}

// the gate
let off = folder("off")
check("D2 without JEB_RECORD the recorder is off and no file or folder is made", recorder(off, env: ["JEB_DEV": "1"]) == nil && !exists(off + "/dev-record"))
check("D2 without JEB_DEV it is off", recorder(off, env: ["JEB_RECORD": "1"]) == nil && !exists(off + "/dev-record"))
check("D2 JEB_RECORD=0 is off", recorder(off, env: ["JEB_DEV": "1", "JEB_RECORD": "0"]) == nil && !exists(off + "/dev-record"))
check("D2 an app bundle (a bundle id) is refused", recorder(off, bundleID: "com.example.app") == nil && !exists(off + "/dev-record"))
let fake = folder("installed")
check("D2 an installed home is refused (compared by path; nothing is made)", recorder(fake, installed: [fake]) == nil && !exists(fake + "/dev-record"))
check("D2 a home that is not a folder is refused", recorder(tmp + "/no-such-folder") == nil)

// the file
let home = folder("on")
var rec = recorder(home)
check("D2 JEB_DEV=1 and JEB_RECORD=1 open a recording", rec != nil)
let file = home + "/dev-record/t.jsonl"
check("D2 the recording is <home>/dev-record/<stamp>.jsonl", rec?.path == file && exists(file))
check("D2 the folder is 0700 and the file 0600", mode(home + "/dev-record") == 0o700 && mode(file) == 0o600)
let second = recorder(home)
check("D2 a second recording with the same stamp gets its own file", second != nil && second?.path != file && exists(second?.path ?? ""))
rec = nil
let startLine = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
check("D2 the file starts with a start line holding the sim time and the zone", startLine == "{\"k\":\"start\",\"t\":\(Int(t0.timeIntervalSince1970 * 1000)),\"tz\":\"\(cal.timeZone.identifier)\",\"v\":1}\n")

// the size cap: nothing more is written once a line would pass it
let capHome = folder("cap")
let capped = recorder(capHome, maxBytes: 400)
for _ in 0..<50 { capped?.minute(at: t0) }
let sizeAtCap = size(capHome + "/dev-record/t.jsonl")
check("D2 past the size cap the file stops growing and stays within it", capped?.isFull == true && sizeAtCap <= 400 && sizeAtCap > 100)
capped?.minute(at: t0)
capped?.plan(slot: "am", at: t0)
check("D2 a later event after the cap writes nothing", size(capHome + "/dev-record/t.jsonl") == sizeAtCap)

// a reply entry written from a DirectorReply reads back to the same reply (place, crowd, kit, plant and target kept)
let kitText = "{\"build\":\"stocky\",\"form\":\"person\",\"hat\":\"brim\",\"main\":\"denim\",\"rests\":\"ground\",\"size\":\"m\",\"trim\":\"wood\"}"
let kit = Kit.parse(kitText)
check("D2 the sample kit reads", kit != nil)
let full = DirectorReply(id: "a0123456789ab", summary: "A tinker turns up on the road.", thread: .open("the road"),
                         newcomers: [DirectorNewcomer(ref: "n1", role: .figure, kind: "tinker", trait: "mends carts", kit: kit), DirectorNewcomer(ref: "n2", role: .place, kind: "ford", trait: "cold")],
                         beats: [DirectorBeat(kind: .meet, cue: .arrive, line: "A tinker rolls up behind Jeb.", short: "Tinker here.", who: ["n1"], place: "n2", crowd: 2),
                                 DirectorBeat(kind: .moment, cue: .road, line: "Jeb waves.", short: "Wave.", who: ["n1"])],
                         departs: ["e0123456789ab"], interpretations: [DirectorInterpretation(current: "busy", gist: "a busy stretch")],
                         plants: [DirectorPlant(dueDays: 2, kind: "mood", payload: "{\"mood\":\"curious\"}", target: "n1"), DirectorPlant(dueDays: 1, kind: "note", payload: "{}", target: nil)],
                         wants: ["rain"])
let closing = DirectorReply(id: "a0123456789ac", summary: "Quiet.", thread: .close, newcomers: [], beats: [DirectorBeat(kind: .moment, cue: .home, line: "Quiet.", short: "Quiet.", who: [])],
                            departs: [], interpretations: [], plants: [], wants: [])
for r in [full, closing] {
    let back = DevRecord.entry(of: r).flatMap { StoryReply.entry($0) }
    check("D2 a reply \(r.id) written as a ring entry reads back equal", back == .reply(r))
}

// D2: drive a Sim through a scripted sequence while recording it, then replay the file: the same lines, byte for byte
func ms(_ d: Date) -> Double { (d.timeIntervalSince1970 * 1000).rounded() }
let driveHome = folder("drive")
let clock = ManualSimClock(now: t0, calendar: cal)
let sim = makeSim(clock)
var original: [String] = []
let stepper = DevReplay.Stepper(clock: clock, sim: sim, out: { original.append($0) })
let driver = recorder(driveHome, now: { clock.now })
check("D2 the driving run opens a recording", driver != nil)

func advance(to target: Date) {   // the test's own stepping, not the replay's
    while let w = clock.nextWake, w <= target { clock.advanceToNextWake(); stepper.step("wake") }
    if target > clock.now { clock.now = target }
}
func liveBytes(_ pose: String, ago: Double = 0, said: String? = nil, area: String? = "a1b2c3d4") -> Data {
    var d: [String: Any] = ["v": 1, "at": ms(clock.now) - ago * 1000, "frame": 12, "pose": pose, "mood": "working", "busy": true]
    if let area { d["area"] = area }
    if let said { d["line"] = said; d["saidAt"] = ms(clock.now) }
    return (try? JSONSerialization.data(withJSONObject: d)) ?? Data()
}
let areaObject: [String: Any] = ["a1b2c3d4": ["v": 1, "made": "offline", "day": "2026-12-14", "seen": "2026-12-14", "name": "New Hollow", "terrain": "creek", "palette": "moss",
    "weather": "fog", "mood": "gold", "motif": "bird", "props": ["lantern", "birdhouse", "puddle"], "lore": ["Plain test lore one.", "Plain test lore two."],
    "beats": [["line": "Test beat one.", "prop": "lantern", "zone": "yard"], ["line": "Test beat two.", "prop": NSNull(), "zone": "porch"], ["line": "Test beat three.", "prop": "cloud", "zone": "sky"]]]]
let areaBytes = (try? JSONSerialization.data(withJSONObject: areaObject)) ?? Data()
func ingestLive(_ slices: [String: Data], shift: Double, tag: String) {
    driver?.live(slices, shift: shift)
    var records: [String: LiveRecord] = [:]
    for (token, bytes) in slices {
        if let o = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any], let r = LiveRecord(o) { records[token] = r.shifted(by: shift) }
    }
    sim.ingest(.live(records))
    stepper.step(tag)
}

stepper.step("start")
advance(to: t0.addingTimeInterval(60))
driver?.areas(areaBytes)
sim.ingest(.areas(readAreas(areaObject)))
stepper.step("areas")
ingestLive(["aa11": liveBytes("edit"), "bb22": liveBytes("read", ago: 30, said: "Plowing on.")], shift: 0, tag: "live")
advance(to: t0.addingTimeInterval(11 * 60))
ingestLive(["aa11": liveBytes("write", ago: 20), "bb22": liveBytes("web", ago: 200), "cc33": liveBytes("think", area: nil)], shift: 600, tag: "live")
let signal = Signal(kind: .connector, source: .slack, count: 5, at: clock.now)
driver?.signal(signal)
sim.ingest(.signal(signal))
stepper.step("signal")
advance(to: t0.addingTimeInterval(20 * 60))
driver?.minute()
sim.ingest(.minute)
stepper.step("minute")
guard let ringEntry = (try? JSONSerialization.jsonObject(with: Data("{\"beats\":[{\"cue\":\"arrive\",\"kind\":\"meet\",\"line\":\"A tinker with a squeaky cart rolls up behind Jeb.\",\"short\":\"Squeaky cart here.\",\"who\":[\"n1\"]}],\"departs\":[],\"id\":\"a0123456789ab\",\"interpretations\":[],\"newcomers\":[{\"kind\":\"tinker\",\"kit\":\(kitText),\"ref\":\"n1\",\"role\":\"figure\",\"trait\":\"mends anything but his own cart\"}],\"plants\":[],\"summary\":\"A tinker turns up on the road.\",\"thread\":null,\"v\":1,\"wants\":[]}".utf8))) as? [String: Any],
      case .reply(let reply)? = StoryReply.entry(ringEntry) else { print("FAIL  D2 the sample reply does not parse"); exit(1) }
driver?.reply(reply)
let applied = sim.applyReply(reply, slackHit: { _ in false })
stepper.step("reply \(reply.id)")
check("D2 the scripted reply is admitted by the sim", applied.admitted.count == 1 && applied.created.count == 1)
driver?.plan(slot: "am")
sim.planLocal(slot: "am")
stepper.step("plan am")
advance(to: t0.addingTimeInterval(45 * 60))
driver?.skip(by: 3 * 3600)
clock.skip(by: 3 * 3600)
stepper.step("skip")
ingestLive(["aa11": liveBytes("edit"), "dd44": liveBytes("draft", said: "Back at it.")], shift: 3 * 3600, tag: "live")
advance(to: clock.now.addingTimeInterval(30 * 60))
driver?.plan(slot: "pm")
sim.planLocal(slot: "pm")
stepper.step("plan pm")
advance(to: clock.now.addingTimeInterval(2 * 3600))
stepper.step("end")
let recordedFile = driver?.path ?? ""
let lineKinds = ((try? String(contentsOfFile: recordedFile, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { l in
    ((try? JSONSerialization.jsonObject(with: Data(l.utf8))) as? [String: Any])?["k"] as? String
}
check("D2 the recording holds every event kind", Set(lineKinds) == ["start", "live", "areas", "signal", "minute", "plan", "reply", "skip"])
check("D2 the scripted run printed a real day (many lines, with story changes)", original.count > 12 && original.contains { $0.contains(" * ") })

var replayed: [String] = []
let count = DevReplay.run(path: recordedFile, makeSim: makeSim, out: { replayed.append($0) })
check("D2 the replay applies the recorded events", count == lineKinds.count - 1)
// the replay's lines are the original's, less the "start" and "end" lines the driver printed by hand
let expected = original.filter { !$0.contains(" start ") && !$0.contains(" end ") }
check("D2 replaying the file gives the original run's snapshot lines, byte for byte", replayed == expected)
if replayed != expected {
    for (a, b) in zip(replayed, expected) where a != b { print("  replay:   \(a)\n  original: \(b)"); break }
    print("  replay \(replayed.count) lines, original \(expected.count)")
}
try? (expected.joined(separator: "\n") + "\n").write(toFile: tmp + "/d2-expected.txt", atomically: true, encoding: .utf8)
try? FileManager.default.copyItem(atPath: recordedFile, toPath: tmp + "/d2.jsonl")

// a line that does not read is skipped, and a file with no start line is not replayed
let junk = tmp + "/junk.jsonl"
let lines = ((try? String(contentsOfFile: recordedFile, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
try? ([lines[0], "not json", "{\"k\":\"nope\",\"t\":1}", "{\"k\":\"minute\"}"] + Array(lines.dropFirst())).joined(separator: "\n").write(toFile: junk, atomically: true, encoding: .utf8)
var again: [String] = []
check("D2 a line that is not an event is skipped, the rest replay the same", DevReplay.run(path: junk, makeSim: makeSim, out: { again.append($0) }) == lineKinds.count - 1 && again == replayed)
try? "{\"k\":\"minute\",\"t\":1}\n".write(toFile: tmp + "/nostart.jsonl", atomically: true, encoding: .utf8)
check("D2 a file with no start line is not replayed", DevReplay.run(path: tmp + "/nostart.jsonl", makeSim: makeSim, out: { _ in }) == nil && DevReplay.run(path: tmp + "/missing.jsonl", makeSim: makeSim, out: { _ in }) == nil)

exit(failed == 0 ? 0 : 1)
