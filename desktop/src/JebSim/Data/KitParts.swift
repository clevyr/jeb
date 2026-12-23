// The part table (docs/design/story-engine.md 2.14, chunk 3.10b): data only. Every vocabulary value of the style bible (a form's base
// shape, each slot's values, each feature) is a small pixel template with anchor points; the app's one painter (`KitPaint`) composes any
// kit from these rows and names no thing. Adding or changing a part is a data row here.
//
// A template is rows of paint keys, top-down ('.' is clear):
//   M main, m main shade, T trim, t trim shade (the kit's own palette colours); S skin, s skin shade (the person's `skin` part)
//   K ink, W white, H hair, B beard, L yellow, E window, F fire, D dark stone, A smoke, N water, V water light, G grass,
//   o wood, O dark wood
// Where a part goes: `at` names the anchors it hangs on (a comma list: the first one the parts so far offer; "root" is a form's base). The
// template's `pin` cell sits on the anchor cell; a pin just outside the rows (x == width or y == height) puts the part left of or above
// the anchor. A part offering `anchors` lets later parts hang on it. `alt` replaces whole rows in the second frame of a moving form.
// `overhang` stretches the rows sideways to the width of the part that offered the anchor plus that much each side (a roof over any wall).
// A `texture` part tiles its rows over the main-colour cells already painted (a material). Foundation only.

import Foundation

public struct KitPart {
    public let rows: [String]
    public let at: String
    public let pin: (x: Int, y: Int)
    public let layer: Int
    public let alt: [Int: String]
    public let anchors: [String: [(x: Int, y: Int)]]
    public let overhang: Int?
    public let texture: Bool
    public init(_ rows: [String], at: String = "root", pin: (Int, Int) = (0, 0), layer: Int = 0, alt: [Int: String] = [:],
                anchors: [String: [(Int, Int)]] = [:], overhang: Int? = nil, texture: Bool = false) {
        self.rows = rows; self.at = at; self.pin = (pin.0, pin.1); self.layer = layer; self.alt = alt
        self.anchors = anchors.mapValues { $0.map { (x: $0.0, y: $0.1) } }; self.overhang = overhang; self.texture = texture
    }
    public var width: Int { rows.map(\.count).max() ?? 0 }
}

public enum KitParts {
    /// Forms drawn in two frames (the second moves the legs); a kit pulled by a beast moves too.
    public static let movingForms: Set<String> = ["beast", "person"]

    /// How a size draws, in quarters of the template (3 is three quarters, 5 is a quarter more), by form (the default is [3, 4, 5]).
    public static let sizeQuarters: [String: [String: Int]] = ["object": ["s": 2, "m": 3, "l": 4]]
    public static let defaultQuarters = ["s": 3, "m": 4, "l": 5]

    /// The base a form is painted on when its kit names none (the part a derived or admitted kit always has, here for a kit built by hand).
    public static let defaultRoots: [String: String] = [
        "person": "person.build=slim", "beast": "beast.shape=quadruped", "building": "structure.base=square", "object": "structure.base=square",
        "ground": "ground.base=patch", "water": "water.base=pool", "light": "light.base=spark",
    ]

    /// Cells between a pulled object and the beast that pulls it.
    public static let pullGap = 2

    /// The palette colour of each fixed key (the kit's own keys M, m, T, t and the person's S and s come from the kit).
    public static let keyColours: [Character: String] = [
        "K": "ink", "W": "white", "H": "hair_dark", "B": "hair_grey", "L": "yellow", "E": "window", "F": "fire", "D": "stone_dark",
        "A": "smoke", "N": "water", "V": "water_light", "G": "grass", "o": "wood", "O": "wood_dark",
    ]

    /// The shade of each kit colour (a name without its own `_dark` in the palette gets one here).
    public static let shades: [String: String] = [
        "amber": "amber_dark", "copper": "copper_dark", "corn": "amber", "denim": "denim_dark", "dirt": "dirt_dark", "green": "green_dark",
        "grey": "stone", "pine": "green_dark", "purple": "witch_robe_dark", "red": "red_dark", "stone": "stone_dark", "white": "grey",
        "wood": "wood_dark", "yellow": "amber",
    ]

    /// The palette name of each skin value.
    public static let skins: [String: String] = ["brown": "skin_brown", "deep": "skin_deep", "pale": "skin", "tan": "skin_tan"]

