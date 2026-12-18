// The Stage's render budget (docs/design/story-engine.md 2.9 and 2.14, chunk 3.10b). A beat holds any number of named entities and any
// crowd; the Stage draws what fits its region. Named cast first, cut to what fits (in the beat's `who` order), then the place backdrop, then as much crowd as
// fits. Pure and render-only: it reads a cast and gives back what to draw; it never writes to the beat or the canon.

import Foundation

/// What the Stage draws of a cast.
public struct StageChoice: Equatable {
    public let named: [StageKit]    // the people and things drawn (the first that fit), in `who` order
    public let place: StageKit?     // the backdrop
    public let crowd: [StageKit]    // the crowd members drawn (the first of the cast's crowd)
    public let people: Int          // how many of `named` are people
    public let things: Int
    public let crowdNamed: Int      // the cast's whole crowd

    /// The measuring form: `p2/2 t1/1 c4/30 place=building` (drawn over the cast's, "place=-" when there is none).
    public func debug(of cast: StageCast) -> String {
        "p\(people)/\(cast.people.count) t\(things)/\(cast.things.count) c\(crowd.count)/\(crowdNamed) place=\(place == nil ? "-" : placeForm(place!))"
    }

    private func placeForm(_ k: StageKit) -> String { Kit.parse(k.kit)?.form ?? "?" }

    public static let empty = StageChoice(named: [], place: nil, crowd: [], people: 0, things: 0, crowdNamed: 0)
}

public enum StageBudget {
    /// The sprites a region can hold: the slot's budget, cut to what its width fits (never below one).
    public static func units(slot: CueSlot, room: Int) -> Int {
        let name = slot == .road ? "road" : slot == .arrive ? "arrive" : "stay"
        let budget = StyleBible.stageRegionBudget[name] ?? 12
        return max(1, min(budget, room / max(1, StyleBible.stageSlotWidth)))
    }

    /// Chooses what to draw of `cast` in a region `room` pixels wide for a beat in `slot`. The place is a backdrop and takes one unit; the
    /// named cast takes what fits of the rest, first in `who` order (at least one); the crowd gets what is left (possibly none).
    public static func choose(_ cast: StageCast, slot: CueSlot, room: Int) -> StageChoice {
        let all = cast.people + cast.things
        var named: [StageKit] = []
        for id in cast.order { if let k = all.first(where: { $0.id == id }), !named.contains(where: { $0.id == id }) { named.append(k) } }
        for k in all where !named.contains(where: { $0.id == k.id }) { named.append(k) }
        let budget = units(slot: slot, room: room) - (cast.place == nil ? 0 : 1)
        named = Array(named.prefix(max(1, budget)))
        let left = budget - named.count
        let crowd = Array(cast.crowd.prefix(max(0, left)))
        let peopleIDs = Set(cast.people.map(\.id))
        let people = named.filter { peopleIDs.contains($0.id) }.count
        return StageChoice(named: named, place: cast.place, crowd: crowd, people: people, things: named.count - people, crowdNamed: cast.crowd.count)
    }
}
