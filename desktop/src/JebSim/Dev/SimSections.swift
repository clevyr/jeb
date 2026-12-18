// The pure rule sections of a sim-day script (measuring and tests only): looks, days, moon and parse. They print through a
// sink and read the calendar and the fixture stores through what is handed in, so the app's Bench mode and the JebSim test
// run the same code. (The audit section needs the art and stays in the app.)

import Foundation

/// The parts of a store file a section reads, already parsed: the farm object, each live record (a value that is not
/// an object stays as is), the areas object, and whether the store holds a `story` ring (the parse section skips those: they are the
/// story fixtures, read by their own runners).
public typealias SimStoreParts = (farm: [String: Any]?, live: [String: Any], areas: [String: Any]?, story: Bool)

/// One value as one line, in a fixed order (dictionaries and sets sorted), whatever the type.
public func simDescribe(_ v: Any) -> String {
    let m = Mirror(reflecting: v)
    switch m.displayStyle {
    case .optional:
        return m.children.first.map { simDescribe($0.value) } ?? "nil"
    case .collection:
        return "[" + m.children.map { simDescribe($0.value) }.joined(separator: ",") + "]"
    case .set:
        return "{" + m.children.map { simDescribe($0.value) }.sorted().joined(separator: ",") + "}"
    case .dictionary:
        let pairs = m.children.map { c -> (String, String) in
            let kv = Array(Mirror(reflecting: c.value).children)
            return (simDescribe(kv[0].value), simDescribe(kv[1].value))
        }
        return "{" + pairs.sorted { $0.0 < $1.0 }.map { "\($0.0):\($0.1)" }.joined(separator: ",") + "}"
    case .struct, .class, .tuple:
        let parts = m.children.map { c in c.label.map { "\($0)=\(simDescribe(c.value))" } ?? simDescribe(c.value) }
        return (m.displayStyle == .tuple ? "" : "\(m.subjectType)") + "(" + parts.joined(separator: ",") + ")"
    default:
        if v is String { return String(reflecting: v) }
        return String(describing: v)
    }
}

public struct SimSections {
    let calendar: Calendar
    let out: (String) -> Void
    /// The file names in a folder; the fixture stores among them end in ".store.json".
    let listDir: (String) -> [String]
    /// A fixture store by path, or nil when it cannot be read.
    let readStore: (String) -> SimStoreParts?

    public init(calendar: Calendar, out: @escaping (String) -> Void, listDir: @escaping (String) -> [String], readStore: @escaping (String) -> SimStoreParts?) {
        self.calendar = calendar; self.out = out; self.listDir = listDir; self.readStore = readStore
    }

    /// Runs the section `name` (after its "-- name" line); false when it is not one of these (the caller handles it).
    public func run(_ name: String, _ o: [String: Any], root: String) -> Bool {
        switch name {
        case "looks": looks()
        case "days": days()
        case "moon": moon()
        case "parse": parse(root + "/" + (o["dir"] as? String ?? "src/fixtures"))
        default: return false
        }
        return true
    }

