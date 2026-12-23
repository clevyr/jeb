// Chunk 3.14 tests for the dev time skip (K1 to K5 and K9 on the clocks and live records, T1 to T3 on the TimeSkip planner), compiled with jebsim-test.swift by
// run-jebsim-test.sh. main.swift calls runSkipTests. K1 to K4 drive a real SystemSimClock on the main run loop for a fraction of a second.
import Foundation
import JebSim

func runSkipTests(_ check: (String, Bool) -> Void) {
    func spin(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    // K1: the skew moves `now` forward and only forward; a clock restored with a saved skew starts ahead.
    let k = SystemSimClock(fixed: nil)
    k.skip(by: 3600)
    k.skip(by: -500)
    k.skip(by: 0)
    let ahead = k.now.timeIntervalSince(Date())
    check("K1 skip(by: 1h) puts now an hour ahead; a negative or zero skip is ignored", k.skew == 3600 && abs(ahead - 3600) < 1)
    let restored = SystemSimClock(fixed: nil, skew: 7200)
    check("K1 a clock made with a saved skew of 2h starts 2h ahead", restored.skew == 7200 && abs(restored.now.timeIntervalSince(Date()) - 7200) < 1)

    // K2: a sim one-shot two hours out fires right after a two-hour skip; a stage wake two hours out does not move.
    let c = SystemSimClock(fixed: nil)
    var fired: [String] = []
    c.schedule(at: c.now.addingTimeInterval(7200), lane: .sim, key: "story") { fired.append("sim") }
    c.schedule(after: 7200, lane: .stage("s1"), key: nil) { fired.append("stage") }
    c.schedule(at: c.now.addingTimeInterval(9000), lane: .sim, key: "later") { fired.append("later") }
    spin(0.1)
    let before = fired
    c.skip(by: 7200)
    spin(0.3)
    check("K2 a sim wake 2h out fires after skip(by: 2h), a sim wake 2.5h out and a stage wake 2h out do not",
          before.isEmpty && fired == ["sim"])

    // K3: a recurring sim wake (every 60 s) fires once after a long skip, not once per missed minute.
    let r = SystemSimClock(fixed: nil)
    var ticks = 0
    r.recurring(every: 60, lane: .sim, phase: 60) { ticks += 1 }
    r.skip(by: 3 * 3600)
    spin(0.4)
    check("K3 a minute tick fires once after a 3h skip (missed minutes are skipped, never doubled)", ticks == 1)

    // K4: a sim wake scheduled after a skip is placed in sim time: one second ahead of the skewed now fires about a second later.
    let s = SystemSimClock(fixed: nil)
    s.skip(by: 86400)
    var late = false
    s.schedule(at: s.now.addingTimeInterval(0.3), lane: .sim, key: "soon") { late = true }
    spin(0.1)
    let early = late
    spin(0.5)
    check("K4 after a day's skip, a sim wake 0.3 s past the skewed now waits about 0.3 s, not a day", !early && late)

    // K5: the manual clock's skip is an advance: due wakes fire in order and now moves.
    let t0 = Date(timeIntervalSince1970: 1_780_000_000)
    let m = ManualSimClock(now: t0)
    var order: [String] = []
    m.schedule(at: t0.addingTimeInterval(100), lane: .sim, key: "a") { order.append("a") }
    m.schedule(at: t0.addingTimeInterval(50), lane: .sim, key: "b") { order.append("b") }
    m.schedule(at: t0.addingTimeInterval(500), lane: .sim, key: "c") { order.append("c") }
    m.skip(by: 200)
    m.skip(by: -100)
    check("K5 ManualSimClock.skip(by: 200) fires the two due wakes in time order and moves now; a negative skip is ignored",
          order == ["b", "a"] && m.now == t0.addingTimeInterval(200))

    // T1 to T3: the planner on a fixed calendar. 2026-12-16 is a Wednesday; working hours 9 to 17 give slots at 11:40 and 14:20.
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    func at(_ d: Int, _ h: Int, _ mi: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: mi))! }
    let hours = (start: 9, end: 17)
    let wed8 = at(16, 8)
    check("T1 hours(3) is three hours on", TimeSkip.target(.hours(3), now: wed8, calendar: cal, hours: hours) == at(16, 11))
    check("T1 next slot before the window is today's am slot (11:40)",
          TimeSkip.target(.nextSlot, now: wed8, calendar: cal, hours: hours) == at(16, 11, 40))
    check("T1 next slot between the slots is today's pm slot (14:20)",
          TimeSkip.target(.nextSlot, now: at(16, 12), calendar: cal, hours: hours) == at(16, 14, 20))
    check("T1 next slot on a Friday evening skips the weekend to Monday's am slot",
          TimeSkip.target(.nextSlot, now: at(18, 18), calendar: cal, hours: hours) == at(21, 11, 40))
    check("T1 next slot honours today's early first activity (window 7 to 17: am slot at 10:20)",
          TimeSkip.target(.nextSlot, now: at(16, 8), calendar: cal, hours: hours, first: at(16, 7), last: nil) == at(16, 10, 20))
    check("T1 next morning before the window is today's start; after it, the next working day's start",
          TimeSkip.target(.nextMorning, now: wed8, calendar: cal, hours: hours) == at(16, 9)
          && TimeSkip.target(.nextMorning, now: at(18, 10), calendar: cal, hours: hours) == at(21, 9))

    let stops = TimeSkip.stops(from: at(16, 12), to: at(17, 12), calendar: cal, hours: hours)
    check("T2 stops from Wed noon to Thu noon: Wed pm slot, midnight, Thu am slot, then the target, in order",
          stops == [at(16, 14, 20), at(17, 0), at(17, 11, 40), at(17, 12)])
    let none = TimeSkip.stops(from: at(16, 12), to: at(16, 13), calendar: cal, hours: hours)
    check("T2 a skip that passes no slot and no midnight has one stop, the target", none == [at(16, 13)])
    check("T3 a target on a slot is not listed twice, and a target not after now gives no stops",
          TimeSkip.stops(from: at(16, 12), to: at(16, 14, 20), calendar: cal, hours: hours) == [at(16, 14, 20)]
          && TimeSkip.stops(from: at(16, 12), to: at(16, 12), calendar: cal, hours: hours).isEmpty)

    // K9: a live record written on the wall clock is stale at a skewed now; shifted by the skew it shows (and talks) again, and only its
    // two wall-clock fields (at, saidAt) move.
    let wall = Date(timeIntervalSince1970: 1_800_000_000)
    let rec = LiveRecord(["v": 1, "at": wall.timeIntervalSince1970 * 1000, "frame": 3, "line": "howdy", "saidAt": wall.timeIntervalSince1970 * 1000])!
    let skewed = wall.addingTimeInterval(3 * 3600)
    let moved = rec.shifted(by: 3 * 3600)
    var back = moved
    back.at = rec.at; back.saidAt = rec.saidAt
    check("K9 a record shifted by a 3h skew is current and talking at the skewed now, the unshifted one is not, and nothing else moves",
          rec.isCurrent(now: wall) && !rec.isCurrent(now: skewed) && moved.isCurrent(now: skewed) && moved.isTalking(now: skewed)
          && back == rec && rec.shifted(by: 0) == rec)

    // K10 to K13: the dev canon log's lines (CanonDiff), on a fixed calendar so the clock times do not depend on the machine.
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let c0 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
    let ent = CanonEntity(id: "e0000000000a1", role: .figure, name: "Mabel", kind: "peddler", trait: "chatty", look: "hat", origin: .director, state: .new, madeAt: c0, seenAt: c0)
    var seen = ent
    seen.seenAt = c0.addingTimeInterval(600); seen.daysSeen = 2
    var here = ent
    here.state = .here
    var gone = ent
    gone.state = .gone
    var anchored = ent
    anchored.anchor = true
    check("K10 a new entity logs its role, name, kind and origin; a state change logs old to new; gone logs a removal",
          CanonDiff.entity(old: nil, new: ent) == "sim: + entity e0000000000a1 figure \"Mabel\" (peddler, director)"
          && CanonDiff.entity(old: ent, new: here) == "sim: ~ entity e0000000000a1 \"Mabel\" state new→here"
          && CanonDiff.entity(old: here, new: gone) == "sim: - entity e0000000000a1 \"Mabel\" gone"
          && CanonDiff.entity(old: ent, new: anchored) == "sim: ~ entity e0000000000a1 \"Mabel\" anchor false→true")
    check("K10 a seenAt and daysSeen bump alone logs nothing", CanonDiff.entity(old: ent, new: seen) == nil)

    let beat = StoryBeat(id: "b0000000000b1", day: "2027-01-15", at: c0.addingTimeInterval(1800), duration: 60, kind: .meet, who: ["e0000000000a1", "e0000000000a2"],
                         cue: .road, line: "Howdy there.", short: "Howdy", author: .haiku)
    var shown = beat
    shown.state = .shown
    check("K11 a new beat logs its day, local time, kind, who, short line and author; a state change logs old to new",
          CanonDiff.beat(old: nil, new: beat, calendar: utc) == "sim: + beat b0000000000b1 2027-01-15 08:30 meet who=[e0000000000a1,e0000000000a2] \"Howdy\" (haiku)"
          && CanonDiff.beat(old: beat, new: shown, calendar: utc) == "sim: ~ beat b0000000000b1 planned→shown")
    var east = Calendar(identifier: .gregorian)
    east.timeZone = TimeZone(identifier: "America/New_York")!
    check("K11 the beat time is in the calendar's zone", CanonDiff.beat(old: nil, new: beat, calendar: east)?.contains("2027-01-15 03:30") == true)

    let plant = Plant(id: "p0000000000c1", author: .local, madeAt: c0, dueFrom: c0.addingTimeInterval(86_400), dueTo: c0.addingTimeInterval(2 * 86_400), kind: "visit", targetEntity: nil, payload: "{}")
    var sprouted = plant
    sprouted.state = .sprouted
    let interp = Interpretation(id: "i0000000000d1", currentID: "c0000000000e1", entityID: nil, gist: "a quiet week", author: .haiku, at: c0, expiresAt: c0.addingTimeInterval(14 * 86_400))
    check("K12 a new plant logs its kind, target (or a dash) and due day; a state change logs old to new",
          CanonDiff.plant(old: nil, new: plant, calendar: utc) == "sim: + plant p0000000000c1 visit target=- due 2027-01-16"
          && CanonDiff.plant(old: plant, new: sprouted, calendar: utc) == "sim: ~ plant p0000000000c1 hidden→sprouted")
    check("K12 a new interpretation logs its current and gist; a save of an existing one logs nothing",
          CanonDiff.interpretation(old: nil, new: interp) == "sim: + interpretation i0000000000d1 c0000000000e1 \"a quiet week\""
          && CanonDiff.interpretation(old: interp, new: interp) == nil)

    check("K13 a save that changes nothing logs nothing, for each kind",
          CanonDiff.entity(old: ent, new: ent) == nil && CanonDiff.beat(old: beat, new: beat, calendar: utc) == nil
          && CanonDiff.plant(old: plant, new: plant, calendar: utc) == nil)
}
