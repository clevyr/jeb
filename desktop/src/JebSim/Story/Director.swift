// Director: the model's side of the story, taken in (docs/design/story-engine.md 2.2 and 2.9, chunk 3.9). Pure, with no clock,
// calendar of its own, files or database: the time, the calendar (through the canon), the text fit and the Slack-name check come in.
//
// `step` wraps `Cadence.decide` and says what the app does next (write an ask, plan the slot locally, wait). `apply` takes a parsed
// reply and turns each part into a proposal that goes through the same checks as the local director's:
//   - a newcomer (role, kind, trait, look, a reply-local ref; never a name) becomes a canon entity, named by the seeded generator.
//     If no name can be drawn there is no entity, and every beat or plant that refers to the ref is dropped;
//   - a beat's `who` holds cast ids or newcomer refs; each beat is a `BeatProposal` (origin haiku) and goes through `StoryGate`.
//     Only what the gate admits is saved, and an entity in an admitted beat is seen;
//   - a gist about a current (named by its kind) is kept for 14 days; a plant is due `due_days` days out, a day wide;
//   - a depart marks the entity leaving (`Canon.depart`), and `Canon.sweep` finishes it.
// Any text part that the `slackHit` predicate flags (a stored Slack name in it) is dropped: a beat, newcomer or gist whole, a
// summary or a thread by itself. The module never sees a Slack name, only that answer.
//
// Foundation only.

import Foundation

public struct DirectorNewcomer: Equatable {
    public let ref: String                 // n1 to n9
    public let role: EntityRole
    public let kind: String
    public let trait: String
    public let look: String
    public init(ref: String, role: EntityRole, kind: String, trait: String, look: String) { self.ref = ref; self.role = role; self.kind = kind; self.trait = trait; self.look = look }
}

public struct DirectorBeat: Equatable {
    public let kind: BeatKind
    public let cue: Cue
    public let line: String
    public let short: String
    /// Cast entity ids or newcomer refs.
    public let who: [String]
    public init(kind: BeatKind, cue: Cue, line: String, short: String, who: [String]) { self.kind = kind; self.cue = cue; self.line = line; self.short = short; self.who = who }
}

public struct DirectorInterpretation: Equatable {
    /// A current's kind ("busy").
    public let current: String
    public let gist: String
    public init(current: String, gist: String) { self.current = current; self.gist = gist }
}

public struct DirectorPlant: Equatable {
    public let dueDays: Int
    public let kind: String
    /// The payload as JSON object text.
    public let payload: String
    /// A cast id or a newcomer ref; nil for none.
    public let target: String?
    public init(dueDays: Int, kind: String, payload: String, target: String?) { self.dueDays = dueDays; self.kind = kind; self.payload = payload; self.target = target }
}

public enum ThreadChange: Equatable {
    case keep
    case close
    case open(String)
}

public struct DirectorReply: Equatable {
    public let id: String
    public let summary: String
    public let thread: ThreadChange
    public let newcomers: [DirectorNewcomer]
    public let beats: [DirectorBeat]
    public let departs: [String]
    public let interpretations: [DirectorInterpretation]
    public let plants: [DirectorPlant]
    public let wants: [String]
    public init(id: String, summary: String, thread: ThreadChange, newcomers: [DirectorNewcomer], beats: [DirectorBeat], departs: [String],
                interpretations: [DirectorInterpretation], plants: [DirectorPlant], wants: [String]) {
        self.id = id; self.summary = summary; self.thread = thread; self.newcomers = newcomers; self.beats = beats; self.departs = departs
        self.interpretations = interpretations; self.plants = plants; self.wants = wants
    }
}

/// What `apply` did.
public struct ApplyResult: Equatable {
    public var admitted: [String] = []
    public var rejected: [GateRejection] = []
    /// Beats dropped before the gate: an unknown or unnamed who, a Slack name in the text, a text out of shape.
    public var droppedBeats = 0
    public var created: [String] = []
    public var departed: [String] = []
    public var interpretations = 0
    public var plants = 0
    /// The summary for the log and the thread change, after the Slack-name check; nil/keep when a part was dropped.
    public var summary: String?
    public var thread: ThreadChange = .keep
    public init() {}
}

public enum DirectorAction: Equatable {
    case writeAsk(String)
    /// Plan the slot with the local director. `markAskID` is the timed-out ask row to mark `local`, when there is one.
    case planLocal(slot: String, markAskID: String?)
    case wait(Date)
}

public enum Director {
    /// What the app does now. Nothing due gives an empty list.
    public static func step(_ input: CadenceInput) -> [DirectorAction] {
        switch Cadence.decide(input) {
        case .ask(let slot): return [.writeAsk(slot)]
        case .local(let slot):
            let late = input.asks.filter { $0.state == .written && $0.slot == slot && $0.at.addingTimeInterval(Limits.replyDeadline) <= input.now }.sorted { $0.at < $1.at }
            return [.planLocal(slot: slot, markAskID: late.first?.id)]
        case .wait(let t): return [.wait(t)]
        case .none: return []
        }
    }

    private static func fits(_ s: String, max: Int, slackHit: (String) -> Bool) -> Bool { StoryText.check(s, max: max) == nil && !slackHit(s) }

