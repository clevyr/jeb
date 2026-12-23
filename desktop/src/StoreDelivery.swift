// What a store read may do while the app is paused, and the scene changes held back until it resumes. Pure, so a test compiles it
// alone (desktop/tests/run-store-delivery-test.sh). main.swift storeChanged and updatePause ask it.

import Foundation

/// apply: read the store and pass everything on. hold: read it and run the story and Slack callbacks, but keep the scene changes for
/// later (covered, locked, asleep or paused by hand). skip: do not read it (a world.db migration, or the measuring-only forced pause).
enum StoreAccess: Equatable { case apply, hold, skip }

func storeAccess(pauseReason: String?) -> StoreAccess {
    switch pauseReason {
    case nil, "idle": return .apply
    case "upgrading data", "forced": return .skip
    default: return .hold
    }
}

/// Which parts of the store changed (Store.refresh).
struct StoreChange: Equatable {
    var farm = false, live = false, areas = false
    var any: Bool { farm || live || areas }
}

/// What to pass on after one read: `sessions` for the activity and Slack session callbacks (a held change is not delivered to them
/// twice), `scene` for the sim and the scenes (with everything held before it).
struct StoreDelivery: Equatable {
    var sessions = false
    var scene = StoreChange()
}

struct StoreHold {
    private(set) var held = StoreChange()

    mutating func take(_ changed: StoreChange, access: StoreAccess) -> StoreDelivery {
        guard access != .skip else { return StoreDelivery() }
        // Store.refresh reports a change once, so what is held is remembered here.
        let all = StoreChange(farm: held.farm || changed.farm, live: held.live || changed.live, areas: held.areas || changed.areas)
        held = access == .hold ? all : StoreChange()
        return StoreDelivery(sessions: changed.live, scene: access == .apply ? all : StoreChange())
    }
}

/// Whether work left over from a pause is read now: when the pause reason moves from one that keeps the scenes waiting to one that
/// does not (running, or idle: idle reads and applies, and applying a change is what ends it).
func resumeRead(from: String?, to: String?, pending: Bool) -> Bool {
    pending && storeAccess(pauseReason: from) != .apply && storeAccess(pauseReason: to) == .apply
}
