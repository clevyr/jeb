// The kit: the stage-neutral appearance every story entity has (docs/design/story-engine.md 2.14). Pure data: a form, a size, two
// palette colours, a few parts for the form, where it rests, and (for a cart-like object) the beast that pulls it. Nothing here names
// a thing; the vocabulary is the style bible's. A kit is kept in `entity.look` as look grammar 2:
// {"b":2,"g":2,"kit":{...},"src":"kit"} (canonical JSON: sorted keys, no spaces). Grammar 1 is a stock look id (hand-work, opal,
// cow...); `KitUpgrade` turns one into a kit on read, and the stored row is never rewritten. Foundation only.

import Foundation

/// Canonical JSON for what a kit and the vocabulary hold: sorted keys, no spaces, strings, ints and nested objects and arrays.
enum CanonicalJSON {
    static func encode(_ v: Any) -> String {
        switch v {
        case let s as String: return quote(s)
        case let n as Int: return String(n)
        case let a as [Any]: return "[" + a.map(encode).joined(separator: ",") + "]"
        case let d as [String: Any]: return "{" + d.keys.sorted().map { quote($0) + ":" + encode(d[$0]!) }.joined(separator: ",") + "}"
        default: return "null"
        }
    }

    private static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}

public struct Kit: Equatable {
    public enum Rests: Equatable {
        case ground
        case air(String)   // a band: low, mid or high
        case on(String)    // a thing in the same beat, by entity id (a reply-local ref until the director maps it)

        public var text: String {
            switch self {
            case .ground: return "ground"
            case .air(let b): return "air:" + b
            case .on(let r): return "on:" + r
            }
        }

        /// A rests string, or nil when it is none of the three shapes (a band outside the bible, or a ref out of shape).
        public static func parse(_ s: String) -> Rests? {
            if s == "ground" { return .ground }
            if s.hasPrefix("air:") { let b = String(s.dropFirst(4)); return StyleBible.kitAirBands.contains(b) ? .air(b) : nil }
            if s.hasPrefix("on:") { let r = String(s.dropFirst(3)); return Kit.isRef(r) ? .on(r) : nil }
            return nil
        }
    }

    public var form: String
    public var size: String
    public var main: String
    public var trim: String
    /// Slot to value, for the slots the form takes.
    public var parts: [String: String]
    /// Up to `StyleBible.kitMaxFeatures` values from `StyleBible.kitFeatures`, in the order given (a building or an object).
    public var features: [String]
    public var rests: Rests
    private var puller: [Kit]   // zero or one (a value type cannot hold itself directly)

    /// The beast that pulls this object (a nested kit, one level only).
    public var pulledBy: Kit? {
        get { puller.first }
        set { puller = newValue.map { [$0] } ?? [] }
    }

    public init(form: String, size: String, main: String, trim: String, parts: [String: String] = [:], features: [String] = [],
                rests: Rests = .ground, pulledBy: Kit? = nil) {
        self.form = form; self.size = size; self.main = main; self.trim = trim; self.parts = parts; self.features = features
        self.rests = rests; puller = pulledBy.map { [$0] } ?? []
    }

    /// A ref in `on:<ref>`: a reply-local ref (n1) or an entity id (e plus 12 hex), lowercase letters and digits.
    static func isRef(_ s: String) -> Bool {
        let u = Array(s.utf8)
        return (1...16).contains(u.count) && u[0] >= 0x61 && u[0] <= 0x7A && u.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) }
    }

    // MARK: Canonical JSON

    var object: [String: Any] {
        var o: [String: Any] = ["form": form, "size": size, "main": main, "trim": trim, "rests": rests.text]
        for (k, v) in parts { o[k] = v }
        if !features.isEmpty { o["features"] = features }
        if let p = pulledBy { o["pulled_by"] = p.object }
        return o
    }

    /// The kit as canonical JSON: sorted keys, no spaces.
    public var json: String { CanonicalJSON.encode(object) }

    // MARK: Parse

    /// A kit from JSON text, strictly: an unknown key, an unknown value, a part the form does not take, a bad rests, more than
    /// `kitMaxFeatures` features or a `pulled_by` that is not a beast kit on an object all give nil. Required: form, size, main, trim.
    public static func parse(_ text: String) -> Kit? {
        guard let data = text.data(using: .utf8), let any = try? JSONSerialization.jsonObject(with: data), let o = any as? [String: Any] else { return nil }
        return parse(object: o, nested: false)
    }

    static func parse(object o: [String: Any], nested: Bool) -> Kit? {
        guard let form = o["form"] as? String, StyleBible.kitForms.contains(form),
              let size = o["size"] as? String, StyleBible.kitSizes.contains(size),
              let main = o["main"] as? String, StyleBible.kitColours.contains(main),
              let trim = o["trim"] as? String, StyleBible.kitColours.contains(trim) else { return nil }
        let slots = StyleBible.kitSlots[form] ?? [:]
        var allowed = Set(["form", "size", "main", "trim", "rests"]).union(slots.keys)
        let hasFeatures = form == "building" || form == "object"
        if hasFeatures { allowed.insert("features") }
        let canPull = StyleBible.kitPullers.contains(form) && !nested
        if canPull { allowed.insert("pulled_by") }
        guard Set(o.keys).isSubset(of: allowed) else { return nil }
        var kit = Kit(form: form, size: size, main: main, trim: trim)
        for (slot, values) in slots {
            guard let raw = o[slot] else { continue }
            guard let v = raw as? String, values.contains(v) else { return nil }
            kit.parts[slot] = v
        }
        if let raw = o["features"] {
            guard let list = raw as? [Any], list.count <= StyleBible.kitMaxFeatures else { return nil }
            var seen = Set<String>()
            for item in list {
                guard let f = item as? String, StyleBible.kitFeatures.contains(f), seen.insert(f).inserted else { return nil }
                kit.features.append(f)
            }
        }
        if let raw = o["rests"] {
            guard let s = raw as? String, let r = Rests.parse(s) else { return nil }
            kit.rests = r
        }
        if let raw = o["pulled_by"] {
            guard let nestedObject = raw as? [String: Any], let beast = parse(object: nestedObject, nested: true), beast.form == "beast", beast.rests == .ground else { return nil }
            kit.pulledBy = beast
        }
        return kit
    }

    /// Whether every value is in the vocabulary and every part is one the form takes (what `parse` guarantees, for a kit built in code).
    public var isAdmitted: Bool { Kit.parse(json) != nil }
}

