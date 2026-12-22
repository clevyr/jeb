// Chunk 3.13 tests for the StoryPlugin add-ons (the host, disable and enable), compiled with jebsim-test.swift by
// run-jebsim-test.sh. main.swift calls runPluginTests. In-memory canon store, a fixture add-on, America/Chicago; no I/O.
import Foundation
import JebSim

private final class FixturePlugin: StoryPlugin {
    let id: String
    var proposal = StoryPluginProposal()
    var seen: [StoryPluginContext] = []
    init(_ id: String) { self.id = id }
    func propose(_ context: StoryPluginContext) -> StoryPluginProposal { seen.append(context); return proposal }
}

func runPluginTests(_ check: (String, Bool) -> Void) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    // Tuesday 2026-12-15.
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 11))!
    let orrin = "e0123456789ab", spring = "e0123456789ac"

    func entity(_ id: String, _ name: String, plugin: String = "core", role: EntityRole = .figure, state: EntityState = .here, seen: Date? = nil) -> CanonEntity {
        CanonEntity(id: id, role: role, name: name, kind: role == .place ? "spring" : "peddler", trait: "sells honey", look: "hand-work",
                    origin: plugin == "core" ? .director : .addon, plugin: plugin, state: state, daysSeen: 1, madeAt: now, seenAt: seen ?? now)
    }
    func world() -> (store: InMemoryCanonStore, canon: Canon, currents: Currents, host: StoryPluginHost) {
        let store = InMemoryCanonStore(seed: 0x57)
        let currents = Currents(seed: 0x4A45_4253)
        currents.feed(Signal(kind: .busyStretch, source: .sessions, count: 3, at: now))
        store.saveEntity(entity(orrin, "Orrin"))
        store.saveEntity(entity(spring, "Cold Spring", role: .place))
        let canon = Canon(store: store, seed: 0x4A45_4253, theme: .appalachian, calendar: cal)
        return (store, canon, currents, StoryPluginHost(canon: canon))
    }
    func run(_ w: (store: InMemoryCanonStore, canon: Canon, currents: Currents, host: StoryPluginHost), slackHit: (String) -> Bool = { _ in false }) -> [String: ApplyResult] {
        w.host.run(currents: w.currents, fit: Fit30(), slackHit: slackHit, now: now)
    }
    func beat(_ who: [String], _ line: String, _ short: String, cue: Cue = .road, place: String? = nil) -> DirectorBeat {
        DirectorBeat(kind: .moment, cue: cue, line: line, short: short, who: who, place: place)
    }
    let tinker = DirectorNewcomer(ref: "n1", role: .figure, kind: "tinker", trait: "mends carts")

    // P1: a host run takes proposals through the gate.
    do {
        let w = world()
        let fix = FixturePlugin("fix")
        check("P1 the host refuses core, an empty id, a 65 character id and a duplicate",
              !w.host.register(FixturePlugin("core")) && !w.host.register(FixturePlugin("")) && !w.host.register(FixturePlugin(String(repeating: "a", count: 65)))
              && w.host.register(fix) && !w.host.register(FixturePlugin("fix")) && w.host.register(FixturePlugin(String(repeating: "a", count: 64))))
        fix.proposal = StoryPluginProposal(newcomers: [tinker], beats: [
            beat(["n1"], "A tinker rolls up with a cart.", "A tinker rolls up.", place: spring),
            beat(["n1"], "The tinker will mend a cart.", "Cart soon.", cue: .arrive),
            beat([orrin], "Orrin tips his hat.", "Orrin tips a hat.", cue: .camp),
            beat(["n1"], "Pike sent the tinker down the road.", "Pike sent me.", cue: .home)])
        let before = w.canon.entity(orrin)
        let r = run(w, slackHit: { $0.contains("Pike") })["fix"] ?? ApplyResult()
        let saved = w.canon.beats(day: "2026-12-15")
        check("P1 the good beat is admitted and the future tense one rejected with the gate's reason", r.admitted.count == 1 && r.rejected.map(\.why) == [.futureTense("will")])
        check("P1 only the admitted beat is saved, as a local beat", saved.map(\.id) == r.admitted && saved.first?.author == .local && saved.first?.short == "A tinker rolls up.")
        let made = r.created.first.flatMap { w.canon.entity($0) }
        check("P1 the newcomer has origin addon and the plugin id", made?.origin == .addon && made?.plugin == "fix" && saved.first?.who == r.created)
        check("P1 a beat naming a core entity and a Slack-name hit are dropped, the core entity unchanged", r.droppedBeats == 2 && w.canon.entity(orrin) == before)
        check("P1 a core place is not the add-on's to use: the beat keeps no place", saved.first != nil && saved.first?.place == nil)
        fix.proposal = StoryPluginProposal(newcomers: ["n1", "n2", "n3"].map { DirectorNewcomer(ref: $0, role: .figure, kind: "tinker", trait: "mends carts") })
        check("P1 newcomers are capped per run", run(w)["fix"]?.created.count == Limits.newcomersPerRun)
    }

    // P2: disable.
    let mine = ["e00000000f001", "e00000000f002", "e00000000f003", "e00000000f004", "e00000000f005"]
    let states: [EntityState] = [.new, .here, .leaving, .dormant, .gone]
    let other = "e00000000f009"
    func stocked() -> (w: (store: InMemoryCanonStore, canon: Canon, currents: Currents, host: StoryPluginHost), fix: FixturePlugin) {
        let w = world()
        let fix = FixturePlugin("fix")
        _ = w.host.register(fix)
        _ = w.host.register(FixturePlugin("other"))
        for (i, id) in mine.enumerated() { w.store.saveEntity(entity(id, ["Wanda", "Ada", "Cyrus", "Enid", "Levi"][i], plugin: "fix", state: states[i])) }
        w.store.saveEntity(entity(other, "Hollis", plugin: "other"))
        return (w, fix)
    }
    do {
        let (w, fix) = stocked()
        let before = w.canon.entities()
        check("P2 disabling core or an unknown id is refused and changes nothing", !w.host.disable("core") && !w.host.disable("nope") && w.canon.entities() == before && w.canon.off.isEmpty)
        check("P2 the add-on is disabled", w.host.disable("fix"))
        let expected = before.map { e -> CanonEntity in
            var e = e
            if e.plugin == "fix" && e.state != .gone { e.state = .dormant }
            return e
        }
        check("P2 its new, here and leaving entities are dormant, gone stays gone and every other entity is untouched", w.canon.entities() == expected)
        _ = run(w)
        check("P2 a disabled add-on is not run", fix.seen.isEmpty)
        check("P2 see and depart refuse its entities", w.canon.see(mine[0], now: now) == nil && w.canon.depart(mine[0], now: now) == nil)

        let reply = DirectorReply(id: "a0123456789ab", summary: "Wanda waits.", thread: .keep, newcomers: [],
                                  beats: [beat([mine[0]], "Wanda waves Jeb down.", "Howdy, Jeb."), beat([orrin], "Orrin tips his hat.", "Orrin tips a hat.", cue: .arrive)],
                                  departs: [mine[1]], interpretations: [], plants: [DirectorPlant(dueDays: 1, kind: "mood", payload: "{}", target: mine[0])], wants: [])
        let r = Director.apply(reply, canon: w.canon, currents: w.currents, fit: Fit30(), slackHit: { _ in false }, now: now)
        check("P2 a Haiku reply naming one drops that beat and plant and departs nothing",
              r.droppedBeats == 1 && r.admitted.count == 1 && r.departed.isEmpty && r.plants == 0 && w.canon.entity(mine[0])?.state == .dormant && w.canon.entity(mine[1])?.state == .dormant)

        let cast = Spotlight.build(SpotlightInput(entities: w.canon.entities().map { SpotlightEntity(id: $0.id, kind: $0.kind, name: $0.name, role: $0.role.rawValue, state: $0.state.rawValue, anchor: $0.anchor, seenAt: $0.seenAt, plugin: $0.plugin) },
                                                  currents: [], gists: [], recent: [], thread: nil, theme: "appalachian", slot: "am", day: "2026-12-15", at: now, id: "a0123456789ab", off: w.canon.off)).ask.cast
        check("P2 Spotlight does not list them", Set(cast.map(\.id)) == [orrin, spring, other])
    }
    // The local director, with the add-on on (the control) and off: its dormant entity is tied to the live current and is a due plant's target.
    do {
        func plan(off: Bool) -> (beats: [StoryBeat], state: EntityState?) {
            let (w, _) = stocked()
            if off { _ = w.host.disable("fix") }
            let c = w.currents.live(now: now).first!
            w.currents.link(entity: mine[3], current: c.id, weightMilli: 900)
            _ = w.canon.plant(author: .local, kind: "mood", target: mine[3], payload: "{}", dueFrom: now.addingTimeInterval(-5 * 86_400), dueTo: now.addingTimeInterval(-3 * 86_400), now: now.addingTimeInterval(-6 * 86_400))
            let p = StoryLocal.plan(slot: "am", now: now, currents: w.currents, canon: w.canon, fit: Fit30())
            return (p.beats, w.canon.entity(mine[3])?.state)
        }
        let on = plan(off: false), off = plan(off: true)
        check("P2 control: with the add-on on, the local plan returns its dormant entity", on.beats.contains { $0.kind == .return && $0.who == [mine[3]] })
        check("P2 a local plan does not return or name it, and it stays dormant", !off.beats.isEmpty && off.state == .dormant
              && !off.beats.contains { b in !Set(b.who).isDisjoint(with: mine) || b.line.contains("Enid") || b.short.contains("Enid") })
        check("P2 the sprout about it falls back to its no-target form", off.beats.contains { $0.kind == .moment && $0.who.isEmpty })
    }

    // P3: the context holds nothing but the time, the currents' kinds and strengths and the add-on's own live entities.
    do {
        let (w, fix) = stocked()
        _ = run(w)
        let ctx = fix.seen.first
        func labels(_ v: Any) -> [String] { Mirror(reflecting: v).children.compactMap(\.label) }
        check("P3 the context has only now, currents and entities", ctx.map(labels) == ["now", "currents", "entities"])
        check("P3 a current has only its kind and strength", ctx?.currents.first.map(labels) == ["kind", "strength"] && ctx?.currents.first?.kind == .busy)
        check("P3 the entities are the add-on's own, gone ones left out", ctx?.entities.map(\.id) == Array(mine.prefix(4)))
    }

    // P4: enable.
    do {
        let (w, fix) = stocked()
        check("P4 enabling an add-on that is on wakes nothing", w.host.enable("fix", now: now) && w.canon.entity(mine[3])?.state == .dormant)
        _ = w.host.disable("fix")
        let asleep = w.canon.entities()
        let later = now.addingTimeInterval(10 * 86_400)
        check("P4 an unknown id cannot be enabled", !w.host.enable("nope", now: later))
        check("P4 the add-on is enabled", w.host.enable("fix", now: later) && w.canon.off.isEmpty)
        let expected = asleep.map { e -> CanonEntity in
            var e = e
            if e.plugin == "fix" && e.state == .dormant { e.state = .here; e.seenAt = later }
            return e
        }
        check("P4 its dormant entities are here and seen now, days seen and anchor unchanged", w.canon.entities() == expected)
        w.canon.sweep(now: later)
        check("P4 a sweep at the same time leaves them here", w.canon.entities().filter { $0.plugin == "fix" && $0.state == .here }.count == 4)
        _ = run(w)
        check("P4 the add-on runs again", fix.seen.count == 1)
    }
}
