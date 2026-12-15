// The single admission check for every story proposal, whoever made it (docs/design/story-engine.md 7, chunk 3.5). Pure: the
// clock, the live cast and the Stage's TextFit come in through the context. A proposal's origin is carried and never read.

import Foundation

public enum BeatKind: String {
    case farewell, meet, thread, moment, setpiece, teaser, `return`
}

/// Where a beat is placed.
public enum Cue: String {
    case road, arrive
}

public enum ProposalOrigin {
    case haiku, local, addon
}

public struct BeatProposal {
    public let id: String
    public let kind: BeatKind
    /// Entity ids.
    public let who: [String]
    public let cue: Cue
    public let at: Date
    public let duration: TimeInterval
    /// The full line (140 or fewer).
    public let line: String
    /// The bubble line (48 or fewer).
    public let short: String
    public let look: String?
    public let crowd: Int
    public let origin: ProposalOrigin
    public init(id: String, kind: BeatKind, who: [String], cue: Cue, at: Date, duration: TimeInterval, line: String, short: String,
                look: String?, crowd: Int, origin: ProposalOrigin) {
        self.id = id; self.kind = kind; self.who = who; self.cue = cue; self.at = at; self.duration = duration
        self.line = line; self.short = short; self.look = look; self.crowd = crowd; self.origin = origin
    }
}

public struct GateContext {
    public let now: Date
    /// Live entities: id to name.
    public let live: [String: String]
    /// Entity ids that are leaving and so owe a farewell.
    public let leaving: Set<String>
    public let fit: TextFit
    /// Beats already planned, which hold their cue and their place on stage.
    public let booked: [(cue: Cue, at: Date, duration: TimeInterval)]
    public init(now: Date, live: [String: String], leaving: Set<String>, fit: TextFit, booked: [(cue: Cue, at: Date, duration: TimeInterval)]) {
        self.now = now; self.live = live; self.leaving = leaving; self.fit = fit; self.booked = booked
    }
}

/// Why a proposal was rejected. Text faults come back as one of lineText, shortText or (for a banned word) banned.
public enum GateWhy: Equatable {
    /// Rule 1: a booked or admitted beat holds the cue at that time.
    case cueBusy
    /// Rule 2: this entity id is not live.
    case notLive(String)
    /// Rule 3: a farewell for an entity that is not leaving.
    case notLeaving(String)
    /// Rule 3: a farewell for this leaver is already admitted.
    case secondFarewell(String)
    /// Rule 5: the line failed the sanitizer (length 140, charset, URL, empty).
    case lineText(TextFault)
    /// Rule 5: the short line failed the sanitizer (length 48, charset, URL, empty).
    case shortText(TextFault)
    /// Rule 5: the short line does not fit the Stage's bubble in two lines without a cut.
    case shortWontFit
    /// Rule 6: a teaser names this live entity (its name as stored).
    case teaserNamesEntity(String)
    /// Rule 6: a teaser uses this time word.
    case teaserTimeWord(String)
    /// Rule 7: the line or short uses this future word.
    case futureTense(String)
    /// Rule 8: the line or short holds this banned word.
    case banned(String)
    /// Rule 9: too many beats would be on stage at once.
    case crowded
}

public struct GateRejection: Equatable {
    public let id: String
    public let why: GateWhy
    public init(id: String, why: GateWhy) { self.id = id; self.why = why }
}

public struct GateResult: Equatable {
    /// Ids, in priority order.
    public let admitted: [String]
    /// In priority order, with the first rule each failed.
    public let rejected: [GateRejection]
    /// Ids of admitted beats whose look was not in the bible and was dropped.
    public let droppedLooks: [String]
    public init(admitted: [String], rejected: [GateRejection], droppedLooks: [String]) {
        self.admitted = admitted; self.rejected = rejected; self.droppedLooks = droppedLooks
    }
}

public enum StoryGate {
    static let maxLine = 140
    static let maxShort = 48
    /// A beat holds the stage for at least this long, so a zero duration still takes its cue.
    static let minDuration: TimeInterval = 1

    /// Rule 10, the order proposals compete in: farewell, meet, return, thread, moment, setpiece, teaser. A return is a
    /// figure coming back, so it ranks with the meets (after a fresh meet), ahead of the storylines. Ties go to the earlier
    /// start, then the smaller id.
    static func rank(_ k: BeatKind) -> Int {
        switch k {
        case .farewell: return 0
        case .meet: return 1
        case .return: return 2
        case .thread: return 3
        case .moment: return 4
        case .setpiece: return 5
        case .teaser: return 6
        }
    }

