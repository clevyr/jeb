// Smoke test for the JebSim module, linked as a library: a manual clock fires wakes in time order. Real clock tests come later.
import Foundation
import JebSim

var failed = false
func check(_ name: String, _ ok: Bool) {
    print("\(ok ? "PASS" : "FAIL")  \(name)")
    if !ok { failed = true }
}

let t0 = Date(timeIntervalSince1970: 1_780_000_000)
let clock = ManualSimClock(now: t0)
var order: [String] = []
clock.schedule(at: t0 + 20, key: "b") { order.append("b") }
clock.schedule(at: t0 + 10, key: "a") { order.append("a") }
clock.advance(to: t0 + 30)
check("S1 ManualSimClock fires two wakes in time order and moves now", order == ["a", "b"] && clock.now == t0 + 30)

// C1: wakes at the same `at` fire by sequence; a keyed reschedule replaces the old wake. Observes the fired-id list.
do {
    let c = ManualSimClock(now: t0)
    var ids: [String] = []
    c.schedule(at: t0 + 5, lane: .sim, key: nil) { ids.append("first") }
    c.schedule(at: t0 + 5, lane: .sim, key: "k") { ids.append("old") }
    c.schedule(at: t0 + 5, lane: .sim, key: nil) { ids.append("third") }
    c.schedule(at: t0 + 5, lane: .sim, key: "k") { ids.append("new") } // replaces "old", and sorts after "third"
    c.advance(to: t0 + 5)
    check("C1 same-time wakes fire by sequence and a keyed reschedule replaces the old wake", ids == ["first", "third", "new"])
    let t = c.schedule(at: t0 + 9, lane: .sim, key: nil) { ids.append("cancelled") }
    c.cancel(t)
    c.advance(to: t0 + 20)
    check("C1 cancel by token", ids == ["first", "third", "new"])
    // The same key in two lanes is two wakes.
    let d = ManualSimClock(now: t0)
    var seen: [String] = []
    d.schedule(at: t0 + 1, lane: .sim, key: "k") { seen.append("sim") }
    d.schedule(at: t0 + 1, lane: .stage("a"), key: "k") { seen.append("stage") }
    d.advance(to: t0 + 1)
    check("C1 a key is per lane", seen == ["sim", "stage"])
}

// C2: a stage wake 10 s out, its lane paused for 30 s and resumed, fires 10 s after the resume; a sim wake is unaffected.
do {
    let c = ManualSimClock(now: t0)
    let lane = SimLane.stage("s1")
    var fires: [(String, TimeInterval)] = []
    func note(_ n: String) { fires.append((n, c.now.timeIntervalSince(t0))) }
    c.schedule(at: t0 + 10, lane: lane, key: nil) { note("stage") }
    c.schedule(at: t0 + 12, lane: .sim, key: nil) { note("sim") }
    c.pause(lane)
    c.advance(to: t0 + 30)
    c.resume(lane)
    c.advance(to: t0 + 100)
    check("C2 a stage wake paused 30 s fires 10 s after resume, the sim wake on time",
          fires.map(\.0) == ["sim", "stage"] && fires.map(\.1) == [12, 40])
    // Paused part-way: 4 s run, 30 s paused, the 6 s left run after the resume. A wake set while paused counts from the resume.
    let e = ManualSimClock(now: t0)
    var at: [TimeInterval] = []
    e.schedule(at: t0 + 10, lane: lane, key: nil) { at.append(e.now.timeIntervalSince(t0)) }
    e.advance(to: t0 + 4)
    e.pause(lane)
    e.advance(to: t0 + 34)
    e.schedule(after: 5, lane: lane, key: nil) { at.append(e.now.timeIntervalSince(t0)) }
    check("C2 nothing in a paused lane is due", e.nextWake == nil && at.isEmpty)
    e.resume(lane)
    e.advance(to: t0 + 100)
    check("C2 remaining time is frozen, and a wake set while paused waits its full time after the resume", at == [39, 40])
    var s = ManualSimClock(now: t0)
    s.pause(.sim)
    var simFired = false
    s.schedule(at: t0 + 1, lane: .sim, key: nil) { simFired = true }
    s.advance(to: t0 + 2)
    check("C2 the sim lane cannot be paused", simFired)
    s = ManualSimClock(now: t0)
}

// C3: a recurring wake keeps its phase. A sim-lane one fires on its grid (phase 5, every 10: 5, 15, 25...) however the
// clock is driven. A stage-lane one keeps the grid in lane time: a 30 s pause moves every later fire by exactly 30 s.
do {
    let c = ManualSimClock(now: t0)
    var simAt: [TimeInterval] = [], stageAt: [TimeInterval] = []
    let lane = SimLane.stage("s2")
    c.recurring(every: 10, lane: .sim, phase: 5) { simAt.append(c.now.timeIntervalSince(t0)) }
    c.recurring(every: 10, lane: lane, phase: 5) { stageAt.append(c.now.timeIntervalSince(t0)) }
    c.advance(to: t0 + 22)
    c.pause(lane)
    c.advance(to: t0 + 52)
    c.resume(lane)
    c.advance(to: t0 + 80)
    check("C3 a sim recurring wake keeps its grid across a stage pause", simAt == [5, 15, 25, 35, 45, 55, 65, 75])
    check("C3 a stage recurring wake keeps its grid in lane time: later fires shift by the pause", stageAt == [5, 15, 55, 65, 75])
    let t = c.recurring(every: 10, lane: .sim, phase: 10) { simAt.append(-1) }
    c.cancel(t)
    c.advance(to: t0 + 200)
    check("C3 a cancelled recurring wake stops", !simAt.contains(-1))
}

exit(failed ? 1 : 0)
