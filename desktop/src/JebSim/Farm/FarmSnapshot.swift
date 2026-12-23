// What the sessions and the day add up to on the farm. The "meaning half" (lanterns, live squares, the after-rain, the
// star, the chase, the lead, the story's line) is built here from the story's view and the shown records; the registered
// systems (SystemRegistry) then fill the rest (looks, day flags, festival tint, holidays, and whatever a table-backed
// system adds). Frame-clock fields (the stitch's clock, the star's clock, events, trucks) stay with the scene: the snapshot
// only names the session a clock is taken from.

import Foundation

public struct FarmSnapshot: Equatable {
    // The meaning half.
    public var lanterns = 0                // sessions other than the one he acts out here
    public var liveSquares: [String] = []  // each session's square, oldest first
    public var rainbow = false, wet = false, star = 0
    public var stitchToken: String?        // the first session with its stitch flash on
    public var starToken: String?          // the session holding the brightest star
    public var chasing = false             // his Blue is chasing the hen
    public var lead: String?               // the token of the record the one Jeb acts out here
    public var storyLine: String?          // the story's line, over the record's own

    // Filled by the registered systems.
    public var looks: [Look] = []
    public var day = DayFlags.none
    public var festivalTint = ""
    public var holidays: [String] = []
    public var extras: [String: [String]] = [:]  // a table-backed system's output, by system name

    public init() {}

    /// The meaning half from the story's view and the records on show. Sessions run oldest first, ties by token.
    public static func meaning(view v: StoryView, shown: [String: LiveRecord], isNight: Bool) -> FarmSnapshot {
        var s = FarmSnapshot()
        let ordered = shown.sorted { ($0.value.at, $0.key) < ($1.value.at, $1.key) }
        let acting = v.acting.flatMap { shown[$0] }
        s.lanterns = shown.count - (acting == nil ? 0 : 1)
        s.liveSquares = ordered.map { $0.value.live }
        for (token, r) in ordered {
            if r.stitch && s.stitchToken == nil { s.stitchToken = token }
            if r.rainbow { s.rainbow = true }
            if r.wet { s.wet = true }
            if r.star > s.star { s.star = r.star; s.starToken = token }
        }
        if let r = acting, let token = v.acting {
            s.lead = token
            if r.act == "chase" && r.pose == "none" && r.mood != "working" && r.truck == nil && !isNight { s.chasing = true }
        }
        s.storyLine = v.line
        return s
    }
}
