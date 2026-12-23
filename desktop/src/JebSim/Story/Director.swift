// Director: the model's side of the story, taken in (docs/design/story-engine.md 2.2 and 2.9, chunk 3.9). Pure, with no clock,
// calendar of its own, files or database: the time, the calendar (through the canon), the text fit and the Slack-name check come in.
//
// `step` wraps `Cadence.decide` and says what the app does next (write an ask, plan the slot locally, wait). `apply` takes a parsed
// reply and turns each part into a proposal that goes through the same checks as the local director's:
//   - a newcomer (role, kind, trait, an optional kit, a reply-local ref; never a name) becomes a canon entity, named by the seeded
//     generator. Its kit is admitted by the gate's rule 4a or derived from its id, kind and trait, so every entity has one. If no name
//     can be drawn there is no entity, and every beat or plant that refers to the ref is dropped. A drawn sprite is saved with the entity
//     only when `SpriteCheck` passes it;
//   - a beat's `who` holds cast ids or newcomer refs; each beat is a `BeatProposal` (origin haiku) and goes through `StoryGate`.
//     Only what the gate admits is saved, and an entity in an admitted beat is seen;
//   - a gist about a current (named by its kind) is kept for 14 days; a plant is due `due_days` days out, a day wide;
//   - a depart marks the entity leaving (`Canon.depart`), and `Canon.sweep` finishes it.
// An add-on's proposals (StoryPlugin.swift) take the same newcomer and beat path, under its own `ProposalSource`.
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
    /// The kit the director proposed; nil when it gave none or the reader found it invalid (a kit is then derived).
    public let kit: Kit?
    /// The sprite the director drew, unchecked; nil when it drew none.
    public let sprite: EntitySprite?
    public init(ref: String, role: EntityRole, kind: String, trait: String, kit: Kit? = nil, sprite: EntitySprite? = nil) {
        self.ref = ref; self.role = role; self.kind = kind; self.trait = trait; self.kit = kit; self.sprite = sprite
    }
}

public struct DirectorBeat: Equatable {
    public let kind: BeatKind
    public let cue: Cue
    public let line: String
    public let short: String
    /// Cast entity ids or newcomer refs.
    public let who: [String]
    /// The place the beat is set in: a cast id or a newcomer ref of a place entity; nil for none.
    public let place: String?
    /// The crowd of unnamed onlookers; nil means the default (the setpiece crowd for a setpiece, none otherwise). Not limited here: the Stage draws what fits.
    public let crowd: Int?
    public init(kind: BeatKind, cue: Cue, line: String, short: String, who: [String], place: String? = nil, crowd: Int? = nil) {
        self.kind = kind; self.cue = cue; self.line = line; self.short = short; self.who = who; self.place = place; self.crowd = crowd
    }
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
    /// The reply's wants that pass the text checks, each once, in order.
    public var wants: [String] = []
    public init() {}
}

public enum DirectorAction: Equatable {
    case writeAsk(String)
    /// Plan the slot with the local director. `markAskID` is the timed-out ask row to mark `local`, when there is one.
    case planLocal(slot: String, markAskID: String?)
    case wait(Date)
}

/// Whose proposals are being taken in: what its entities, gate proposals and saved beats are marked with.
struct ProposalSource {
    let origin: EntityOrigin
    let plugin: String
    let proposal: ProposalOrigin
    let author: CanonAuthor
    static let haiku = ProposalSource(origin: .director, plugin: "core", proposal: .haiku, author: .haiku)
    static func addon(_ id: String) -> ProposalSource { ProposalSource(origin: .addon, plugin: id, proposal: .addon, author: .local) }
    /// The director may use any entity; an add-on only its own.
    func mayUse(_ e: CanonEntity) -> Bool { origin != .addon || e.plugin == plugin }
}

public enum Director {
    /// What the app does now. Nothing due gives an empty list.
    public static func step(_ input: CadenceInput) -> [DirectorAction] {
        switch Cadence.decide(input) {
        case .ask(let slot): return [.writeAsk(slot)]
        case .local(let slot):
            let declined = input.asks.filter { $0.state == .declined && $0.slot == slot }.sorted { $0.at < $1.at }
            let late = input.asks.filter { $0.state == .written && $0.slot == slot && $0.at.addingTimeInterval(Limits.replyDeadline) <= input.now }.sorted { $0.at < $1.at }
            return [.planLocal(slot: slot, markAskID: (declined.first ?? late.first)?.id)]
        case .wait(let t): return [.wait(t)]
        case .none: return []
        }
    }

    /// What a taken reply still owes its ask's slot. With no beat admitted the slot would stay empty, so the local director plans it;
    /// no row is marked (the ask stays answered) and nothing is asked again.
    public static func step(after result: ApplyResult, slot: String) -> [DirectorAction] {
        result.admitted.isEmpty ? [.planLocal(slot: slot, markAskID: nil)] : []
    }

    private static func fits(_ s: String, max: Int, slackHit: (String) -> Bool) -> Bool { StoryText.check(s, max: max) == nil && !slackHit(s) }

