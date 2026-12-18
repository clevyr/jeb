// The single admission check for every story proposal, whoever made it (docs/design/story-engine.md 7, chunk 3.5). Pure: the
// clock, the live cast and the Stage's TextFit come in through the context. A proposal's origin is carried and never read.

import Foundation

public enum BeatKind: String {
    case farewell, meet, thread, moment, setpiece, teaser, `return`
}

/// The slot of the Stage a beat plays in: on the road, on arrival, or while Jeb stays (at camp or home).
public enum CueSlot: Equatable {
    case road, arrive, stay
}

/// Where a beat happens: free text up to 32 characters ("road", "arrive", or any short setting such as "by the creek"). The gate checks the
/// text (rule 1a); the Stage plays it in the cue's `slot`.
public struct Cue: Hashable {
    public let text: String
    public init(_ text: String) { self.text = text }
    public static let road = Cue("road")
    public static let arrive = Cue("arrive")
    public static let camp = Cue("camp")
    public static let home = Cue("home")
    /// "road" plays on the road, "arrive" on arrival, anything else while Jeb stays.
    public var slot: CueSlot { text == "road" ? .road : text == "arrive" ? .arrive : .stay }
}

public enum ProposalOrigin {
    case haiku, local, addon
}

/// An entity in a proposal's cast and the kit it carries (nil when it has none the bible admits), for rule 4.
public struct ProposalKit: Equatable {
    public let entity: String
    public let kit: Kit?
    public init(entity: String, kit: Kit?) { self.entity = entity; self.kit = kit }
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
    /// Unnamed onlookers drawn with the beat.
    public let crowd: Int
    public let origin: ProposalOrigin
    /// The entity id of the place the beat is set in (a backdrop), when it has one.
    public let place: String?
    /// The kits of the cast: every entity in `who` and the place.
    public let kits: [ProposalKit]
    public init(id: String, kind: BeatKind, who: [String], cue: Cue, at: Date, duration: TimeInterval, line: String, short: String,
                crowd: Int, origin: ProposalOrigin, place: String? = nil, kits: [ProposalKit] = []) {
        self.id = id; self.kind = kind; self.who = who; self.cue = cue; self.at = at; self.duration = duration
        self.line = line; self.short = short; self.crowd = crowd; self.origin = origin; self.place = place; self.kits = kits
    }
}

public struct GateContext {
    public let now: Date
    /// Live entities: id to name.
    public let live: [String: String]
    /// Entity ids that are leaving and so owe a farewell.
    public let leaving: Set<String>
    public let fit: TextFit
    /// Beats already planned, which hold their cue's slot and their place on stage.
    public let booked: [(cue: Cue, at: Date, duration: TimeInterval)]
    public init(now: Date, live: [String: String], leaving: Set<String>, fit: TextFit, booked: [(cue: Cue, at: Date, duration: TimeInterval)]) {
        self.now = now; self.live = live; self.leaving = leaving; self.fit = fit; self.booked = booked
    }
}

/// Why a proposal was rejected. Text faults come back as one of lineText, shortText or (for a banned word) banned.
public enum GateWhy: Equatable {
    /// Rule 1: a booked or admitted beat holds the cue's slot at that time.
    case cueBusy
    /// Rule 1a: the cue text failed the sanitizer (length 32, charset, URL, empty); a banned word comes back as banned.
    case cueText(TextFault)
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

/// Why an admitted beat's kit was changed (rule 4): replaced by a derived kit, or grounded.
public enum GateFixWhy: Equatable {
    /// Rule 4a: the kit is missing or uses a value outside the bible's vocabulary; the cast draws a derived kit instead.
    case kitReplaced
    /// Rule 4c: the kit rested in the air for a form that may not, or on an entity that is not in the beat, is itself, or sits in an `on:` cycle; it rests on the ground.
    case grounded
}

public struct GateFix: Equatable {
    public let beat: String
    public let entity: String
    public let why: GateFixWhy
    public init(beat: String, entity: String, why: GateFixWhy) { self.beat = beat; self.entity = entity; self.why = why }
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
    /// What rule 4 changed in admitted beats' kits, in priority order.
    public let fixes: [GateFix]
    public init(admitted: [String], rejected: [GateRejection], fixes: [GateFix] = []) {
        self.admitted = admitted; self.rejected = rejected; self.fixes = fixes
    }
}

public enum StoryGate {
    static let maxLine = 140
    static let maxShort = 48
    static let maxCue = 32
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
        var placed = ctx.booked.map { (slot: $0.cue.slot, start: $0.at, end: $0.at.addingTimeInterval(max($0.duration, minDuration))) }
        var farewelled = Set<String>()
        var admitted: [String] = []
        var rejected: [GateRejection] = []
        var fixes: [GateFix] = []
        for p in ordered {
            if let why = ownFault(p, ctx) ?? placementFault(p, ctx, placed: placed, farewelled: farewelled) {
                rejected.append(GateRejection(id: p.id, why: why))
                continue
            }
            admitted.append(p.id)
            placed.append((slot: p.cue.slot, start: p.at, end: p.at.addingTimeInterval(max(p.duration, minDuration))))
            if p.kind == .farewell { farewelled.formUnion(p.who) }
            fixes += kitFixes(p)
        }
        return GateResult(admitted: admitted, rejected: rejected, fixes: fixes)
    }