    /// Takes a reply in at `now`. Saves entities, departures, gists, plants and the beats the gate admits; returns what happened.
    @discardableResult
    public static func apply(_ reply: DirectorReply, canon: Canon, currents: Currents, fit: TextFit, slackHit: (String) -> Bool, now: Date) -> ApplyResult {
        var out = ApplyResult()
        if fits(reply.summary, max: 80, slackHit: slackHit) { out.summary = reply.summary }
        switch reply.thread {
        case .keep: break
        case .close: out.thread = .close
        case .open(let t): if fits(t, max: 48, slackHit: slackHit) { out.thread = .open(t) }
        }

        // Newcomers: a name from the generator, or no entity at all.
        var refs: [String: String] = [:]
        for n in reply.newcomers where refs[n.ref] == nil {
            guard fits(n.kind, max: 16, slackHit: slackHit), fits(n.trait, max: 48, slackHit: slackHit) else { continue }
            let look = StyleBible.looks.contains(n.look) ? n.look : "hand-work"
            if let e = canon.create(role: n.role, kind: n.kind, trait: n.trait, look: look, origin: .director, now: now) {
                refs[n.ref] = e.id
                out.created.append(e.id)
            }
        }
        func resolve(_ id: String) -> String? {
            if let mapped = refs[id] { return mapped }
            guard let e = canon.entity(id), e.state != .gone else { return nil }
            return e.id
        }

        for id in reply.departs {
            if let e = canon.depart(id, now: now) { out.departed.append(e.id) }
        }

        // Beats become proposals.
        let day = dateKey(of: now, calendar: canon.calendar)
        var proposals: [BeatProposal] = []
        for b in reply.beats {
            let ids = b.who.compactMap(resolve)
            guard ids.count == b.who.count, ids.count <= 2, fits(b.line, max: 140, slackHit: slackHit), fits(b.short, max: 48, slackHit: slackHit) else { out.droppedBeats += 1; continue }
            let figure = ids.lazy.compactMap { canon.entity($0) }.first { $0.role == .figure }
            proposals.append(BeatProposal(id: canon.newBeatID(), kind: b.kind, who: ids, cue: b.cue, at: now.addingTimeInterval(Double(proposals.count) * StoryLocal.beatSpacing),
                                          duration: StoryLocal.beatSeconds, line: b.line, short: b.short, look: figure?.look, crowd: 0, origin: .haiku))
        }
        let entities = canon.entities()
        let booked = canon.beats(day: day).filter { $0.state == .planned }
        let ctx = GateContext(now: now, live: Dictionary(uniqueKeysWithValues: entities.filter { $0.state != .gone }.map { ($0.id, $0.name) }),
                              leaving: Set(entities.filter { $0.state == .leaving }.map(\.id)), fit: fit,
                              booked: booked.map { (cue: $0.cue, at: $0.at, duration: $0.duration) })
        let result = StoryGate.admit(proposals, ctx)
        out.rejected = result.rejected
        let admitted = Set(result.admitted)
        for p in proposals where admitted.contains(p.id) {
            let beat = StoryBeat(id: p.id, day: day, at: p.at, duration: p.duration, kind: p.kind, who: p.who, cue: p.cue, line: p.line, short: p.short, author: .haiku)
            guard canon.saveBeat(beat) else { continue }
            out.admitted.append(p.id)
            for id in p.who where ctx.leaving.contains(id) == false { canon.see(id, now: now) }
        }

        // Gists, by the current's kind.
        let live = currents.live(now: now)
        for i in reply.interpretations {
            guard fits(i.gist, max: Canon.maxGist, slackHit: slackHit), let kind = CurrentKind(rawValue: i.current),
                  let c = live.filter({ $0.kind == kind }).sorted(by: { $0.id < $1.id }).first else { continue }
            if canon.interpret(current: c.id, gist: i.gist, author: .haiku, now: now) != nil {
                out.interpretations += 1
                currents.markRead(id: c.id, at: now)
            }
        }

        // Plants: due `dueDays` days out, a day wide.
        for p in reply.plants {
            var target: String?
            if let t = p.target { guard let id = resolve(t) else { continue }; target = id }
            guard (1...3).contains(p.dueDays), let from = canon.calendar.date(byAdding: .day, value: p.dueDays, to: now) else { continue }
            if canon.plant(author: .haiku, kind: p.kind, target: target, payload: p.payload, dueFrom: from, dueTo: from.addingTimeInterval(86_400), now: now) != nil { out.plants += 1 }
        }
        return out
    }
}

/// The outage count: consecutive working days on which asks were made and none was answered. Three set the flag. It is for the dev
/// inspector; nothing the user sees reads it.
public struct OutageState: Equatable {
    public var days: Int
    /// The last local day counted, "YYYY-MM-DD".
    public var lastDay: String?
    public static let flagAfter = 3
    public var flag: Bool { days >= Self.flagAfter }
    public init(days: Int = 0, lastDay: String? = nil) { self.days = days; self.lastDay = lastDay }
}

public enum Outage {
    /// Counts one finished day. A working day with at least one ask sent and none answered is failing (count up); one with an answer
    /// resets the count. A weekend day, or a working day with no ask sent (Creative off, or outside hours), says nothing either way and
    /// leaves the count as it is. A day at or before `lastDay` is not counted twice.
    public static func settle(_ state: OutageState, day: Date, asks: [AskRecord], calendar: Calendar) -> OutageState {
        let key = dateKey(of: day, calendar: calendar)
        if let last = state.lastDay, key <= last { return state }
        var next = state
        next.lastDay = key
        guard StoryLocal.isWorkingDay(day, calendar: calendar) else { return next }
        if asks.contains(where: { $0.state == .answered }) { next.days = 0 }
        else if asks.contains(where: { $0.tries >= 1 }) { next.days += 1 }
        return next
    }
}