/// Look grammar 2: the kit in `entity.look`.
public enum KitLook {
    public static let grammar = 2

    /// `{"b":2,"g":2,"kit":{...},"src":"kit"}`
    public static func encode(_ kit: Kit) -> String {
        "{\"b\":\(StyleBible.version),\"g\":\(grammar),\"kit\":\(kit.json),\"src\":\"kit\"}"
    }

    /// The kit a stored look holds: grammar 2 JSON gives its kit; a grammar 1 stock id is upgraded; anything else (or a kit the bible
    /// no longer admits) is derived from the entity's id, kind and trait, so every entity has a kit to draw.
    public static func read(_ look: String, id: String, kind: String, role: EntityRole, trait: String) -> Kit {
        if look.hasPrefix("{") {
            if let data = look.data(using: .utf8), let any = try? JSONSerialization.jsonObject(with: data), let o = any as? [String: Any],
               (o["g"] as? Int) == grammar, let k = o["kit"] as? [String: Any], let kit = Kit.parse(object: k, nested: false) { return kit }
            return KitDerive.derive(id: id, kind: kind, role: role, trait: trait)
        }
        if KitUpgrade.stockIDs.contains(look) { return KitUpgrade.fromGrammar1(look) }
        return KitDerive.derive(id: id, kind: kind, role: role, trait: trait)
    }
}

/// Grammar 1 (a stock look id) as a kit.
public enum KitUpgrade {
    public static let stockIDs: [String] = ["hand-work", "hand-work-0", "hand-work-1", "hand-work-2", "hand-work-3", "hand-work-4", "hand-work-5",
                                            "opal", "cow", "revenuer", "bear", "turkey", "groundhog", "hen", "pup"]

    private static func person(_ main: String, _ trim: String, _ p: [String: String]) -> Kit { Kit(form: "person", size: "m", main: main, trim: trim, parts: p) }
    private static func beast(_ size: String, _ main: String, _ trim: String, _ p: [String: String]) -> Kit { Kit(form: "beast", size: size, main: main, trim: trim, parts: p) }

    /// The kit for a stock look id; an id that is not one (the old fallback) is the plain farm hand.
    public static func fromGrammar1(_ stockLookId: String) -> Kit {
        switch stockLookId {
        case "hand-work-0": return person("green", "wood", ["build": "tall", "skin": "pale", "hair": "short", "hat": "cap", "lower": "overalls"])
        case "hand-work-1": return person("white", "denim", ["build": "slim", "skin": "tan", "hair": "long", "hat": "bonnet", "lower": "skirt"])
        case "hand-work-2": return person("purple", "wood", ["build": "stocky", "skin": "brown", "hair": "curly", "lower": "trousers", "held": "lantern"])
        case "hand-work-3": return person("amber", "wood", ["build": "broad", "skin": "deep", "hair": "short", "hat": "cap", "lower": "trousers", "held": "tool"])
        case "hand-work-4": return person("corn", "dirt", ["build": "stocky", "skin": "brown", "hair": "braid", "hat": "brim", "lower": "overalls"])
        case "hand-work-5": return person("pine", "white", ["build": "slim", "skin": "pale", "hair": "bald", "beard": "long", "lower": "trousers"])
        case "opal": return person("purple", "white", ["build": "slim", "skin": "pale", "hair": "braid", "hat": "bonnet", "lower": "skirt", "held": "basket"])
        case "revenuer": return person("grey", "stone", ["build": "tall", "skin": "pale", "hair": "short", "hat": "brim", "lower": "trousers", "beard": "mustache"])
        case "cow": return beast("m", "white", "dirt", ["shape": "quadruped", "ears": "floppy", "horns": "short", "tail": "tuft"])
        case "bear": return beast("l", "wood", "dirt", ["shape": "quadruped", "ears": "round", "tail": "short"])
        case "turkey": return beast("s", "wood", "copper", ["shape": "bird", "tail": "tuft"])
        case "groundhog": return beast("s", "dirt", "wood", ["shape": "small", "ears": "round", "tail": "short"])
        case "hen": return beast("s", "amber", "copper", ["shape": "bird", "tail": "short"])
        case "pup": return beast("s", "corn", "white", ["shape": "quadruped", "ears": "floppy", "tail": "long"])
        default: return person("denim", "wood", ["build": "stocky", "skin": "tan", "hair": "short", "hat": "brim", "lower": "overalls", "held": "tool"])
        }
    }
}
