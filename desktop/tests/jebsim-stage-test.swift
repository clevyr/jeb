// Chunk 3.10b tests for StageBudget (B1 to B7), compiled with jebsim-test.swift by run-jebsim-test.sh. main.swift calls runStageTests.
// B1 and B6 go through the real Sim (a saved beat resolves into the road view's cast); the rest read StageBudget on built casts.
import Foundation
import JebSim

func runStageTests(_ check: (String, Bool) -> Void) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    let t1 = Date(timeIntervalSince1970: 1_780_000_000)
    let day = dateKey(of: t1, calendar: cal)

    func kit(_ form: String, _ rests: Kit.Rests = .ground) -> Kit {
        switch form {
        case "person": return Kit(form: "person", size: "m", main: "green", trim: "wood", parts: ["build": "slim", "skin": "pale"], rests: rests)
        case "building": return Kit(form: "building", size: "m", main: "red", trim: "wood", parts: ["base": "square", "top": "gabled"], rests: rests)
        default: return Kit(form: "object", size: "s", main: "wood", trim: "grey", parts: ["base": "square"], rests: rests)
        }
    }

    // B1/B6: five named (three people, two things), a place and a crowd of 30 through the Sim.
    let clock = ManualSimClock(now: t1, calendar: cal)
    let store = InMemoryCanonStore(seed: 41)
    let sim = Sim(clock: clock, config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit30(), canonStore: store)
    var ids: [String] = []
    for i in 0..<5 {
        let isPerson = i % 2 == 0
        let e = CanonEntity(id: "e0000000000a\(i)", role: isPerson ? .figure : .thing, name: "N\(i)", kind: isPerson ? "walker" : "crate", trait: "", look: KitLook.encode(kit(isPerson ? "person" : "object")),
                            origin: .local, state: .here, madeAt: t1, seenAt: t1)
        store.saveEntity(e); ids.append(e.id)
    }
    let hall = CanonEntity(id: "e0000000000b0", role: .place, name: "The Hall", kind: "hall", trait: "", look: KitLook.encode(kit("building")), origin: .local, state: .here, madeAt: t1, seenAt: t1)
    store.saveEntity(hall)
    let beatID = "b0000000000g1"
    // who order is not people-first: thing, person, person, thing, person.
    let who = [ids[1], ids[0], ids[2], ids[3], ids[4]]
    let beat = StoryBeat(id: beatID, day: day, at: t1.addingTimeInterval(-60), duration: 90, kind: .setpiece, who: who, cue: .road, line: "A crowd gathers at the hall.", short: "A crowd at the hall.", author: .local, crowd: 30, place: hall.id)
    store.saveBeat(beat)
    sim.ingest(.live(["aa11": LiveRecord(["v": 1, "at": clock.now.timeIntervalSince1970 * 1000, "frame": 0, "event": ["id": "storm", "dur": 60, "t": 10, "v": 1]])!]))
    clock.advance(to: t1.addingTimeInterval(300))
    clock.advance(to: t1.addingTimeInterval(311))
    let before = store.loadBeats(day: day)
    guard let cast = sim.snapshot().story.cast else { check("B1 the road view carries the beat's cast", false); return }
    check("B1 the cast holds all 5 named (3 people, 2 things), the place and the whole crowd of 30, in who order",
          cast.people.count == 3 && cast.things.count == 2 && cast.crowd.count == 30 && cast.place?.id == hall.id && cast.order == who)

    // Snug region: room for 6 units, so the named are all drawn, the place too, and the crowd gets nothing.
    let narrow = StageBudget.choose(cast, slot: .stay, room: 72)
    check("B2 on a snug region all named are drawn in who order, the place too, and the crowd is cut to none",
          narrow.named.map(\.id) == who && narrow.place?.id == hall.id && narrow.crowd.isEmpty && narrow.people == 3 && narrow.things == 2)
    // A region with room for 10 units: 5 named and the place leave 4 for the crowd, which are the first 4 of the cast's.
    let mid = StageBudget.choose(cast, slot: .stay, room: 120)
    check("B3 a region of 10 units gives the crowd what is left after the named and the place (4), the first 4 of the cast's",
          mid.crowd.count == 4 && mid.crowd == Array(cast.crowd.prefix(4)) && mid.named.count == 5 && mid.place != nil)
    // The road's budget (14) caps a wide region: 14 - 5 - 1 = 8.
    let wide = StageBudget.choose(cast, slot: .road, room: 400)
    check("B4 a wide road region is held to the slot's budget (14 sprites: 5 named, the place and 8 of the crowd)", wide.crowd.count == 8 && wide.crowdNamed == 30)
    check("B4 the debug form says drawn over named", wide.debug(of: cast) == "p3/3 t2/2 c8/30 place=building" && narrow.debug(of: cast) == "p3/3 t2/2 c0/30 place=building")

    // B5: no place and no crowd is just the named; an empty order falls back to people then things; a cast of nothing but a crowd is cut too.
    let plain = StageCast(beat: "b1", people: Array(cast.people), things: Array(cast.things), crowd: [], place: nil)
    let p = StageBudget.choose(plain, slot: .arrive, room: 200)
    check("B5 with no order the people come first, then the things; no place and no crowd draws only the named, debug says place=-",
          p.named.map(\.id) == cast.people.map(\.id) + cast.things.map(\.id) && p.place == nil && p.crowd.isEmpty && p.debug(of: plain) == "p3/3 t2/2 c0/0 place=-")
    let onlyCrowd = StageCast(beat: "b2", people: [], things: [], crowd: cast.crowd, place: nil)
    check("B5 a crowd alone takes the whole slot budget of a roomy region and at least one unit of a tiny one",
          StageBudget.choose(onlyCrowd, slot: .arrive, room: 300).crowd.count == 12 && StageBudget.choose(onlyCrowd, slot: .arrive, room: 3).crowd.count == 1)

    // B6: choosing never writes back: the saved beat, the entities and the cast are unchanged.
    _ = StageBudget.choose(cast, slot: .stay, room: 60)
    check("B6 the saved beat (30 in the crowd, 5 named, the place) and the cast are unchanged by the budget",
          store.loadBeats(day: day) == before && store.loadBeats(day: day).first?.crowd == 30 && store.loadBeats(day: day).first?.who == who && sim.snapshot().story.cast == cast)

    // B7: the named are cut to what fits too. Room for 5 units with a place leaves 4 named (the first 4 in who order), no crowd.
    let tight = StageBudget.choose(cast, slot: .stay, room: 60)
    check("B7 on a narrow region the named are cut to the first 4 in who order, the place kept, no crowd, debug says drawn over cast",
          tight.named.map(\.id) == Array(who.prefix(4)) && tight.place?.id == hall.id && tight.crowd.isEmpty
          && tight.debug(of: cast) == "p2/3 t2/2 c0/30 place=building")
    // Twenty named people in a 12-unit stay region with a place: 11 drawn, in who order; with no room at all, one is still drawn.
    let many = (0..<20).map { StageKit(id: "e00000000m\(String(format: "%03d", $0))", kit: KitLook.encode(kit("person")), rests: "ground") }
    let crowded = StageCast(beat: "b3", people: many, things: [], crowd: cast.crowd, place: cast.place, order: many.reversed().map(\.id))
    let big = StageBudget.choose(crowded, slot: .stay, room: 400)
    check("B7 twenty named in a 12-unit region with a place draw the first 11 in who order and no crowd",
          big.named.map(\.id) == Array(many.reversed().map(\.id).prefix(11)) && big.crowd.isEmpty && big.people == 11 && big.debug(of: crowded) == "p11/20 t0/0 c0/30 place=building")
    check("B7 a region with no room still draws one named",
          StageBudget.choose(crowded, slot: .stay, room: 3).named.count == 1)
    check("B7 cutting the named never writes back: the saved beat still holds all 5 named and the crowd of 30",
          store.loadBeats(day: day) == before && sim.snapshot().story.cast == cast)
}
