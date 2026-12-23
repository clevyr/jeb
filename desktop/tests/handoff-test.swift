// Checks rebuildAction (desktop/src/Handoff.swift). Compiled with that file alone by run-handoff-test.sh.

import Foundation

var failures = 0
func check(_ name: String, _ got: RebuildAction, _ want: RebuildAction) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got), want \(want)"); failures += 1 }
}

check("settled, no successor: start", rebuildAction(waitingToTakeOver: false, successorPending: false), .start)
check("settled, successor pending: replace", rebuildAction(waitingToTakeOver: false, successorPending: true), .replace)
check("waiting, no successor: ignore", rebuildAction(waitingToTakeOver: true, successorPending: false), .ignore)
check("waiting, successor pending: ignore", rebuildAction(waitingToTakeOver: true, successorPending: true), .ignore)

exit(failures == 0 ? 0 : 1)
