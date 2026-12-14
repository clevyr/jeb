// The registry of the farm's rule systems. A system is one rule set with a name, the snapshot fields it fills and the data
// tables it reads. The registry runs them in registration order (so the result never depends on a dictionary), each
// adding to the snapshot. The built-ins (looks, almanac, festival, holiday) are registered by default; a new piece, such as
// a growing farm operation, is added by registering a system backed by a plain-data table, not by editing this file.

import Foundation

/// What a system reads: the farm, the moment, the calendar, and the snapshot so far (its meaning half and earlier systems).
public struct SystemInput {
    public let farm: Farm
    public let now: Date
    public let calendar: Calendar
    public let snapshot: FarmSnapshot
}

public protocol SimSystem {
    var name: String { get }
    /// The snapshot fields it fills (documentation, and what the registry's listing reports).
    var fills: [String] { get }
    /// The data tables it reads, by name.
    var tables: [String] { get }
    func run(_ input: SystemInput, into snapshot: inout FarmSnapshot)
}

/// A system whose rule reads one plain-data table and returns lines for the snapshot's `extras[name]`.
public struct TableSystem: SimSystem {
    public let name: String
    public let table: DataTable
    let rule: (DataTable, SystemInput) -> [String]
    public var fills: [String] { ["extras[\(name)]"] }
    public var tables: [String] { [table.name] }
    public init(name: String, table: DataTable, rule: @escaping (DataTable, SystemInput) -> [String]) {
        self.name = name; self.table = table; self.rule = rule
    }
    public func run(_ input: SystemInput, into snapshot: inout FarmSnapshot) { snapshot.extras[name] = rule(table, input) }
}

public struct LooksSystem: SimSystem {
    public let name = "looks", fills = ["looks"], tables: [String] = []
    public init() {}
    public func run(_ i: SystemInput, into s: inout FarmSnapshot) {
        s.looks = looksOf(i.farm, now: i.now, calendar: i.calendar, rainbow: s.rainbow, wet: s.wet, star: s.star)
    }
}

public struct AlmanacSystem: SimSystem {
    public let name = "almanac", fills = ["day"], tables: [String] = []
    public init() {}
    public func run(_ i: SystemInput, into s: inout FarmSnapshot) { s.day = DayFlags(i.now, calendar: i.calendar) }
}

public struct FestivalSystem: SimSystem {
    public let name = "festival", fills = ["festivalTint"], tables: [String] = []
    public init() {}
    public func run(_ i: SystemInput, into s: inout FarmSnapshot) { s.festivalTint = i.farm.festivalTint(now: i.now, calendar: i.calendar) }
}

public final class SystemRegistry {
    public private(set) var systems: [SimSystem] = []
    public var names: [String] { systems.map(\.name) }

    /// The built-ins (looks, almanac, festival, holiday) unless `builtIns` is false.
    public init(builtIns: Bool = true) {
        if builtIns { [LooksSystem(), AlmanacSystem(), FestivalSystem(), HolidaySystem()].forEach(register) }
    }

    /// Adds a system after the ones already there; one with the same name replaces it in place.
    public func register(_ system: SimSystem) {
        if let i = systems.firstIndex(where: { $0.name == system.name }) { systems[i] = system } else { systems.append(system) }
    }

    /// The meaning half, filled in by every system in registration order.
    public func run(farm: Farm, now: Date, calendar: Calendar, meaning: FarmSnapshot = FarmSnapshot()) -> FarmSnapshot {
        var snapshot = meaning
        for system in systems {
            system.run(SystemInput(farm: farm, now: now, calendar: calendar, snapshot: snapshot), into: &snapshot)
        }
        return snapshot
    }
}