    /// Rules 4a and 4c on an admitted beat's cast: a missing kit or one outside the vocabulary is replaced (the cast draws a derived kit),
    /// and a kit that rests where it may not is grounded.
    private static func kitFixes(_ p: BeatProposal) -> [GateFix] {
        var fixes: [GateFix] = []
        var kits: [String: Kit] = [:]
        for pk in p.kits {
            let a = admitKit(pk.kit)
            if a.why == .kitReplaced { fixes.append(GateFix(beat: p.id, entity: pk.entity, why: .kitReplaced)) }
            else if let k = pk.kit { kits[pk.entity] = k }
        }
        let members = Set(p.who + (p.place.map { [$0] } ?? []))
        for id in ground(kits, members: members).grounded.sorted() { fixes.append(GateFix(beat: p.id, entity: id, why: .grounded)) }
        return fixes
    }

    /// Rule 4a on one kit: nil (or a kit with a value outside the bible) gives no kit, so a derived one is used; a kit in the air for a
    /// form that may not rest there is grounded (rule 4c); anything else is kept as it is.
    public static func admitKit(_ kit: Kit?) -> (kit: Kit?, why: GateFixWhy?) {
        guard var k = kit, k.isAdmitted else { return (nil, .kitReplaced) }
        if case .air = k.rests, !StyleBible.kitAirForms.contains(k.form) { k.rests = .ground; return (k, .grounded) }
        return (k, nil)
    }

    /// Rule 4a on kit JSON from a director: the admitted kit, or nil when it is replaced by a derived one.
    public static func admitKit(json: String) -> (kit: Kit?, why: GateFixWhy?) { admitKit(Kit.parse(json)) }

    /// Rule 4c for a beat's cast: `rests` is ground unless the form allows air, and `on:<ref>` is kept when `ref` is a different member of the
    /// beat (any id in `members`: its `who` and its place, any role) with a kit, and following the `on:` chain from it reaches ground or air
    /// without revisiting an entity and without a link to a missing member. Otherwise the kit falls back to ground; every entity whose chain
    /// runs into a cycle is grounded, the cycle's members included. Ids are visited in sorted order, so the answer is deterministic.
    public static func ground(_ kits: [String: Kit], members: Set<String>) -> (kits: [String: Kit], grounded: Set<String>) {
        var out = kits
        var grounded = Set<String>()
        for id in kits.keys.sorted() {
            var k = kits[id]!
            switch k.rests {
            case .ground: continue
            case .air:
                if StyleBible.kitAirForms.contains(k.form) { continue }
            case .on:
                if chainEnds(from: id, kits, members: members) { continue }
            }
            k.rests = .ground
            out[id] = k
            grounded.insert(id)
        }
        return (out, grounded)
    }

    /// Whether the `on:` chain from `id` ends (at a kit resting on ground or in the air) with every link on a member that has a kit and no entity repeated.
    private static func chainEnds(from id: String, _ kits: [String: Kit], members: Set<String>) -> Bool {
        var seen: Set<String> = [id]
        var cur = id
        while let kit = kits[cur], case .on(let next) = kit.rests {
            guard members.contains(next), kits[next] != nil, seen.insert(next).inserted else { return false }
            cur = next
        }
        return true
    }

    /// Rules that look at the proposal alone: 1a cue text, 5 text, 8 banned, 6 teaser, 7 tense, 2 live, 3 farewell for a leaver.
    private static func ownFault(_ p: BeatProposal, _ ctx: GateContext) -> GateWhy? {
        if let f = StoryText.check(p.cue.text, max: maxCue) { return f.asBanned ?? .cueText(f) }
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
        for id in p.who + (p.place.map { [$0] } ?? []) where ctx.live[id] == nil { return .notLive(id) }
        if p.kind == .farewell {
            for id in p.who where !ctx.leaving.contains(id) { return .notLeaving(id) }
        }
        return nil
    }

    /// Rules that depend on what is already placed: 3 (one farewell per leaver), 1 (the cue's slot), 9 (density).
    private static func placementFault(_ p: BeatProposal, _ ctx: GateContext, placed: [(slot: CueSlot, start: Date, end: Date)], farewelled: Set<String>) -> GateWhy? {
        if p.kind == .farewell, let id = p.who.first(where: { farewelled.contains($0) }) { return .secondFarewell(id) }
        let start = p.at, end = p.at.addingTimeInterval(max(p.duration, minDuration))
        let overlapping = placed.filter { $0.start < end && start < $0.end }
        if overlapping.contains(where: { $0.slot == p.cue.slot }) { return .cueBusy }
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
