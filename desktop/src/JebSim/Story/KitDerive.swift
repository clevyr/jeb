// KitDerive: a kit for any entity, deterministically (docs/design/story-engine.md 2.14). The seed is FNV-1a over "id|kind|trait" into
// the SplitMix64 mix the rest of JebSim uses; the same inputs give the same kit on every run and machine. A hint row for a kind word
// (`KitHints`) and colour words in the trait patch the draw; the draw fills the rest. Every input, whatever the kind or trait says,
// gives an admitted kit, so the no-model path always draws. Foundation only.

import Foundation

public enum KitDerive {
    /// A small seeded stream of draws.
    private struct Draw {
        var state: UInt64
        mutating func below(_ n: Int) -> Int {
            state = Currents.mix(state &+ 0x9E37_79B9_7F4A_7C15)
            return Int(state % UInt64(max(1, n)))
        }
        mutating func pick(_ list: [String]) -> String { list[below(list.count)] }
    }

    public static func derive(id: String, kind: String, role: EntityRole, trait: String) -> Kit {
        make(id: id, kind: kind, role: role, trait: trait, form: nil)
    }

    /// A crowd member: an unnamed onlooker seeded from the beat's id and its place in the crowd. Always a person.
    public static func crowd(beat: String, index: Int) -> Kit {
        make(id: "\(beat)#\(index)", kind: "onlooker", role: .figure, trait: "", form: "person")
    }

    private static func make(id: String, kind: String, role: EntityRole, trait: String, form forced: String?) -> Kit {
        var draw = Draw(state: Currents.mix(Plants.fnv1a("\(id)|\(kind)|\(trait)")))
        let hint = forced == nil ? KitHints.row(forKind: kind, role: role) : nil
        let roleForms = KitHints.forms(for: role)
        // Every draw below is taken whether or not a hint overrides it, so a hint never shifts the stream.
        let pool: [String]
        switch role {
        case .figure: pool = ["person", "person", "person", "beast"]
        case .place: pool = ["building", "building", "ground", "water"]
        case .thing: pool = ["object", "object", "light"]
        }
        let drawnForm = draw.pick(pool)
        let form = forced ?? hint?.form ?? (roleForms.contains(drawnForm) ? drawnForm : roleForms[0])
        let drawnSize = draw.pick(["m", "m", "s", "l"])
        let size = hint?.size ?? drawnSize
        var main = draw.pick(StyleBible.kitColours)
        var trim = draw.pick(StyleBible.kitColours)
        if let m = hint?.main { main = m }
        if let t = hint?.trim { trim = t }
        // Colour words in the trait set the colours: the first the main, the next different one the trim.
        var named: [String] = []
        for w in KitHints.words(trait) {
            if let c = KitHints.colourWords[w], !named.contains(c) { named.append(c) }
        }
        if let first = named.first { main = first }
        if named.count > 1 { trim = named[1] }
        if trim == main { trim = StyleBible.kitColours[(StyleBible.kitColours.firstIndex(of: main)! + 1 + draw.below(StyleBible.kitColours.count - 1)) % StyleBible.kitColours.count] }

        var kit = Kit(form: form, size: size, main: main, trim: trim)
        let slots = StyleBible.kitSlots[form] ?? [:]
        let alwaysOn: Set<String> = ["build", "skin", "hair", "lower", "shape", "ears", "tail", "base", "top", "material"]
        for slot in slots.keys.sorted() {
            let value = draw.pick(slots[slot]!)
            let on = draw.below(2) == 0
            if alwaysOn.contains(slot) || on { kit.parts[slot] = value }
        }
        if form == "building" || form == "object" {
            let want = form == "building" ? 1 + draw.below(3) : draw.below(3)
            var pool = StyleBible.kitFeatures
            for _ in 0..<want {
                let f = pool.remove(at: draw.below(pool.count))
                kit.features.append(f)
            }
        }
        if let h = hint, h.form == form {
            for (slot, value) in h.parts where slots[slot]?.contains(value) == true { kit.parts[slot] = value }
            if !h.features.isEmpty { kit.features = Array(h.features.prefix(StyleBible.kitMaxFeatures)) }
            if let p = h.pulledBy, form == "object", let row = KitHints.row(forKind: p, role: .figure) {
                kit.pulledBy = beast(from: row, id: "\(id)|\(p)")
            }
        }
        return kit
    }

    /// The beast a hint row names, filled from its row and a seed of its own (never itself pulled).
    private static func beast(from row: KitHint, id: String) -> Kit {
        var draw = Draw(state: Currents.mix(Plants.fnv1a(id)))
        var k = Kit(form: "beast", size: row.size ?? "m", main: row.main ?? draw.pick(StyleBible.kitColours), trim: row.trim ?? draw.pick(StyleBible.kitColours))
        for (slot, value) in row.parts where StyleBible.kitSlots["beast"]?[slot]?.contains(value) == true { k.parts[slot] = value }
        if k.trim == k.main { k.trim = "white" == k.main ? "dirt" : "white" }
        return k
    }
}