    /// Takes a reply in at `now`. Saves entities, departures, gists, plants and the beats the gate admits; returns what happened.
    /// `sprites` is what a drawn sprite is checked against; without it (a caller with no art) none is kept.
    @discardableResult
    public static func apply(_ reply: DirectorReply, canon: Canon, currents: Currents, fit: TextFit, sprites: SpriteCheck.References? = nil, slackHit: (String) -> Bool, now: Date) -> ApplyResult {
        var out = ApplyResult()
        if fits(reply.summary, max: 80, slackHit: slackHit) { out.summary = reply.summary }
        switch reply.thread {
        case .keep: break
        case .close: out.thread = .close
        case .open(let t): if fits(t, max: 48, slackHit: slackHit) { out.thread = .open(t) }
        }

        for w in reply.wants where fits(w, max: 48, slackHit: slackHit) && !out.wants.contains(w) { out.wants.append(w) }

        let resolve = enter(reply.newcomers, from: .haiku, canon: canon, sprites: sprites, slackHit: slackHit, now: now, into: &out)

        for id in reply.departs {
            if let e = canon.depart(id, now: now) { out.departed.append(e.id) }
        }

        admit(reply.beats, resolve: resolve, from: .haiku, canon: canon, fit: fit, slackHit: slackHit, now: now, into: &out)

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

    /// Makes the newcomers, each named by the generator or not made at all, and returns how a proposal's id or ref resolves: to a
    /// newcomer just made, or to an entity `source` may use that is not gone and whose add-on is on. Nil for anything else.
    static func enter(_ newcomers: [DirectorNewcomer], from source: ProposalSource, canon: Canon, sprites: SpriteCheck.References? = nil, slackHit: (String) -> Bool, now: Date, into out: inout ApplyResult) -> (String) -> String? {
        var refs: [String: String] = [:]
        for n in newcomers where refs[n.ref] == nil {
            guard fits(n.kind, max: 16, slackHit: slackHit), fits(n.trait, max: 48, slackHit: slackHit) else { continue }
            // A drawn sprite is kept only when it passes the picture-safety check; the newcomer and its kit stand either way.
            let sprite = n.sprite.flatMap { s in sprites.flatMap { SpriteCheck.passes(s, $0) ? s : nil } }
            if let e = canon.create(role: n.role, kind: n.kind, trait: n.trait, kit: n.kit, sprite: sprite, origin: source.origin, plugin: source.plugin, now: now) {
                refs[n.ref] = e.id
                out.created.append(e.id)
            }
        }
        let resolve: (String) -> String? = { [refs] id in
            if let mapped = refs[id] { return mapped }
            guard let e = canon.entity(id), e.state != .gone, !canon.isOff(e), source.mayUse(e) else { return nil }
            return e.id
        }
        // `on:<ref>` in a newcomer's kit may name any cast id or any newcomer ref of this reply (earlier or later): it becomes that entity's
        // id (else it is grounded when drawn).
        for n in newcomers {
            guard let mine = refs[n.ref], let k = n.kit, case .on(let r) = k.rests, let target = resolve(r) else { continue }
            canon.relink(mine, from: r, to: target)
        }
        return resolve
    }

    /// Turns beats into proposals, puts them through the gate at `now` and saves what it admits; an entity in a saved beat is seen.
    static func admit(_ beats: [DirectorBeat], resolve: (String) -> String?, from source: ProposalSource, canon: Canon, fit: TextFit, slackHit: (String) -> Bool, now: Date, into out: inout ApplyResult) {
        let day = dateKey(of: now, calendar: canon.calendar)
        var proposals: [BeatProposal] = []
        for b in beats {
            let ids = b.who.compactMap(resolve)
            guard ids.count == b.who.count, fits(b.line, max: 140, slackHit: slackHit), fits(b.short, max: 48, slackHit: slackHit) else { out.droppedBeats += 1; continue }
            // A place ref must be a live place entity; else the beat keeps no place (its text and cast stand).
            let place = b.place.flatMap(resolve).flatMap { canon.entity($0) }.flatMap { $0.role == .place ? $0.id : nil }
            let cast = ids + (place.map { [$0] } ?? []).filter { !ids.contains($0) }
            let crowd = max(0, b.crowd ?? (b.kind == .setpiece ? StyleBible.setpieceCrowd : 0))
            let kits = cast.compactMap { id in canon.entity(id).map { ProposalKit(entity: id, kit: canon.kit(of: $0)) } }
            proposals.append(BeatProposal(id: canon.newBeatID(), kind: b.kind, who: ids, cue: b.cue, at: now.addingTimeInterval(Double(proposals.count) * StoryLocal.beatSpacing),
                                          duration: StoryLocal.beatSeconds, line: b.line, short: b.short, crowd: crowd, origin: source.proposal, place: place, kits: kits))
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
            let beat = StoryBeat(id: p.id, day: day, at: p.at, duration: p.duration, kind: p.kind, who: p.who, cue: p.cue, line: p.line, short: p.short, author: source.author, crowd: p.crowd, place: p.place)
            guard canon.saveBeat(beat) else { continue }
            out.admitted.append(p.id)
            for id in p.who where ctx.leaving.contains(id) == false { canon.see(id, now: now) }
        }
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