    /// The key of a part: "<form>.<slot>=<value>"; a building and an object share the "structure" table.
    public static func key(form: String, slot: String, value: String) -> String {
        "\(form == "building" || form == "object" ? "structure" : form).\(slot)=\(value)"
    }

    public static func part(form: String, slot: String, value: String) -> KitPart? { table[key(form: form, slot: slot, value: value)] }

    /// Every key the table must hold for the bible's vocabulary (a vocabulary value with no row would draw nothing).
    public static var requiredKeys: [String] {
        var keys: [String] = []
        for form in StyleBible.kitForms where form != "object" {
            let table = StyleBible.kitSlots[form] ?? [:]
            for slot in table.keys.sorted() where !(form == "person" && slot == "skin") {
                for v in table[slot]! { keys.append(key(form: form, slot: slot, value: v)) }
            }
        }
        for f in StyleBible.kitFeatures { keys.append(key(form: "building", slot: "feature", value: f)) }
        return keys
    }

    // MARK: Builders for the families that differ only by size

    private static func line(_ pad: Int, _ body: String, width: Int = 12) -> String {
        String(repeating: ".", count: pad) + body + String(repeating: ".", count: max(0, width - pad - body.count))
    }
    private static func rep(_ c: Character, _ n: Int) -> String { String(repeating: c, count: max(0, n)) }

    /// A person of a build: torso `t` wide, arms `a` wide each side, `n` torso rows, `l` leg rows, in a 12-wide frame.
    private static func person(t: Int, a: Int, n: Int, l: Int) -> KitPart {
        let cx = (12 - t) / 2, legW = t / 2 - 1
        var rows = [line(3, "SSSSSS"), line(3, "SSSSSS"), line(3, "SKSSKS"), line(3, "SSSSSS"), line(4, "ssss"), line(5, "ss")]
        for i in 0..<n {
            if i == 0 { rows.append(line(cx + 1, rep("M", t - 2))) }
            else if i == n - 1 { rows.append(line(cx - a, rep("S", a) + rep("M", t) + rep("S", a))) }
            else { rows.append(line(cx - a, "m" + rep("M", t + 2 * a - 2) + "m")) }
        }
        let leg = rep("T", legW) + rep(".", t - 2 * legW) + rep("T", legW)
        rows += [line(cx, rep("T", t)), line(cx, rep("T", t))]
        for _ in 0..<l { rows.append(line(cx, leg)) }
        let boots = rep("K", legW) + rep(".", t - 2 * legW) + rep("K", legW)
        rows.append(line(cx, boots))
        // Stride: the last two leg rows and the boots spread one cell each way.
        let wide = { (c: Character) in line(cx - 1, rep(c, legW) + rep(".", t - 2 * legW + 2) + rep(c, legW)) }
        let end = rows.count - 1
        let alt = [end - 2: wide("T"), end - 1: wide("T"), end: wide("K")]
        let hipY = 6 + n
        return KitPart(rows, alt: alt, anchors: [
            "crown": [(3, 0)], "chin": [(3, 3)], "hand": [(cx + t + a, 6 + n - 1)], "hipc": [(6, hipY)], "chestc": [(6, 7)],
        ])
    }

    /// A wall of a base shape: `w` by `h`, shaded on its right and bottom edges, with its corners cut when `round`.
    private static func wall(w: Int, h: Int, round: Bool = false) -> KitPart {
        var rows: [String] = []
        for y in 0..<h {
            var body = y == h - 1 ? rep("m", w) : rep("M", w - 1) + "m"
            if round {
                let cut = y == 0 || y == h - 1 ? 2 : (y == 1 || y == h - 2 ? 1 : 0)
                body = rep(".", cut) + String(body.dropFirst(cut).dropLast(cut)) + rep(".", cut)
            }
            rows.append(body)
        }
        let windows = w >= 14 ? [(2, 2), (w - 4, 2)] : [(w / 2 - 1, 2)]
        return KitPart(rows, anchors: [
            "eaves": [(0, 0)], "doorBL": [(w / 2 - 1, h - 1)], "win": windows, "signp": [(0, h - 1)], "wheelL": [(1, h - 1), (w - 5, h - 1)], "eavesR": [(w - 3, 0)],
        ])
    }

    // MARK: The table

