// Chunk 3.9 tests for the Director (apply, step, the outage count), compiled with jebsim-test.swift by run-jebsim-test.sh.
// main.swift calls runDirectorTests. In-memory canon store and a manual clock in America/Chicago; no I/O.
import Foundation
import JebSim

func runDirectorTests(_ check: (String, Bool) -> Void) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    // Tuesday 2026-12-15.
    func t(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    let now = t(15, 11)

    func world(taken: @escaping (String) -> Bool = { _ in false }) -> (store: InMemoryCanonStore, canon: Canon, currents: Currents) {
        let store = InMemoryCanonStore(seed: 0x57, taken: taken)
        let currents = Currents(seed: 0x4A45_4253)
        currents.feed(Signal(kind: .busyStretch, source: .sessions, count: 3, at: now))
        store.saveEntity(CanonEntity(id: "e0123456789ab", role: .figure, name: "Orrin", kind: "peddler", trait: "sells honey", look: "hand-work", origin: .director, state: .here, madeAt: now, seenAt: now))
        return (store, Canon(store: store, seed: 0x4A45_4253, theme: .appalachian, calendar: cal), currents)
    }
    func beat(_ who: [String], _ line: String = "Orrin waves Jeb down to talk about the honey run.", _ short: String = "Honey run, Jeb?", kind: BeatKind = .meet, cue: Cue = .road) -> DirectorBeat {
        DirectorBeat(kind: kind, cue: cue, line: line, short: short, who: who)
    }
    func reply(newcomers: [DirectorNewcomer] = [], beats: [DirectorBeat] = [], departs: [String] = [], interpretations: [DirectorInterpretation] = [],
               plants: [DirectorPlant] = [], summary: String = "Orrin asks about the honey run.", thread: ThreadChange = .open("the honey run")) -> DirectorReply {
        DirectorReply(id: "a0123456789ab", summary: summary, thread: thread, newcomers: newcomers, beats: beats, departs: departs,
                      interpretations: interpretations, plants: plants, wants: [])
    }
    let tinker = DirectorNewcomer(ref: "n1", role: .figure, kind: "tinker", trait: "mends anything but his own cart", kit: KitUpgrade.fromGrammar1("revenuer"))

    // A reply that was taken but put no beat on stage owes its ask's slot to the local director.
    do {
        func after(_ beats: [DirectorBeat]) -> [DirectorAction] {
            let w = world()
            let r = Director.apply(reply(beats: beats), canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
            return Director.step(after: r, slot: "pm")
        }
        let planned = [DirectorAction.planLocal(slot: "pm", markAskID: nil)]
        check("D0 every beat rejected by the gate: the slot is planned locally, no ask marked", after([beat(["e0123456789ab"], "Orrin will be by.")]) == planned)
        check("D0 every beat dropped before the gate: the slot is planned locally", after([beat(["e000000000000"])]) == planned)
        check("D0 one admitted beat beside a rejected one: nothing more is owed", after([beat(["e0123456789ab"], "Orrin will be by.", cue: .arrive), beat(["e0123456789ab"])]) == [])
    }

    // The contract's reply (R1's pure half): one beat, one gist, a thread and a summary.
    do {
        let w = world()
        let r = Director.apply(reply(beats: [beat(["e0123456789ab"])], interpretations: [DirectorInterpretation(current: "busy", gist: "a busy stretch, so honey for the road")]),
                               canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let saved = w.canon.beats(day: "2026-12-15")
        check("D1 a valid beat is admitted and saved as a haiku beat for its who", r.admitted.count == 1 && saved.count == 1 && saved[0].author == .haiku && saved[0].who == ["e0123456789ab"] && saved[0].state == .planned)
        check("D1 the gist about the busy current is kept as a haiku gist", r.interpretations == 1 && w.canon.liveInterpretations(now: now).map(\.gist) == ["a busy stretch, so honey for the road"])
        check("D1 the summary and the thread come back for the world to write", r.summary == "Orrin asks about the honey run." && r.thread == .open("the honey run"))
        check("D1 an entity in an admitted beat is seen", w.canon.entity("e0123456789ab")?.state == .here)
    }

    // A beat names as many entities as it needs: four cast ids are saved, in order.
    do {
        let w = world()
        let ids = ["e0123456789ab", "e0123456789ac", "e0123456789ad", "e0123456789ae"]
        for (i, id) in ids.enumerated() where i > 0 {
            w.store.saveEntity(CanonEntity(id: id, role: .figure, name: ["Orrin", "Wanda", "Ada", "Cyrus", "Enid"][i], kind: "neighbor", trait: "quick to laugh", look: "hand-work", origin: .director, state: .here, madeAt: now, seenAt: now))
        }
        let r = Director.apply(reply(beats: [beat(ids, "Orrin, Wanda, Ada and Cyrus gather at the creek.", "Four at the creek.", kind: .moment)]),
                               canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let saved = w.canon.beats(day: "2026-12-15")
        check("D1 a beat naming four cast ids is admitted and saved with all four, in order", r.admitted.count == 1 && saved.count == 1 && saved[0].who == ids)
    }

    // 3.10: a setpiece beat gets the setpiece crowd, every other kind none.
    do {
        let w = world()
        _ = Director.apply(reply(beats: [beat(["e0123456789ab"], kind: .setpiece)]), canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let w2 = world()
        _ = Director.apply(reply(beats: [beat(["e0123456789ab"], kind: .meet)]), canon: w2.canon, currents: w2.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let sp = w.canon.beats(day: "2026-12-15"), mt = w2.canon.beats(day: "2026-12-15")
        check("D1 a setpiece is saved with the setpiece crowd and a meet with none", sp.count == 1 && sp[0].crowd == StyleBible.setpieceCrowd && mt.count == 1 && mt[0].crowd == 0)
    }

    // A newcomer is named by the generator and a beat or plant that refers to its ref gets its id (R1's second half).
    do {
        let w = world()
        let r = Director.apply(reply(newcomers: [tinker], beats: [beat(["n1"], "A tinker with a squeaky cart rolls up behind Jeb.", "Squeaky cart here.", cue: .arrive)],
                                     plants: [DirectorPlant(dueDays: 2, kind: "mood", payload: "{\"mood\":\"curious\"}", target: "n1")]),
                               canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let made = w.canon.entities().filter { $0.id != "e0123456789ab" }
        check("D2 a newcomer becomes one entity with a generated name and origin director", made.count == 1 && r.created == made.map(\.id) && made[0].name != "tinker" && made[0].name != "" && made[0].origin == .director && made[0].look == KitLook.encode(KitUpgrade.fromGrammar1("revenuer")) && w.canon.kit(of: made[0]) == KitUpgrade.fromGrammar1("revenuer"))
        check("D2 the beat's who is the new entity id", w.canon.beats(day: "2026-12-15").first?.who == made.map(\.id))
        let plants = w.canon.inspect(spoilers: true).plants
        check("D2 the plant targets the new id, due 2 days out and a day wide", plants.count == 1 && plants[0].targetEntity == made[0].id && plants[0].dueFrom == t(17, 11) && plants[0].dueTo == t(18, 11) && plants[0].author == .haiku)
        check("D2 a seen newcomer is here", w.canon.entity(made[0].id)?.state == .here)
    }
    do {
        let w = world()
        let bad = Kit(form: "dragon", size: "m", main: "red", trim: "wood")
        let r = Director.apply(reply(newcomers: [DirectorNewcomer(ref: "n1", role: .figure, kind: "tinker", trait: "mends carts", kit: bad)], beats: [beat(["n1"], "A tinker rolls up.", "Cart here.")]),
                               canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let made = w.canon.entities().first { $0.id == r.created.first }
        check("R1 a kit outside the vocabulary is replaced by a derived kit and the rest of the reply kept", r.created.count == 1 && r.admitted.count == 1 && made.map { w.canon.kit(of: $0) == KitDerive.derive(id: $0.id, kind: "tinker", role: .figure, trait: "mends carts") } == true)
    }

    // D2 (3.10a): newcomers and crowds carry kits; crowds are not clamped; a beat's place resolves a place ref
    do {
        let w = world()
        let cartKit = Kit(form: "object", size: "m", main: "wood", trim: "grey", parts: ["base": "square"], features: ["wheel"], rests: .on("n1"))
        let springKit = Kit(form: "water", size: "s", main: "denim", trim: "white", parts: ["base": "spout"])
        let newcomers = [DirectorNewcomer(ref: "n1", role: .figure, kind: "tinker", trait: "mends carts"),
                         DirectorNewcomer(ref: "n2", role: .thing, kind: "cart", trait: "squeaks", kit: cartKit),
                         DirectorNewcomer(ref: "n3", role: .place, kind: "spring", trait: "cool and clear", kit: springKit)]
        let b = DirectorBeat(kind: .setpiece, cue: .road, line: "A tinker and a cart gather a crowd by the spring.", short: "Crowd at the spring.", who: ["n1", "n2"], place: "n3", crowd: 12)
        let r = Director.apply(reply(newcomers: newcomers, beats: [b]), canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let made = r.created.compactMap { w.canon.entity($0) }
        let saved = w.canon.beats(day: "2026-12-15")
        check("D2 every newcomer has a kit in grammar 2: none given is derived, a given kit is kept", made.count == 3 && made.allSatisfy { $0.look.hasPrefix("{\"b\":2,\"g\":2,\"kit\":{") }
              && w.canon.kit(of: made[0]) == KitDerive.derive(id: made[0].id, kind: "tinker", role: .figure, trait: "mends carts") && w.canon.kit(of: made[2]) == springKit)
        check("D2 a kit that rests on a newcomer's ref rests on that entity's id", w.canon.kit(of: made[1]).rests == .on(made[0].id) && w.canon.kit(of: made[1]).features == ["wheel"])
        check("D2 the beat keeps its place (the place entity) and its crowd of 12 whole (no per-beat count)", r.admitted.count == 1 && saved.count == 1 && saved[0].place == made[2].id && saved[0].crowd == 12 && saved[0].who == [made[0].id, made[1].id])
        let w3 = world()
        let free = DirectorBeat(kind: .moment, cue: Cue("by the creek"), line: "Orrin tips his hat.", short: "Orrin tips a hat.", who: ["e0123456789ab"])
        _ = Director.apply(reply(beats: [free]), canon: w3.canon, currents: w3.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        check("D2 a free cue round-trips into the saved beat", w3.canon.beats(day: "2026-12-15").first?.cue == Cue("by the creek"))
        let w4 = world()
        let later = [DirectorNewcomer(ref: "n1", role: .thing, kind: "lantern", trait: "swings", kit: Kit(form: "object", size: "s", main: "wood", trim: "grey", parts: ["base": "square"], rests: .on("n2"))),
                     DirectorNewcomer(ref: "n2", role: .thing, kind: "crate", trait: "squat")]
        let r4 = Director.apply(reply(newcomers: later, beats: [beat(["n1", "n2"], "A lantern sits on a crate.", "Lantern on crate.")]), canon: w4.canon, currents: w4.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let made4 = r4.created.compactMap { w4.canon.entity($0) }
        check("D2 a newcomer's on: may name a later newcomer ref of the reply (it becomes that entity's id)", made4.count == 2 && w4.canon.kit(of: made4[0]).rests == .on(made4[1].id))
        let w2 = world()
        let two = DirectorBeat(kind: .meet, cue: .road, line: "Orrin waves Jeb down to talk about the honey run.", short: "Honey run, Jeb?", who: ["e0123456789ab"], place: "e0123456789ab", crowd: 2)
        let none = DirectorBeat(kind: .moment, cue: .arrive, line: "Orrin tips his hat.", short: "Orrin tips a hat.", who: ["e0123456789ab"], crowd: -3)
        _ = Director.apply(reply(beats: [two, none]), canon: w2.canon, currents: w2.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let s2 = w2.canon.beats(day: "2026-12-15")
        check("D2 a place ref that is not a place entity is dropped (the beat stays), a reply crowd of 2 is kept and a negative one is 0", s2.count == 2 && s2.allSatisfy { $0.place == nil } && s2.first { $0.kind == .meet }?.crowd == 2 && s2.first { $0.kind == .moment }?.crowd == 0)
    }

    // R4a: every name draw taken, so no entity, and what refers to the ref is dropped.
    do {
        let w = world(taken: { _ in true })
        let r = Director.apply(reply(newcomers: [tinker], beats: [beat(["n1"], "A tinker rolls up.", "Cart here."), beat(["e0123456789ab"])],
                                     plants: [DirectorPlant(dueDays: 1, kind: "mood", payload: "{\"mood\":\"x\"}", target: "n1")]),
                               canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        check("R4 a newcomer whose draws all collide makes no entity", r.created.isEmpty && w.canon.entities().count == 1)
        check("R4 its beat and plant are dropped and the other beat kept", r.droppedBeats == 1 && r.admitted.count == 1 && r.plants == 0)
    }

    // R4b: a stored Slack name in a text drops that part.
    do {
        let w = world()
        let hit: (String) -> Bool = { $0.lowercased().contains("pike") }
        let r = Director.apply(reply(beats: [beat(["e0123456789ab"], "Orrin says Pike sent him down the road.", "Pike sent me."), beat(["e0123456789ab"], "Orrin tips his hat to Jeb.", "Howdy, Jeb.", kind: .moment, cue: .arrive)],
                                     interpretations: [DirectorInterpretation(current: "busy", gist: "Pike is busy")], summary: "Pike came by.", thread: .open("Pike's route")),
                               canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: hit, now: now)
        check("R4 a beat with a Slack name is dropped and the other kept", r.droppedBeats == 1 && r.admitted.count == 1 && w.canon.beats(day: "2026-12-15").map(\.short) == ["Howdy, Jeb."])
        check("R4 a gist, summary and thread with a Slack name are dropped", r.interpretations == 0 && r.summary == nil && r.thread == .keep)
    }

    // Departs, unknown ids, bad plants.
    do {
        let w = world()
        let r = Director.apply(reply(beats: [beat(["e00000000000z"]), beat(["e0123456789ab", "n9", "e0123456789ab"])], departs: ["e0123456789ab", "e9999999999ff"],
                                     plants: [DirectorPlant(dueDays: 5, kind: "mood", payload: "{}", target: nil), DirectorPlant(dueDays: 2, kind: "Bad Kind", payload: "{}", target: nil)]),
                               canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        check("D3 a beat for an unknown who is dropped", r.droppedBeats == 2 && r.admitted.isEmpty)
        check("D3 a depart marks the entity leaving; an unknown id does nothing", r.departed == ["e0123456789ab"] && w.canon.entity("e0123456789ab")?.state == .leaving)
        check("D3 a plant out of window or shape is dropped", r.plants == 0)
    }

    // R5: step wraps the cadence.
    func input(_ at: Date, asks: [AskRecord] = [], triggers: [Date] = [], creative: Bool = true) -> CadenceInput {
        CadenceInput(now: at, calendar: cal, hours: (8, 17), firstActivity: nil, lastActivity: nil, asks: asks, triggers: triggers, creative: creative)
    }
    let written = AskRecord(slot: "am", at: t(15, 11), tries: 1, state: .written, id: "a0123456789ab")
    check("R5 an ask is written at the slot", Director.step(input(t(15, 11))) == [.writeAsk("am")])
    check("R5 a written ask waits for its deadline", Director.step(input(t(15, 11, 5), asks: [written])) == [.wait(t(15, 11, 15))])
    check("R5 at +15 minutes the slot goes local and names the ask row", Director.step(input(t(15, 11, 15), asks: [written])) == [.planLocal(slot: "am", markAskID: "a0123456789ab")])
    let declined = AskRecord(slot: "am", at: t(15, 11), tries: 1, state: .declined, id: "a0123456789ab")
    check("R5 a declined ask goes local at once and names the ask row", Director.step(input(t(15, 11, 3), asks: [declined])) == [.planLocal(slot: "am", markAskID: "a0123456789ab")])
    let markedLocal = AskRecord(slot: "am", at: t(15, 11), tries: 1, state: .local, id: "a0123456789ab")
    check("R5 once marked local the declined slot is not planned again", Director.step(input(t(15, 11, 4), asks: [markedLocal])) == [.wait(t(15, 14))])
    check("R5 with Creative off the slot goes local with no row to mark", Director.step(input(t(15, 11), creative: false)) == [.planLocal(slot: "am", markAskID: nil)])
    check("R5 nothing due gives no action", Director.step(input(t(15, 18), asks: [AskRecord(slot: "am", at: t(15, 11), tries: 1, state: .answered), AskRecord(slot: "pm", at: t(15, 14), tries: 1, state: .answered)])).isEmpty)

    // R6: the outage count.
    do {
        func fail(_ s: OutageState, _ day: Int) -> OutageState { Outage.settle(s, day: t(day, 12), asks: [AskRecord(slot: "am", at: t(day, 11), tries: 1, state: .local)], calendar: cal) }
        func ok(_ s: OutageState, _ day: Int) -> OutageState { Outage.settle(s, day: t(day, 12), asks: [AskRecord(slot: "am", at: t(day, 11), tries: 1, state: .answered)], calendar: cal) }
        var s = OutageState()
        s = fail(s, 10); s = fail(s, 11)
        check("R6 two failing days do not raise the flag", s.days == 2 && !s.flag)
        s = fail(s, 14)   // Mon 14th, after the weekend
        check("R6 the third consecutive failing working day raises it", s.days == 3 && s.flag && s.lastDay == "2026-12-14")
        s = ok(s, 15)
        check("R6 an answered day resets it", s.days == 0 && !s.flag)
        var w = OutageState(days: 2, lastDay: "2026-12-11")
        w = Outage.settle(w, day: t(12, 12), asks: [AskRecord(slot: "am", at: t(12, 11), tries: 1, state: .local)], calendar: cal)   // Saturday
        check("R6 a weekend day counts neither way", w.days == 2 && w.lastDay == "2026-12-12")
        w = Outage.settle(w, day: t(14, 12), asks: [], calendar: cal)
        check("R6 a working day with no ask sent counts neither way", w.days == 2)
        check("R6 a local row with no ask (0 tries) is not a failure", Outage.settle(OutageState(), day: t(15, 12), asks: [AskRecord(slot: "am", at: t(15, 11), tries: 0, state: .local)], calendar: cal).days == 0)
        check("R6 a day already counted is not counted twice", fail(fail(OutageState(), 15), 15).days == 1)
    }

    // R7: a local-only run and a run whose asks all fail give the same beats (so the same lines on screen).
    func runDays(asking: Bool) -> [String] {
        let clock = ManualSimClock(now: t(15, 7, 55), calendar: cal)
        let store = InMemoryCanonStore(seed: 0x57)
        let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), currentsSeed: 0x4A45_4253, canonStore: store)
        for _ in 0..<12 { sim.ingest(.signal(Signal(kind: .busyStretch, source: .sessions, count: 3, at: clock.now))) }
        var asks: [AskRecord] = []
        var serial = 0
        for day in [15, 16] {
            var minute = t(day, 7, 55)
            while minute < t(day, 17, 30) {
                clock.now = minute
                var progressed = true
                while progressed {
                    progressed = false
                    for a in Director.step(CadenceInput(now: minute, calendar: cal, hours: (8, 17), firstActivity: nil, lastActivity: nil, asks: asks.filter { cal.isDate($0.at, inSameDayAs: minute) }, triggers: [], creative: asking)) {
                        switch a {
                        case .writeAsk(let slot): serial += 1; asks.append(AskRecord(slot: slot, at: minute, tries: 1, state: .written, id: "a\(String(format: "%012x", serial))")); progressed = true
                        case .planLocal(let slot, let mark):
                            sim.planLocal(slot: slot)
                            if let mark, let i = asks.firstIndex(where: { $0.id == mark }) { asks[i] = AskRecord(slot: asks[i].slot, at: asks[i].at, tries: asks[i].tries, state: .local, id: mark) }
                            else { asks.append(AskRecord(slot: slot, at: minute, tries: 0, state: .local)) }
                            progressed = true
                        case .wait: break
                        }
                    }
                }
                minute = minute.addingTimeInterval(60)
            }
        }
        return ["2026-12-15", "2026-12-16"].flatMap { d in store.loadBeats(day: d).map { "\($0.kind.rawValue) \($0.cue.text) \($0.line) | \($0.short)" } }
    }
    let localOnly = runDays(asking: false), failing = runDays(asking: true)
    check("R7 the local run planned some beats", !localOnly.isEmpty)
    check("R7 a run whose asks all fail shows the same lines as a local-only run", localOnly == failing)
}
