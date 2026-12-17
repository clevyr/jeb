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
    let tinker = DirectorNewcomer(ref: "n1", role: .figure, kind: "tinker", trait: "mends anything but his own cart", look: "revenuer")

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

    // A newcomer is named by the generator and a beat or plant that refers to its ref gets its id (R1's second half).
    do {
        let w = world()
        let r = Director.apply(reply(newcomers: [tinker], beats: [beat(["n1"], "A tinker with a squeaky cart rolls up behind Jeb.", "Squeaky cart here.", cue: .arrive)],
                                     plants: [DirectorPlant(dueDays: 2, kind: "mood", payload: "{\"mood\":\"curious\"}", target: "n1")]),
                               canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        let made = w.canon.entities().filter { $0.id != "e0123456789ab" }
        check("D2 a newcomer becomes one entity with a generated name and origin director", made.count == 1 && r.created == made.map(\.id) && made[0].name != "tinker" && made[0].name != "" && made[0].origin == .director && made[0].look == "revenuer")
        check("D2 the beat's who is the new entity id", w.canon.beats(day: "2026-12-15").first?.who == made.map(\.id))
        let plants = w.canon.inspect(spoilers: true).plants
        check("D2 the plant targets the new id, due 2 days out and a day wide", plants.count == 1 && plants[0].targetEntity == made[0].id && plants[0].dueFrom == t(17, 11) && plants[0].dueTo == t(18, 11) && plants[0].author == .haiku)
        check("D2 a seen newcomer is here", w.canon.entity(made[0].id)?.state == .here)
    }
    do {
        let w = world()
        let r = Director.apply(reply(newcomers: [DirectorNewcomer(ref: "n1", role: .figure, kind: "tinker", trait: "mends carts", look: "no-such-look")], beats: [beat(["n1"], "A tinker rolls up.", "Cart here.")]),
                               canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        check("R1 an unknown look is dropped and the rest of the reply kept", r.created.count == 1 && r.admitted.count == 1)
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
        return ["2026-12-15", "2026-12-16"].flatMap { d in store.loadBeats(day: d).map { "\($0.kind.rawValue) \($0.cue.rawValue) \($0.line) | \($0.short)" } }
    }
    let localOnly = runDays(asking: false), failing = runDays(asking: true)
    check("R7 the local run planned some beats", !localOnly.isEmpty)
    check("R7 a run whose asks all fail shows the same lines as a local-only run", localOnly == failing)
}
