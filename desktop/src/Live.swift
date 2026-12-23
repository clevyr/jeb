// The band's motion tables and the frame clock the live record drives (the record itself, and its strict reading, is
// JebSim/Models/LiveRecord.swift): happenings' rest windows, how visits move, the truck's path.

import Foundation
import JebSim

let tickSeconds = 0.5

extension LiveRecord {
    // The band's frame clock (register.tsx snapshot): every tick while anything
    // moves, every second for the crawling tractor alone, else every 3 s.
    var restingEvent: Bool {
        guard let e = event else { return false }
        return restOf(id: e.id, t: e.t, dur: e.dur) != nil
    }
    var isCrawl: Bool { visit?.kind == "tractor" }
    var isMoving: Bool {
        truck != nil || dogRun > 0 || (event != nil && !restingEvent) || !fx.isEmpty || gated || weather != nil || stitch || star > 0
            || (visit != nil && !isCrawl && visit?.phase != "deal")
    }
    /// Seconds per band frame.
    var framePeriod: Double { isMoving ? tickSeconds : isCrawl ? 2 * tickSeconds : 6 * tickSeconds }
}

// ---- happenings: their rest windows (events.ts REST) ----

let eventRest: [String: [(Double, Double)]] = [
    "revenuer": [], "neighbor": [(0.5, 0.8)], "bear": [(0, 1)], "whistlepig": [(0, 1)], "mothman": [(0, 1)], "bugs": [(0, 1)],
    "bells": [(0, 1)], "storm": [], "fog": [(0, 1)], "turkeys": [], "parachute": [], "track": [(0, 1)], "hornworm": [(0, 1)],
    "applebutter": [(0, 1)], "bees": [(0, 1)], "sorghum": [(0, 1)], "ramps": [(0, 1)], "sang": [(0, 1)], "quilting": [(0, 1)], "drop": [(0, 1)],
]

/// The tick a happening's standing stretch began, or nil while it moves.
func restOf(id: String, t: Int, dur: Int) -> Int? {
    let p = Double(t) / Double(dur)
    guard let w = (eventRest[id] ?? []).first(where: { p >= $0.0 && p < $0.1 }) else { return nil }
    return Int((w.0 * Double(dur)).rounded(.up))
}

/// Mothman's eyes are hidden one sub-frame in eight after the opening (events.ts isMothHidden).
func isMothHidden(t: Int, dur: Int, v: Int) -> Bool {
    Double(t) / Double(dur) >= 0.2 && (v * 31 + (t / 6) * 17) % 8 == 0
}

// ---- visits: how they move (visits.ts VISIT_SPECS) ----

let visitSpecs: [String: (step: Int, reach: Int, every: Int)] = [
    "store": (2, 32, 1), "mill": (2, 32, 1), "tripper": (2, 32, 1), "mail": (2, 32, 1), "opal": (1, 20, 1), "tractor": (1, 60, 2),
]

/// Where a visit is between `from` and `stop` for progress `x` along its reach (visitAt).
func visitAt(kind: String, x: Double, from: Double, stop: Double) -> Double {
    from + (stop - from) * x / Double(visitSpecs[kind]?.reach ?? 32)
}

// ---- the truck (pixel-scene.ts truckPx) ----

let truckTicks = 16
let truckW = 42
func truckPx(_ t: Double, x0: Double) -> Double {
    let half = Double(truckTicks / 2), reach = x0 + Double(truckW)
    return t < half ? x0 - reach * t / half : -Double(truckW) + reach * (t - half) / half
}
