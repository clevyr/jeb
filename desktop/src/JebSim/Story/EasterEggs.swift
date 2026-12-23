// EasterEggs: rare, unannounced visitors (docs/design/story-engine.md chunk 3.16). A visit is a pure function of the world's seed and
// the local day, so it lands in the same place after a restart with nothing saved. It is never canon and never an entity. A new egg is
// one row in `EasterEggs.all`. Foundation only.

import Foundation

public struct EasterEgg {
    public let id: String
    public let name: String
    /// A day comes up one time in `odds`, before the cooldown.
    public let odds: Int
    /// The least whole days between two visits.
    public let cooldown: Int
    public let kit: Kit
    /// Bubble lines. The bubble is Jeb's, so each one is Jeb telling what the visitor said.
    public let lines: [String]
    public init(id: String, name: String, odds: Int, cooldown: Int, kit: Kit, lines: [String]) {
        self.id = id; self.name = name; self.odds = odds; self.cooldown = cooldown; self.kit = kit; self.lines = lines
    }
}

public struct EggVisit: Equatable {
    public let egg: String
    public let name: String
    public let start: Date, end: Date
    public let line: String
    public let cast: StageCast
}

public enum EasterEggs {
    /// How long a visit lasts, in seconds.
    public static let span: TimeInterval = 120
    /// The local hours a visit can start in.
    public static let hours = 9...16

    public static let all: [EasterEgg] = [
        EasterEgg(id: "dandy", name: "Macho Man Randy Cabbage", odds: 12, cooldown: 5,
                  kit: Kit(form: "person", size: "l", main: "purple", trim: "yellow",
                           parts: ["build": "broad", "skin": "tan", "hair": "long", "beard": "short", "hat": "brim", "lower": "trousers"]),
                  lines: ["Macho Man Randy Cabbage hollers: Bow to the row!",
                          "Randy Cabbage hollers: I flexed and corn grew!",
                          "Randy Cabbage roars: My cape has its own barn!",
                          "Randy Cabbage bellows: I out-crowed the rooster!",
                          "Randy Cabbage struts by: Fear the coleslaw!",
                          "Randy Cabbage hollers: No fence holds this leaf!"]),
    ]

    /// The visit on `date`'s local day, nil on most days. When two eggs fall on one day the earlier row's comes.
    public static func visit(on date: Date, seed: UInt64, calendar: Calendar, eggs: [EasterEgg] = all) -> EggVisit? {
        for egg in eggs where due(egg, on: date, seed: seed, calendar: calendar) {
            let day = dateKey(of: date, calendar: calendar)
            let second = Int(roll("start", egg, day, seed) % UInt64(hours.count * 3600))
            guard let start = calendar.date(bySettingHour: hours.lowerBound + second / 3600, minute: second / 60 % 60, second: second % 60, of: date) else { continue }
            let line = egg.lines[Int(roll("line", egg, day, seed) % UInt64(egg.lines.count))]
            let figure = StageKit(id: "egg:" + egg.id, kit: egg.kit.json, rests: egg.kit.rests.text)
            return EggVisit(egg: egg.id, name: egg.name, start: start, end: start.addingTimeInterval(span), line: line,
                            cast: StageCast(beat: "egg:\(egg.id):\(day)", people: [figure], things: [], crowd: [], place: nil))
        }
        return nil
    }

    /// The first visit that ends after `date`, looking at most `days` days on.
    public static func next(after date: Date, seed: UInt64, calendar: Calendar, days: Int = 366) -> EggVisit? {
        for i in 0...days {
            guard let d = calendar.date(byAdding: .day, value: i, to: date) else { continue }
            if let v = visit(on: d, seed: seed, calendar: calendar), v.end > date { return v }
        }
        return nil
    }

    /// A day the egg comes up on, with none of the `cooldown` days before it coming up. Looking at the draws, not at the visits, keeps
    /// this from reaching back without end; the price is that a run of close draws gives one visit, at its first.
    private static func due(_ egg: EasterEgg, on date: Date, seed: UInt64, calendar: Calendar) -> Bool {
        func up(_ back: Int) -> Bool {
            guard let d = calendar.date(byAdding: .day, value: -back, to: date) else { return false }
            return roll("day", egg, dateKey(of: d, calendar: calendar), seed) % UInt64(egg.odds) == 0
        }
        return up(0) && !(0..<egg.cooldown).contains { up($0 + 1) }
    }

    private static func roll(_ what: String, _ egg: EasterEgg, _ day: String, _ seed: UInt64) -> UInt64 {
        Currents.mix(Plants.fnv1a("\(seed)|egg|\(egg.id)|\(day)|\(what)"))
    }
}