    /// looksOf across every unlock, a week in four months, every half hour; a line only where the looks change.
    func looks() {
        let unlocks = ["creek", "washday", "deer", "woodpile", "garden", "birdhouse", "cardinal", "owl", "butterflies", "drift", "afterrain", "shootingstar",
                       "mug", "midnightcoffee", "lunch", "napchair", "porchlight", "sundayhat", "postcard", "anniversary"]
        var farm = Farm()
        farm.unlocks = unlocks; farm.upgrades = ["chair"]; farm.since = "2024-08-14"; farm.pile = 3
        for (variant, flags) in [("on", (true, true, 3)), ("off", (false, false, 0))] {
            for (year, month) in [(2027, 1), (2026, 4), (2026, 8), (2026, 11)] {
                out("looks \(variant) \(year)-\(month)")
                var prev = ""
                for day in 11...17 {
                    for slot in 0..<48 {
                        guard let t = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: slot / 2, minute: slot % 2 * 30)) else { continue }
                        farm.coffee = dateKey(of: t, calendar: calendar)
                        let list = looksOf(farm, now: t, calendar: calendar, rainbow: flags.0, wet: flags.1, star: flags.2).map { "\($0.id)\($0.n == 0 ? "" : ":\($0.n)")" }.joined(separator: ",")
                        if list != prev {
                            let wd = calendar.component(.weekday, from: t)
                            out("  \(simStamp(t, calendar: calendar).dropLast(3)) wd\(wd) \(list.isEmpty ? "-" : list)")
                            prev = list
                        }
                    }
                }
            }
        }
    }

    /// Day flags, holiday windows and the festival tint at their edge dates.
    func days() {
        var dates = Set<String>()
        func add(_ y: Int, _ m: Int, _ d: Int) {
            guard let t = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) else { return }
            dates.insert(simStamp(t, calendar: calendar))
        }
        for (m, d) in [(10, 24), (10, 25), (10, 26), (11, 25), (11, 26), (11, 27), (12, 19), (12, 20), (12, 26), (12, 27), (2, 1), (2, 2), (2, 3)] { add(2026, m, d) }
        for year in [2026, 2027] {
            for w in Holiday.windows(startYear: year) {
                for day in [w.start, w.coreFrom, w.coreTo, w.end] { for off in [-1, 0, 1] where off == 0 || day == w.start || day == w.end {
                    guard let base = calendar.date(from: DateComponents(year: day.y, month: day.m, day: day.d, hour: 12)),
                          let t = calendar.date(byAdding: .day, value: off, to: base) else { continue }
                    dates.insert(simStamp(t, calendar: calendar))
                } }
            }
        }
        var farm = Farm()
        farm.festival = (d: "2026-10-21", tint: "gold")
        for stamp in dates.sorted() {
            guard let t = simLocal(stamp, calendar: calendar) else { continue }
            let f = DayFlags(t, calendar: calendar)
            out("\(stamp.prefix(10)) pumpkin=\(f.isPumpkin) thanks=\(f.isThanksgiving) xmas=\(f.isChristmas) groundhog=\(f.isGroundhog) holidays=\(Holiday.active(on: t, calendar: calendar).joined(separator: ","))")
        }
        for d in 20...22 {
            if let t = calendar.date(from: DateComponents(year: 2026, month: 10, day: d, hour: 9)) { out("festival 2026-10-\(d) tint=\(farm.festivalTint(now: t, calendar: calendar))") }
        }
    }

    /// The moon's frame for 30 days, and which hours are night.
    func moon() {
        var frames: [String] = []
        for d in 0..<30 {
            guard let t = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1 + d, hour: 12)) else { continue }
            frames.append("\(moonPhase(t))")
        }
        out("moon 2026-12-01..30 \(frames.joined(separator: ""))")
        out("night " + (0..<24).map { isNightHour($0) ? "N" : "d" }.joined())
    }

    /// Farm, LiveRecord and Area as parsed from every fixture store.
    func parse(_ dir: String) {
        let names = listDir(dir).filter { $0.hasSuffix(".store.json") }.sorted()
        for n in names {
            guard let parts = readStore(dir + "/" + n) else { out("\(n): unreadable"); continue }
            if parts.story { continue }
            out("fixture \(n)")
            if let o = parts.farm { out("  \(simDescribe(Farm(o)))") }
            for t in parts.live.keys.sorted() {
                let rec = (parts.live[t] as? [String: Any]).flatMap(LiveRecord.init)
                out("  live:\(t) \(rec.map(simDescribe) ?? "nil")")
            }
            if let o = parts.areas {
                for (k, a) in readAreas(o).sorted(by: { $0.key < $1.key }) { out("  area:\(k) \(simDescribe(a))") }
            }
        }
    }
}
