// The style bible, version 2 (docs/design/story-engine.md sections 2.14 and 3.5): data the gate enforces and only the builder changes.
// It holds the on-stage density cap (no per-beat cast counts: what a beat holds is not limited here), the kit vocabulary (the contract's STORY_KIT_VOCAB in
// mod/tests/fixtures/story-contract.ts says the same, byte for byte) and the picture-safety limits for a model-drawn sprite (3.17).
// The vocabulary names no specific thing: what a kit looks like is data, and a kind such as "mule" reaches it through `KitHints`.

import Foundation

public enum StyleBible {
    public static let version = 2

    /// At most this many story beats are on stage at once (their time spans overlap).
    public static let maxOnStage = 2

    /// The crowd a setpiece beat draws on top of its figures when the director gives no count (a crowd is a few unnamed onlookers).
    public static let setpieceCrowd = 3

    /// Picture-safety limits for a model-drawn sprite (chunk 3.17): the side of the square in cells, its frames, the bytes of its rows,
    /// and the share of cells that may be opaque.
    public static let spriteSides = 6...16
    public static let spriteFrames = 1...2
    public static let spriteBytes = 1024
    public static let spriteOpaque = 0.2

    // MARK: The Stage's render budget (render only: nothing here changes a saved beat)

    /// The width one drawn sprite is given on a stage region, in pixels (a figure is about this wide with its gap).
    public static let stageSlotWidth = 12

    /// The most sprites one region draws at once, by the beat's slot: the named cast, the place backdrop and the crowd together (the
    /// performance budget). The named cast is always drawn; the crowd takes what is left of the budget and of the region's width.
    public static let stageRegionBudget: [String: Int] = ["road": 14, "arrive": 12, "stay": 12]

    /// How far above the ground a thing resting in the air stands, by band (pixels).
    public static let stageAirLift: [String: Int] = ["low": 8, "mid": 16, "high": 24]

    // MARK: The kit vocabulary

    public static let kitForms = ["beast", "building", "ground", "light", "object", "person", "water"]
    public static let kitSizes = ["l", "m", "s"]
    /// Names from the palette legend (`DropArt.legend`).
    public static let kitColours = ["amber", "copper", "corn", "denim", "dirt", "green", "grey", "pine", "purple", "red", "stone", "white", "wood", "yellow"]
    public static let kitAirBands = ["high", "low", "mid"]
    /// The forms that may rest in the air; every other form rests on the ground (or on a thing in its beat).
    public static let kitAirForms = ["beast", "light"]
    /// The forms that may carry a `pulled_by` beast.
    public static let kitPullers = ["object"]
    public static let kitMaxFeatures = 4
    public static let kitFeatures = ["bell", "chimney", "door", "porch", "sign", "smoke", "steeple", "wheel", "window"]

    private static let structure: [String: [String]] = [
        "base": ["round", "square", "tall", "wide"],
        "material": ["brick", "cloth", "metal", "stone", "wood"],
        "top": ["canvas", "domed", "flat", "gabled", "pointed", "thatched"],
    ]

    /// The part slots of each form and the values each slot takes. A building and an object share one table; `features` is a list of
    /// up to `kitMaxFeatures` values from `kitFeatures` and is not in this table.
    public static let kitSlots: [String: [String: [String]]] = [
        "person": [
            "beard": ["long", "mustache", "short"],
            "build": ["broad", "slim", "stocky", "tall"],
            "hair": ["bald", "braid", "curly", "long", "short"],
            "hat": ["bonnet", "brim", "cap", "hood"],
            "held": ["basket", "bundle", "lantern", "staff", "tool"],
            "lower": ["overalls", "skirt", "trousers"],
            "skin": ["brown", "deep", "pale", "tan"],
        ],
        "beast": [
            "ears": ["floppy", "round", "upright"],
            "horns": ["curved", "long", "short"],
            "shape": ["bird", "crawler", "quadruped", "small"],
            "tail": ["bushy", "long", "short", "tuft"],
        ],
        "building": structure,
        "object": structure,
        "ground": ["base": ["field", "mound", "path", "patch"]],
        "water": ["base": ["pond", "pool", "spout", "stream"]],
        "light": ["base": ["flame", "glow", "lamp", "spark"]],
    ]

    /// The slots a form takes, in name order.
    public static func kitSlotNames(_ form: String) -> [String] { (kitSlots[form] ?? [:]).keys.sorted() }

    /// How many vocabulary values the bible holds (forms, sizes, colours, air bands, features, and each slot's values).
    public static var kitValueCount: Int {
        let slotValues = kitSlots.filter { $0.key != "object" }.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } }
        return kitForms.count + kitSizes.count + kitColours.count + kitAirBands.count + kitFeatures.count + slotValues
    }

    /// The vocabulary as canonical JSON (sorted keys, no spaces): the bytes STORY_KIT_VOCAB holds in the contract fixture.
    public static var kitVocabJSON: String {
        var slots: [String: Any] = [:]
        for (form, table) in kitSlots { slots[form] = table }
        let doc: [String: Any] = [
            "air_forms": kitAirForms, "colours": kitColours, "features": kitFeatures, "forms": kitForms, "max_features": kitMaxFeatures,
            "pulled_by": kitPullers, "rests": ["air:high", "air:low", "air:mid", "ground", "on:<ref>"], "sizes": kitSizes, "slots": slots,
        ]
        return CanonicalJSON.encode(doc)
    }
}
