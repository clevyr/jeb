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
exit(failed ? 1 : 0)
