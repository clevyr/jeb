// What the time since the app was last seen is worth (docs/design/story-engine.md chunk 3.11): nothing, a chapter planned at points
// spread across the gap, or one summary beat for a long absence. Pure: the caller passes both times. Foundation only.

import Foundation

public enum CatchUp: Equatable {
    case nothing
    /// The times the local director plans at, oldest first.
    case chapter([Date])
    case summary

    public static func decide(from: Date, to: Date) -> CatchUp {
        let gap = to.timeIntervalSince(from)
        if gap < Limits.catchUpGap { return .nothing }
        if gap > Limits.catchUpSummaryOver { return .summary }
        let parts = Double(Limits.catchUpPoints + 1)
        return .chapter((1...Limits.catchUpPoints).map { from.addingTimeInterval(gap * Double($0) / parts) })
    }
}