    public static let table: [String: KitPart] = {
        var t: [String: KitPart] = [:]

        // person: builds, then the parts that hang on the head, the hand and the hips
        t["person.build=slim"] = person(t: 6, a: 1, n: 7, l: 4)
        t["person.build=tall"] = person(t: 6, a: 1, n: 9, l: 6)
        t["person.build=stocky"] = person(t: 8, a: 1, n: 7, l: 3)
        t["person.build=broad"] = person(t: 8, a: 2, n: 8, l: 4)
        t["person.hair=bald"] = KitPart([], at: "crown")
        t["person.hair=short"] = KitPart(["HHHHHH", "HHHHHH", "H....H"], at: "crown", layer: 2)
        t["person.hair=long"] = KitPart(["HHHHHH", "HHHHHH", "H....H", "H....H", "HH..HH"], at: "crown", layer: 2)
        t["person.hair=curly"] = KitPart([".HHHHHH.", "HHHHHHHH", "HH....HH", "H......H"], at: "crown", pin: (1, 1), layer: 2)
        t["person.hair=braid"] = KitPart(["HHHHHH", "HHHHHH", "H....H", "H.....", "H.....", "H.....", "H....."], at: "crown", layer: 2)
        t["person.hat=cap"] = KitPart([".TTTT.", "TTTTTT", "ttttttt"], at: "crown", pin: (0, 2), layer: 3)
        t["person.hat=brim"] = KitPart(["..TTTT..", ".TTTTTT.", "tttttttt"], at: "crown", pin: (1, 2), layer: 3)
        t["person.hat=bonnet"] = KitPart([".TTTT.", "TTTTTT", "TTtttT", "T....T", "T....T"], at: "crown", pin: (0, 1), layer: 3)
        t["person.hat=hood"] = KitPart([".MMMM.", "MMMMMM", "M....M", "M....M", "MM..MM"], at: "crown", pin: (0, 1), layer: 3)
        t["person.beard=short"] = KitPart(["BBBBBB", ".BBBB."], at: "chin", layer: 2)
        t["person.beard=long"] = KitPart(["BBBBBB", ".BBBB.", ".BBBB.", "..BB.."], at: "chin", layer: 2)
        t["person.beard=mustache"] = KitPart([".BBBB."], at: "chin", layer: 2)
        t["person.held=basket"] = KitPart([".T.", "T.T", "TTT", "TTT"], at: "hand", pin: (0, 3), layer: 4)
        t["person.held=bundle"] = KitPart(["TT.", "TTT", "TTT"], at: "hand", pin: (0, 2), layer: 4)
        t["person.held=lantern"] = KitPart([".K.", "KKK", "KLK", "KLK", "KKK"], at: "hand", pin: (0, 4), layer: 4)
        t["person.held=staff"] = KitPart(["o", "o", "o", "o", "o", "o", "o", "o", "o", "o", "O"], at: "hand", pin: (0, 10), layer: 4)
        t["person.held=tool"] = KitPart(["DD", "D.", "o.", "o.", "o.", "o.", "o."], at: "hand", pin: (0, 6), layer: 4)
        t["person.lower=trousers"] = KitPart(["tttttt"], at: "hipc", pin: (3, 0), layer: 1)
        t["person.lower=overalls"] = KitPart(["T....T", "TTTTTT", "TTTTTT", "TTTTTT", "tTTTTt"], at: "chestc", pin: (3, 0), layer: 1)
        t["person.lower=skirt"] = KitPart(["MMMMMMMM", "MMMMMMMM", "MmMMMMmM", "MMMMMMMM"], at: "hipc", pin: (4, 0), layer: 1)

        // beast: four shapes (all face right), then ears, horns and tail
        t["beast.shape=quadruped"] = KitPart([
            "..MMMMMMMM..MM..", ".MMMMMMMMMMMMMM.", ".MMMMMMMMMMMKMMT", ".MMMMMMMMMMMMMTT", ".MMMMMMMMMM.MMT.", ".mMMMMMMMMM..TT.",
            "..TTTTTTTT......", "..MM.MM..MM.MM..", "..MM.MM..MM.MM..", "..KK.KK..KK.KK..",
        ], alt: [7: "...MM.MM.MM.MM..", 8: "...MM.MM.MM.MM..", 9: "...KK.KK.KK.KK.."],
        anchors: ["ear": [(12, 0)], "rump": [(1, 1)]])
        t["beast.shape=small"] = KitPart([
            "...MMM....", "..MMMMMM.M", ".MMMMMMMMM", ".MMMMMMKMT", ".mMMMMMMTT", "..TTTTT.T.", "..MM..MM..", "..KK..KK..",
        ], alt: [6: "..MM...MM.", 7: "..KK...KK."], anchors: ["ear": [(8, 1)], "rump": [(1, 2)]])
        t["beast.shape=bird"] = KitPart([
            ".......MM.", "......MMMM", "......MKMT", "......MMM.", "..MMM.MMM.", ".MMMMMMMM.", "MMMMMMMMM.", ".MMMMMMM..", "..TTTTT...", "...K.K....",
        ], alt: [9: "..K...K..."], anchors: ["ear": [(7, 0)], "rump": [(1, 5)]])
        t["beast.shape=crawler"] = KitPart([
            "..........MM..", "..MMM....MMKMT", ".MMMMMMMMMMMM.", "MMMmmmmMMMMM..", ".TTTTTTTTT....",
        ], alt: [3: ".MMMmmmmMMMMM.", 4: "..TTTTTTTTT..."], anchors: ["ear": [(10, 0)], "rump": [(0, 3)]])
        t["beast.ears=upright"] = KitPart(["M.M", "M.M"], at: "ear", pin: (0, 2), layer: 2)
        t["beast.ears=round"] = KitPart(["MM"], at: "ear", pin: (0, 1), layer: 2)
        t["beast.ears=floppy"] = KitPart(["MM", "tM", "t."], at: "ear", pin: (0, 1), layer: 2)
        t["beast.horns=short"] = KitPart(["T.T"], at: "ear", pin: (0, 1), layer: 3)
        t["beast.horns=long"] = KitPart(["T..T", "T..T"], at: "ear", pin: (0, 2), layer: 3)
        t["beast.horns=curved"] = KitPart([".T..T.", "T....T"], at: "ear", pin: (0, 2), layer: 3)
        t["beast.tail=short"] = KitPart(["MM"], at: "rump", pin: (2, 0), layer: 2)
        t["beast.tail=long"] = KitPart(["MMMM", "...M"], at: "rump", pin: (4, 0), layer: 2)
        t["beast.tail=tuft"] = KitPart(["MT", "MT"], at: "rump", pin: (2, 0), layer: 2)
        t["beast.tail=bushy"] = KitPart([".MM", "MMM", ".MM"], at: "rump", pin: (3, 1), layer: 2)

        // structure (a building or an object): a wall of the base, a material over it, a top over the wall, then features
        t["structure.base=round"] = wall(w: 10, h: 10, round: true)
        t["structure.base=square"] = wall(w: 14, h: 11)
        t["structure.base=tall"] = wall(w: 10, h: 16)
        t["structure.base=wide"] = wall(w: 20, h: 10)
        t["structure.material=brick"] = KitPart(["mmmm", "..m.", "mmmm", "m..."], at: "root", layer: 1, texture: true)
        t["structure.material=wood"] = KitPart(["mMMM"], at: "root", layer: 1, texture: true)
        t["structure.material=stone"] = KitPart(["MMmM", "mMMM", "MmMM"], at: "root", layer: 1, texture: true)
        t["structure.material=metal"] = KitPart(["MMMM", "mmmm"], at: "root", layer: 1, texture: true)
        t["structure.material=cloth"] = KitPart(["MT", "TM"], at: "root", layer: 1, texture: true)
        t["structure.top=gabled"] = KitPart(["...TT...", "..TTTT..", ".TTTTTT.", "TTTTTTTT"], at: "eaves", pin: (1, 4), layer: 2, anchors: ["peak": [(3, 0)], "chim": [(6, 2)]], overhang: 1)
        t["structure.top=domed"] = KitPart(["..TTTT..", ".TTTTTT.", "TTTTTTTT"], at: "eaves", pin: (1, 3), layer: 2, anchors: ["peak": [(3, 0)], "chim": [(6, 1)]], overhang: 1)
        t["structure.top=flat"] = KitPart(["TTTTTTTT"], at: "eaves", pin: (1, 1), layer: 2, anchors: ["peak": [(3, 0)], "chim": [(6, 0)]], overhang: 1)
        t["structure.top=pointed"] = KitPart(["...TT...", "...TT...", "..TTTT..", ".TTTTTT.", "TTTTTTTT"], at: "eaves", pin: (1, 5), layer: 2, anchors: ["peak": [(3, 0)], "chim": [(6, 3)]], overhang: 1)
        t["structure.top=thatched"] = KitPart(["..tTTt..", ".tTtTTt.", "tTTtTTtT", "tTtTTtTT"], at: "eaves", pin: (1, 4), layer: 2, anchors: ["peak": [(3, 0)], "chim": [(6, 2)]], overhang: 1)
        t["structure.top=canvas"] = KitPart(["...TT...", "..TWTW..", ".TWTWTW.", "TWTWTWTW"], at: "eaves", pin: (1, 4), layer: 2, anchors: ["peak": [(3, 0)], "chim": [(6, 2)]], overhang: 1)
        t["structure.feature=door"] = KitPart(["TT", "TT", "TT"], at: "doorBL", pin: (0, 2), layer: 3)
        t["structure.feature=window"] = KitPart(["EE", "EE"], at: "win", layer: 3)
        t["structure.feature=porch"] = KitPart(["OOOOOO", "o....o", "o....o", "o....o"], at: "doorBL", pin: (2, 3), layer: 3)
        t["structure.feature=sign"] = KitPart(["TTT", "TTT", ".o.", ".o."], at: "signp", pin: (3, 3), layer: 3)
        t["structure.feature=wheel"] = KitPart([".KK.", "KDDK", "KDDK", ".KK."], at: "wheelL", pin: (0, 3), layer: 4)
        t["structure.feature=chimney"] = KitPart(["DD", "DD", "DD"], at: "chim,eavesR", pin: (0, 3), layer: 1, anchors: ["chimtop": [(0, 0)]])
        t["structure.feature=smoke"] = KitPart(["A.", ".A", "A."], at: "chimtop,peak", pin: (0, 3), layer: 5)
        t["structure.feature=steeple"] = KitPart(["..T..", ".TTT.", ".TTT.", ".TTT."], at: "peak", pin: (2, 4), layer: 3, anchors: ["spire": [(2, 0)]])
        t["structure.feature=bell"] = KitPart([".T.", "TTT"], at: "spire,peak", pin: (1, 2), layer: 4)

        // ground, water and light: one base each
        t["ground.base=field"] = KitPart(["mmmmmmmmmmmmmmmmmmmmmmmm", "MTMMTMMTMMTMMTMMTMMTMMTM", "MMMMMMMMMMMMMMMMMMMMMMMM", "MMTMMTMMTMMTMMTMMTMMTMMT"])
        t["ground.base=mound"] = KitPart(["....MMMMMMMM....", "..MMMMMMMMMMMM..", ".MMMMMMMMMMMMMM.", "MMMMMMMMMMMMMMMM"])
        t["ground.base=patch"] = KitPart(["..MMMMMM..", "MMMMMMMMMM", ".MMTMMMM.."])
        t["ground.base=path"] = KitPart(["MMMMMMMMMMMMMMMMMMMMMMMM", "tMtMMtMMtMMtMMtMMtMMtMMt"])
        t["water.base=pond"] = KitPart(["..MMMMMMMMMMMMMM..", ".MMMMMMMMMMMMMMMM.", "MMTTMMMMMMMMTMMMMM", ".MMMMMMMMMMMMMMMM."])
        t["water.base=pool"] = KitPart([".MMMMMM.", "MMTMMMMM", ".MMMMMM."])
        t["water.base=spout"] = KitPart(["..T..", ".TMT.", "..T..", "..M..", "..M..", "..M..", "mMMMm", "MMMMM"])
        t["water.base=stream"] = KitPart(["MMTMMMMTMMMMTMMMMTMMMM", "MMMMTMMMMTMMMMTMMMMTMM", ".MMMMMMMMMMMMMMMMMMMM."])
        t["light.base=flame"] = KitPart([".T.", "MTM", "MTM", ".M."])
        t["light.base=glow"] = KitPart([".MMMM.", "MMTTMM", "MMTTMM", ".MMMM."])
        t["light.base=lamp"] = KitPart(["KKK", "KLK", "KKK", ".o.", ".o.", ".o.", ".o."])
        t["light.base=spark"] = KitPart([".T.", "TMT", ".T."])
        return t
    }()
}
