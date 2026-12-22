// StoryLocal: the local director (docs/design/story-engine.md 2.2, chunk 3.6). With no model call it still plans beats: from the live
// currents (kind and strength, never a source), the canon (entities, gists, plants) and the filler pool in Data/StoryLocalPool.swift.
// It only proposes; every beat passes `StoryGate` before it is saved, planned, for a trip to take.
//
// One run (`plan`), in order:
//   - sweep the canon; a leaver gets a farewell, a dormant entity tied to a live current returns, a plant that sprouted gets a moment;
//   - each live current at 200 thousandths or more, strongest first (ties by id): a gist from the pool, the best by strength less the
//     novelty penalty (a candidate at 500 or more is out); then its figure, an existing linked entity (a moment) or a new one made from
//     the kind's cast row (a meet; at most `Limits.newcomersPerRun` new ones a run) and linked to the current; a current read again (it rose by `Currents.rereadRise`) also plants one
//     hidden consequence, one to three days out;
//   - the proposals are spaced 20 minutes apart from `now`, the cue alternating between the road and the arrival, and go through the
//     gate with the day's planned beats as booked. There is no cap on beats a day.
// Beats not shown by the end of their local day are dropped at the next run. Entities a saved beat names are seen at plan time (a
// leaver's farewell leaves it leaving).
// A catch-up (3.11) plans at past times: `limit` caps the run's beats, and `showOn` is the day they are filed and shown on.
//
// Deterministic: the draws are seeded from the world seed, the theme, the slot and the local day with the stable hashes; time is the
// `now` passed in and the day comes from the canon's calendar. Foundation only.

import Foundation

public struct LocalPlan {
    /// The beats admitted and saved, in the order planned.
    public var beats: [StoryBeat] = []
    public var rejected: [GateRejection] = []
    public var interpretations: [Interpretation] = []
    public var plants: [Plant] = []
    /// Beats from earlier days, never shown, marked dropped by this run.
    public var dropped = 0
}

public enum StoryLocal {
    /// A current under this many thousandths gets no reading and no figure.
    public static let strongFrom = 200
    /// A gist whose novelty penalty is this or more is not used.
    public static let repeatedFrom = 500
    public static let beatSpacing: TimeInterval = 20 * 60
    public static let beatSeconds: TimeInterval = 90
    /// How many earlier local days are looked at (for unshown beats and for farewells already given).
    public static let lookbackDays = 7
    /// The two planning slots of a working day: its name and the local hour.
    public static let slots: [(slot: String, hour: Int)] = [("am", 11), ("pm", 14)]

    /// Monday to Friday.
    public static func isWorkingDay(_ date: Date, calendar: Calendar) -> Bool { (2...6).contains(calendar.component(.weekday, from: date)) }

