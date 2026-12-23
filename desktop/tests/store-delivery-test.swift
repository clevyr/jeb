// Checks what a store read passes on while paused (desktop/src/StoreDelivery.swift). Compiled with that file alone by run-store-delivery-test.sh.

import Foundation

var failures = 0
func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got), want \(want)"); failures += 1 }
}

let none = StoreChange()
let live = StoreChange(live: true)

check("running: apply", storeAccess(pauseReason: nil), .apply)
check("idle: apply", storeAccess(pauseReason: "idle"), .apply)
check("covered: hold", storeAccess(pauseReason: "covered"), .hold)
check("locked: hold", storeAccess(pauseReason: "locked"), .hold)
check("asleep: hold", storeAccess(pauseReason: "asleep"), .hold)
check("by hand: hold", storeAccess(pauseReason: "by you"), .hold)
check("migrating: skip", storeAccess(pauseReason: "upgrading data"), .skip)
check("forced: skip", storeAccess(pauseReason: "forced"), .skip)

do {
    var h = StoreHold()
    check("running: passed straight on", h.take(live, access: .apply), StoreDelivery(sessions: true, scene: live))
    check("running: nothing held", h.held, none)
}
do {
    var h = StoreHold()
    check("held: sessions told, scene waits", h.take(live, access: .hold), StoreDelivery(sessions: true, scene: none))
    check("held: a later change adds up", h.take(StoreChange(farm: true), access: .hold), StoreDelivery())
    check("held: both kept", h.held, StoreChange(farm: true, live: true))
    check("resume, nothing new: held changes applied, sessions not told again", h.take(none, access: .apply),
          StoreDelivery(sessions: false, scene: StoreChange(farm: true, live: true)))
    check("resume: nothing left", h.held, none)
}
do {
    var h = StoreHold()
    _ = h.take(StoreChange(areas: true), access: .hold)
    check("resume with a new change: merged with the held one", h.take(live, access: .apply),
          StoreDelivery(sessions: true, scene: StoreChange(live: true, areas: true)))
}

check("covered to running: read", resumeRead(from: "covered", to: nil, pending: true), true)
check("covered to idle: read", resumeRead(from: "covered", to: "idle", pending: true), true)
check("migration to idle: read", resumeRead(from: "upgrading data", to: "idle", pending: true), true)
check("idle to running: already read", resumeRead(from: "idle", to: nil, pending: true), false)
check("still idle: no second dispatch", resumeRead(from: "idle", to: "idle", pending: true), false)
check("covered to locked: still held", resumeRead(from: "covered", to: "locked", pending: true), false)
check("nothing pending: no read", resumeRead(from: "covered", to: nil, pending: false), false)

exit(failures == 0 ? 0 : 1)
