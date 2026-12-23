// Naming: the seeded name generator (docs/design/story-engine.md 2.10). Every entity name comes from here, whichever director
// proposed the entity; directors give a role, a kind, a trait and a look, never a name. A draw is deterministic per world
// seed, theme, role, entity id and attempt, with a stable hash (FNV-1a mixed by splitmix64), so a name never changes and is
// never drawn again for the same entity. A draw already taken (a live name, or a stored Slack name the world knows and this
// module only learns as yes or no) is skipped and the next attempt is used; after `attempts` the answer is nil.
//
//   figure: "Given Surname"   place: "Prefix Suffix"   thing: "Given's Noun"
// The tables are in Data/Names/. Every combination fits ^[A-Za-z][A-Za-z .'-]{1,23}$ (2 to 24 characters).

import Foundation

public enum NameTheme: String, CaseIterable {
    case appalachian
}

/// A theme's word tables.
public struct NameTables {
    public let given: [String]
    public let surnames: [String]
    public let placePrefixes: [String]
    public let placeSuffixes: [String]
    public let thingNouns: [String]
}

public enum Naming {
    /// Draws tried before giving up.
    public static let attempts = 32

    public static func tables(_ theme: NameTheme) -> NameTables {
        switch theme {
        case .appalachian: return AppalachianNames.tables
        }
    }

    /// The name for one attempt. Deterministic; it does not check whether the name is taken.
    public static func draw(seed: UInt64, theme: NameTheme, role: EntityRole, id: String, attempt: Int) -> String {
        let t = tables(theme)
        let h1 = Currents.mix(Plants.fnv1a("\(seed)|\(theme.rawValue)|\(role.rawValue)|\(id)|\(attempt)"))
        let h2 = Currents.mix(h1 ^ 0xA5A5_A5A5_A5A5_A5A5)
        func pick(_ list: [String], _ h: UInt64) -> String { list[Int(h % UInt64(list.count))] }
        switch role {
        case .figure: return pick(t.given, h1) + " " + pick(t.surnames, h2)
        case .place: return pick(t.placePrefixes, h1) + " " + pick(t.placeSuffixes, h2)
        case .thing: return pick(t.given, h1) + "'s " + pick(t.thingNouns, h2)
        }
    }

    /// The first draw (attempt 0 up) that `taken` does not refuse, or nil after `attempts` draws.
    public static func name(seed: UInt64, theme: NameTheme, role: EntityRole, id: String, taken: (String) -> Bool) -> String? {
        for attempt in 0..<attempts {
            let n = draw(seed: seed, theme: theme, role: role, id: id, attempt: attempt)
            if !taken(n) { return n }
        }
        return nil
    }
}
