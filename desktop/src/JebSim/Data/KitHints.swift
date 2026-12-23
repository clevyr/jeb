// The hint table for derived kits (docs/design/story-engine.md 2.14): data, a row for each kind word the engine knows how to dress.
// `KitDerive` looks a kind's words up here first (the first row, in table order, with a word equal to one of the kind's words, or to
// one of them without a trailing "s"); a row patches the form, size, colours, parts and features, and the seeded draw fills the rest.
// A row applies only when its form suits the entity's role (a figure is a person or a beast, a place a building, ground or water,
// a thing an object or a light). Adding a row is a data change; no code names a thing.

import Foundation

public struct KitHint {
    public let words: [String]
    public let form: String
    public let size: String?
    public let main: String?
    public let trim: String?
    public let parts: [String: String]
    public let features: [String]
    /// A beast kit that pulls this object, as a hint row's kind word ("mule").
    public let pulledBy: String?
    public init(_ words: [String], _ form: String, size: String? = nil, main: String? = nil, trim: String? = nil, parts: [String: String] = [:],
                features: [String] = [], pulledBy: String? = nil) {
        self.words = words; self.form = form; self.size = size; self.main = main; self.trim = trim; self.parts = parts
        self.features = features; self.pulledBy = pulledBy
    }
}

public enum KitHints {
    /// The forms each role may take.
    public static func forms(for role: EntityRole) -> [String] {
        switch role {
        case .figure: return ["person", "beast"]
        case .place: return ["building", "ground", "water"]
        case .thing: return ["object", "light"]
        }
    }

    public static let rows: [KitHint] = [
        KitHint(["mule"], "beast", size: "m", main: "dirt", trim: "wood", parts: ["shape": "quadruped", "ears": "upright", "tail": "long"]),
        KitHint(["horse", "pony"], "beast", size: "l", main: "wood", trim: "dirt", parts: ["shape": "quadruped", "ears": "upright", "tail": "long"]),
        KitHint(["cow", "heifer"], "beast", size: "m", main: "white", trim: "dirt", parts: ["shape": "quadruped", "ears": "floppy", "horns": "short", "tail": "tuft"]),
        KitHint(["goat"], "beast", size: "m", main: "white", trim: "grey", parts: ["shape": "quadruped", "ears": "upright", "horns": "curved", "tail": "short"]),
        KitHint(["hen", "chicken", "rooster"], "beast", size: "s", main: "amber", trim: "red", parts: ["shape": "bird", "tail": "short"]),
        KitHint(["dog", "hound", "pup"], "beast", size: "s", main: "corn", trim: "white", parts: ["shape": "quadruped", "ears": "floppy", "tail": "long"]),
        KitHint(["wagon"], "object", size: "l", main: "wood", trim: "white", parts: ["base": "wide", "top": "canvas", "material": "wood"], features: ["wheel"], pulledBy: "mule"),
        KitHint(["cart"], "object", size: "m", main: "wood", trim: "grey", parts: ["base": "square", "top": "flat", "material": "wood"], features: ["wheel"], pulledBy: "mule"),
        KitHint(["chapel", "church"], "building", size: "m", main: "white", trim: "wood", parts: ["base": "tall", "top": "pointed", "material": "wood"], features: ["steeple", "door", "window", "bell"]),
        KitHint(["mill"], "building", size: "l", main: "wood", trim: "stone", parts: ["base": "tall", "top": "gabled", "material": "wood"], features: ["wheel", "door", "window"]),
        KitHint(["barn"], "building", size: "l", main: "red", trim: "white", parts: ["base": "wide", "top": "gabled", "material": "wood"], features: ["door", "window"]),
        KitHint(["store", "shop"], "building", size: "m", main: "wood", trim: "white", parts: ["base": "wide", "top": "flat", "material": "wood"], features: ["sign", "door", "window", "porch"]),
        KitHint(["cabin", "house", "shed"], "building", size: "m", main: "wood", trim: "stone", parts: ["base": "square", "top": "gabled", "material": "wood"], features: ["door", "window", "chimney", "smoke"]),
        KitHint(["well"], "building", size: "s", main: "stone", trim: "wood", parts: ["base": "round", "top": "flat", "material": "stone"]),
        KitHint(["fire", "campfire", "bonfire"], "light", size: "m", main: "amber", trim: "red", parts: ["base": "flame"]),
        KitHint(["lantern", "lamp"], "light", size: "s", main: "yellow", trim: "copper", parts: ["base": "lamp"]),
        KitHint(["spring"], "water", size: "s", main: "denim", trim: "white", parts: ["base": "spout"]),
        KitHint(["creek", "stream", "brook"], "water", size: "m", main: "denim", trim: "white", parts: ["base": "stream"]),
        KitHint(["pond", "lake"], "water", size: "l", main: "denim", trim: "pine", parts: ["base": "pond"]),
        KitHint(["crossroads", "road", "lane", "path"], "ground", size: "m", main: "dirt", trim: "stone", parts: ["base": "path"]),
        KitHint(["garden", "orchard", "field"], "ground", size: "l", main: "green", trim: "dirt", parts: ["base": "field"]),
        KitHint(["weathervane"], "object", size: "s", main: "copper", trim: "grey", parts: ["base": "tall", "top": "pointed", "material": "metal"]),
        KitHint(["fiddler"], "person", parts: ["hat": "brim", "hair": "curly"]),
        KitHint(["tinker"], "person", parts: ["hat": "cap", "held": "tool", "build": "slim"]),
        KitHint(["peddler"], "person", parts: ["hat": "brim", "held": "bundle"]),
        KitHint(["postmaster"], "person", parts: ["hat": "cap", "held": "bundle", "lower": "trousers"]),
        KitHint(["fisherman"], "person", parts: ["hat": "brim", "held": "staff"]),
        KitHint(["lamplighter"], "person", parts: ["hat": "cap", "held": "lantern"]),
        KitHint(["drover"], "person", parts: ["hat": "brim", "held": "staff", "build": "tall"]),
        KitHint(["storyteller"], "person", parts: ["hair": "long", "beard": "long"]),
    ]

    /// Words in a trait that name a colour of the palette: the palette names themselves and a few plain synonyms.
    public static let colourWords: [String: String] = {
        var m: [String: String] = [:]
        for c in StyleBible.kitColours { m[c] = c }
        for (w, c) in ["gray": "grey", "gold": "yellow", "golden": "yellow", "brown": "wood", "blue": "denim", "orange": "amber", "violet": "purple", "tan": "dirt", "black": "stone", "silver": "grey"] { m[w] = c }
        return m
    }()

    /// Lowercase words of a text: runs of letters.
    static func words(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        for ch in s.lowercased().unicodeScalars {
            if ch.value >= 0x61 && ch.value <= 0x7A { cur.unicodeScalars.append(ch) } else if !cur.isEmpty { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// The first row with a word equal to one of the kind's words (or that word without a trailing "s") whose form suits the role.
    public static func row(forKind kind: String, role: EntityRole) -> KitHint? {
        let tokens = words(kind).flatMap { $0.hasSuffix("s") ? [$0, String($0.dropLast())] : [$0] }
        let ok = Set(forms(for: role))
        return rows.first { r in ok.contains(r.form) && r.words.contains { tokens.contains($0) } }
    }
}