    /// Admits proposals in priority order. A proposal is rejected for its own faults (text, who, tense, teaser) or because an
    /// earlier admitted or booked beat already holds the cue, the leaver's farewell or the stage. Deterministic: the result
    /// depends only on the proposals and the context, never on their input order or their origin.
    public static func admit(_ proposals: [BeatProposal], _ ctx: GateContext) -> GateResult {
        let ordered = proposals.sorted { a, b in
            (rank(a.kind), a.at, a.id) < (rank(b.kind), b.at, b.id)
        }
        var placed = ctx.booked.map { (cue: $0.cue, start: $0.at, end: $0.at.addingTimeInterval(max($0.duration, minDuration))) }
        var farewelled = Set<String>()
        var admitted: [String] = []
        var rejected: [GateRejection] = []
        var dropped: [String] = []
        for p in ordered {
            if let why = ownFault(p, ctx) ?? placementFault(p, ctx, placed: placed, farewelled: farewelled) {
                rejected.append(GateRejection(id: p.id, why: why))
                continue
            }
            admitted.append(p.id)
            placed.append((cue: p.cue, start: p.at, end: p.at.addingTimeInterval(max(p.duration, minDuration))))
            if p.kind == .farewell { farewelled.formUnion(p.who) }
            if let look = p.look, !StyleBible.looks.contains(look) { dropped.append(p.id) }
        }
        return GateResult(admitted: admitted, rejected: rejected, droppedLooks: dropped)
    }

    /// Rules that look at the proposal alone: 5 text, 8 banned, 6 teaser, 7 tense, 2 live, 3 farewell for a leaver.
    private static func ownFault(_ p: BeatProposal, _ ctx: GateContext) -> GateWhy? {
        if let f = StoryText.check(p.line, max: maxLine) { return f.asBanned ?? .lineText(f) }
        if let f = StoryText.check(p.short, max: maxShort) { return f.asBanned ?? .shortText(f) }
        if !fits(p.short, ctx.fit) { return .shortWontFit }
        let text = p.line + " " + p.short
        if p.kind == .teaser {
            // names in id order, so the answer does not depend on dictionary order
            for id in ctx.live.keys.sorted() {
                if let name = ctx.live[id], StoryText.contains(name: name, in: text) { return .teaserNamesEntity(name) }
            }
            if let w = StoryText.timeWord(in: text) { return .teaserTimeWord(w) }
        }
        if let w = StoryText.futureWord(in: text) { return .futureTense(w) }
        for id in p.who where ctx.live[id] == nil { return .notLive(id) }
        if p.kind == .farewell {
            for id in p.who where !ctx.leaving.contains(id) { return .notLeaving(id) }
        }
        return nil
    }

    /// Rules that depend on what is already placed: 3 (one farewell per leaver), 1 (the cue), 9 (density).
    private static func placementFault(_ p: BeatProposal, _ ctx: GateContext, placed: [(cue: Cue, start: Date, end: Date)], farewelled: Set<String>) -> GateWhy? {
        if p.kind == .farewell, let id = p.who.first(where: { farewelled.contains($0) }) { return .secondFarewell(id) }
        let start = p.at, end = p.at.addingTimeInterval(max(p.duration, minDuration))
        let overlapping = placed.filter { $0.start < end && start < $0.end }
        if overlapping.contains(where: { $0.cue == p.cue }) { return .cueBusy }
        // Most beats at one instant of the new beat's span: the new beat's own start, or any start inside it.
        let instants = [start] + overlapping.map { $0.start }.filter { $0 > start }
        let peak = instants.map { t in overlapping.filter { $0.start <= t && t < $0.end }.count }.max() ?? 0
        return peak + 1 > StyleBible.maxOnStage ? .crowded : nil
    }

    /// The short fits when the Stage wraps it into at most two lines that, joined, are the words unchanged (no ".." cut, no
    /// word split across lines).
    private static func fits(_ short: String, _ fit: TextFit) -> Bool {
        let lines = fit.lines(short)
        let words = short.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ")
        return lines.count <= 2 && lines.joined(separator: " ") == words
    }
}

private extension TextFault {
    /// A banned word is reported as rule 8, whichever field held it.
    var asBanned: GateWhy? {
        if case .banned(let w) = self { return .banned(w) }
        return nil
    }
}