    /// The slot times in (`from`, `to`], oldest first, on working days only: what a catch-up replays.
    public static func slotTimes(from: Date, to: Date, calendar: Calendar) -> [(slot: String, at: Date)] {
        var out: [(slot: String, at: Date)] = []
        var day = calendar.startOfDay(for: from)
        var guardDays = 0
        while day <= to, guardDays < 400 {
            if isWorkingDay(day, calendar: calendar) {
                for s in slots {
                    if let t = calendar.date(bySettingHour: s.hour, minute: 0, second: 0, of: day), t > from, t <= to { out.append((s.slot, t)) }
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
            guardDays += 1
        }
        return out
    }

    /// A small seeded stream of draws.
    private struct Draw {
        var state: UInt64
        mutating func below(_ n: Int) -> Int {
            state = Currents.mix(state &+ 0x9E37_79B9_7F4A_7C15)
            return Int(state % UInt64(max(1, n)))
        }
    }

    private struct Draft {
        let proposal: BeatProposal
        let see: [String]
    }

    /// The earliest planned beat for the cue that is due by `now` on its local day, marked shown and returned. Nil when none is due.
    public static func take(canon: Canon, cue: Cue, at now: Date) -> StoryBeat? {
        let day = dateKey(of: now, calendar: canon.calendar)
        guard var b = canon.beats(day: day).first(where: { $0.state == .planned && $0.cue.slot == cue.slot && $0.at <= now }) else { return nil }
        b.state = .shown
        return canon.saveBeat(b) ? b : nil
    }

    /// Plans the beats of one slot at `now` and saves the admitted ones. The currents are read (a reading is marked) and the canon changes.
    /// At most `limit` beats are proposed (nil: no cap), filed on `showOn`'s day (nil: `now`'s).
    @discardableResult
    public static func plan(slot: String, now: Date, currents: Currents, canon: Canon, fit: TextFit, limit: Int? = nil, showOn: Date? = nil) -> LocalPlan {
        let cal = canon.calendar
        let filed = showOn ?? now
        let day = dateKey(of: filed, calendar: cal)
        var out = LocalPlan()
        var draw = Draw(state: Currents.mix(Plants.fnv1a("\(canon.seed)|\(canon.theme.rawValue)|\(slot)|\(day)")))

        // f. Earlier days' unshown beats are dropped; the days looked at also say which leavers have had their farewell.
        var history: [StoryBeat] = []
        for k in 0...lookbackDays {
            history += canon.beats(day: dateKey(of: cal.date(byAdding: .day, value: -k, to: filed) ?? filed, calendar: cal))
        }
        for var b in history where b.day != day && b.state == .planned {
            b.state = .dropped
            if canon.saveBeat(b) { out.dropped += 1 }
        }
        let farewelled = Set(history.filter { $0.kind == .farewell }.flatMap(\.who))
        let booked = canon.beats(day: day).filter { $0.state == .planned }

        let swept = canon.sweep(now: now)
        var entities = canon.usableEntities()
        func entity(_ id: String?) -> CanonEntity? { id.flatMap { id in entities.first { $0.id == id } } }

        var drafts: [Draft] = []
        var newcomers = 0   // at most Limits.newcomersPerRun a run; farewells are not capped
        var touched = Set(booked.flatMap(\.who))
        let cueFlip = draw.below(2)
        func room() -> Bool { limit.map { drafts.count < $0 } ?? true }
        func line(_ list: [LocalLine], _ e: CanonEntity?) -> LocalLine? {
            guard room(), !list.isEmpty else { return nil }
            return list[draw.below(list.count)].filled(name: e?.name ?? "", kind: e?.kind ?? "")
        }
        func propose(_ kind: BeatKind, who: [String], _ l: LocalLine, see: [String]) {
            let i = drafts.count
            let cue: Cue = (i + cueFlip) % 2 == 0 ? .road : .arrive
            let p = BeatProposal(id: canon.newBeatID(), kind: kind, who: who, cue: cue, at: now.addingTimeInterval(Double(i) * beatSpacing), duration: beatSeconds,
                                 line: l.line, short: l.short, crowd: 0, origin: .local,
                                 kits: who.compactMap { id in entity(id).map { ProposalKit(entity: id, kit: canon.kit(of: $0)) } })
            drafts.append(Draft(proposal: p, see: see))
        }

        // a. What the sweep brought: farewells, returns, sprouts.
        for e in entities where e.state == .leaving && !farewelled.contains(e.id) {
            if let l = line(StoryLocalPool.lines(.farewell, role: e.role), e) { propose(.farewell, who: [e.id], l, see: []) }
        }
        let live = currents.live(now: now)
        for c in live {
            for link in currents.entities(of: c.id) {
                guard let e = entity(link.entity), e.state == .dormant, !touched.contains(e.id) else { continue }
                if let l = line(StoryLocalPool.lines(.return, role: e.role), e) {
                    propose(.return, who: [e.id], l, see: [e.id])
                    touched.insert(e.id)
                }
            }
        }

        let plants = canon.inspect(spoilers: true).plants
        for id in swept.sprouted {
            guard let p = plants.first(where: { $0.id == id }) else { continue }
            let target = entity(p.targetEntity).flatMap { $0.state == .gone ? nil : $0 }
            var list = StoryLocalPool.sprout(kind: p.kind, role: target?.role)
            if list.isEmpty { list = StoryLocalPool.sprout(kind: "mood", role: target?.role) }
            guard let l = line(list, target) else { continue }
            propose(.moment, who: target.map { [$0.id] } ?? [], l, see: target.map { $0.state == .leaving ? [] : [$0.id] } ?? [])
            if let t = target { touched.insert(t.id) }
        }

        // b, c, d. Each strong current: its gist, its figure, and (when read again) a plant.
        let reading = Set(currents.needsReading(now: now))
        let strong = live.map { (c: $0, milli: currents.strength(of: $0.id, now: now)) }.filter { $0.milli >= strongFrom }
            .sorted { $0.milli != $1.milli ? $0.milli > $1.milli : $0.c.id < $1.c.id }
        for (c, milli) in strong {
            var hasReading = canon.liveInterpretations(now: now).contains { $0.currentID == c.id }
            if !hasReading || reading.contains(c.id) {
                let gists = canon.liveGists(now: now)
                let scored = StoryLocalPool.gists(c.kind).compactMap { g -> (gist: String, score: Int)? in
                    let penalty = Novelty.penalty(g, against: gists)
                    return penalty >= repeatedFrom ? nil : (g, milli - penalty)
                }
                if let top = scored.map(\.score).max() {
                    let best = scored.filter { $0.score == top }.map(\.gist)
                    if let i = canon.interpret(current: c.id, gist: best[draw.below(best.count)], author: .local, now: now) {
                        out.interpretations.append(i)
                        hasReading = true
                    }
                }
            }

            let linked = currents.entities(of: c.id).compactMap { entity($0.entity) }
            var figure: CanonEntity?
            if let here = linked.first(where: { $0.state == .here || $0.state == .new }) {
                figure = here
                if !touched.contains(here.id), let l = line(StoryLocalPool.lines(.moment, role: here.role), here) {
                    propose(.moment, who: [here.id], l, see: [here.id])
                    touched.insert(here.id)
                }
            } else if let dormant = linked.first(where: { $0.state == .dormant }) {
                figure = dormant
            } else if hasReading && newcomers < Limits.newcomersPerRun && room() {
                let rows = StoryLocalPool.cast(c.kind)
                let row = rows[draw.below(rows.count)]
                if let e = canon.create(role: row.role, kind: row.kind, trait: row.trait, kit: nil, origin: .local, now: now) {
                    newcomers += 1
                    entities = canon.usableEntities()
                    currents.link(entity: e.id, current: c.id, weightMilli: 600)
                    figure = e
                    touched.insert(e.id)
                    if let l = line(StoryLocalPool.lines(.meet, role: e.role), e) { propose(.meet, who: [e.id], l, see: [e.id]) }
                }
            }

            if reading.contains(c.id) {
                let kind = StoryLocalPool.plantKinds[draw.below(StoryLocalPool.plantKinds.count)]
                let from = now.addingTimeInterval(86_400)
                let span = Double(1 + draw.below(2)) * 86_400
                if let p = canon.plant(author: .local, kind: kind, target: figure?.id, payload: "{\"k\":\"\(kind)\"}", dueFrom: from, dueTo: from.addingTimeInterval(span), now: now) {
                    out.plants.append(p)
                }
                currents.markRead(id: c.id, at: now)
            }
        }

        // e. The gate. Only what it admits is saved, and only what it admits is seen.
        entities = canon.entities()
        let ctx = GateContext(now: now, live: Dictionary(uniqueKeysWithValues: entities.filter { $0.state != .gone }.map { ($0.id, $0.name) }),
                              leaving: Set(entities.filter { $0.state == .leaving }.map(\.id)), fit: fit,
                              booked: booked.map { (cue: $0.cue, at: $0.at, duration: $0.duration) })
        let result = StoryGate.admit(drafts.map(\.proposal), ctx)
        out.rejected = result.rejected
        let admitted = Set(result.admitted)
        for d in drafts where admitted.contains(d.proposal.id) {
            let p = d.proposal
            let beat = StoryBeat(id: p.id, day: day, at: p.at, duration: p.duration, kind: p.kind, who: p.who, cue: p.cue, line: p.line, short: p.short, author: .local, crowd: p.crowd)
            guard canon.saveBeat(beat) else { continue }
            out.beats.append(beat)
            for id in d.see { canon.see(id, now: now) }
        }
        return out
    }

    /// One beat with no cast, its line from `lines`, at `at` and filed on `showOn`'s day (a catch-up's quiet or summary beat). Gated
    /// like any other; nil when nothing was saved.
    @discardableResult
    public static func remark(_ lines: [LocalLine], slot: String, at: Date, showOn: Date, canon: Canon, fit: TextFit) -> StoryBeat? {
        guard !lines.isEmpty else { return nil }
        let day = dateKey(of: showOn, calendar: canon.calendar)
        var draw = Draw(state: Currents.mix(Plants.fnv1a("\(canon.seed)|\(canon.theme.rawValue)|\(slot)|\(day)")))
        let l = lines[draw.below(lines.count)]
        let p = BeatProposal(id: canon.newBeatID(), kind: .moment, who: [], cue: draw.below(2) == 0 ? .road : .arrive, at: at, duration: beatSeconds,
                             line: l.line, short: l.short, crowd: 0, origin: .local)
        let booked = canon.beats(day: day).filter { $0.state == .planned }.map { (cue: $0.cue, at: $0.at, duration: $0.duration) }
        guard StoryGate.admit([p], GateContext(now: at, live: [:], leaving: [], fit: fit, booked: booked)).admitted == [p.id] else { return nil }
        let beat = StoryBeat(id: p.id, day: day, at: at, duration: p.duration, kind: p.kind, who: [], cue: p.cue, line: p.line, short: p.short, author: .local)
        return canon.saveBeat(beat) ? beat : nil
    }
}
