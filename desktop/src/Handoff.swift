// What an instance does when it sees a rebuilt binary, so a rebuild never leaves two successors running. Pure, so a test
// compiles it alone (desktop/tests/run-handoff-test.sh).

import Foundation

enum RebuildAction: Equatable { case ignore, start, replace }

/// waitingToTakeOver: this instance was started to take over and has not yet. successorPending: a successor this instance
/// started is still running and has not taken over. A waiting instance leaves the rebuild to the instance that started it;
/// one with a successor still pending replaces it; otherwise it starts a successor.
func rebuildAction(waitingToTakeOver: Bool, successorPending: Bool) -> RebuildAction {
    if waitingToTakeOver { return .ignore }
    return successorPending ? .replace : .start
}
