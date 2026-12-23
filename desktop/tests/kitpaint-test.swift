// KitPaint checks (story-engine 3.10b): P1 the paint golden (a spread of kits: bounding box, outline and palette names, with the picture itself),
// P2 crowd members differ from one another and are stable per seed, and the table covers the bible's vocabulary, P3 a stage's cast composed into one picture. Compiled with
// desktop/src/KitPaint.swift and PixelArt.swift against the JebSim library by run-kitpaint-test.sh, which diffs the printed golden section.
import Foundation
import JebSim

var failures = 0
func check(_ name: String, _ ok: Bool) {
    print((ok ? "PASS  " : "FAIL  ") + name)
    if !ok { failures += 1 }
}

let root = ProcessInfo.processInfo.environment["JEBSIM_REPO"] ?? "."
// The art's colour names and palette size, read from the generated pixel-art.ts as text (its two literal lines).
func literal(_ prefix: String, _ text: String) -> Any? {
    text.split(separator: "\n").first { $0.hasPrefix(prefix) }.flatMap { try? JSONSerialization.jsonObject(with: Data($0.dropFirst(prefix.count).utf8)) }
}
guard let text = try? String(contentsOfFile: root + "/mod/hooks/pixel-art.ts", encoding: .utf8),
      let colourLit = literal("export const PIXEL_COLOUR: Readonly<Record<string, number>> = ", text) as? [String: Int],
      let paletteLit = literal("export const PIXEL_PALETTE: readonly number[] = ", text) as? [Int] else {
    print("FAIL  the art did not parse"); exit(1)
}
let colours = colourLit
let art = (palette: paletteLit, colours: colourLit)
let names = Dictionary(uniqueKeysWithValues: colours.map { ($0.value, $0.key) })

func hash(_ s: KitSprite) -> String { s.frames.map { String($0.map { String($0, radix: 36) }.joined(separator: ",").hashValue) }.joined() }
func stable(_ s: KitSprite) -> [[UInt8]] { s.frames }

/// Picture of one frame: ink is '#', each other palette name a letter in order of first appearance (legend after).
func picture(_ s: KitSprite, frame: Int) -> (rows: [String], legend: [String]) {
    let letters = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    var assigned: [UInt8: Character] = [:]
    var legend: [String] = []
    var rows: [String] = []
    let f = s.frames[frame]
    for y in 0..<s.h {
        var row = ""
        for x in 0..<s.w {
            let i = f[y * s.w + x]
            if i == 0 { row.append("."); continue }
            if names[Int(i)] == "ink" { row.append("#"); continue }
            if assigned[i] == nil { assigned[i] = letters[assigned.count % letters.count]; legend.append("\(assigned[i]!)=\(names[Int(i)] ?? "?")") }
            row.append(assigned[i]!)
        }
        rows.append(row)
    }
    return (rows, legend)
}

func box(_ s: KitSprite, frame: Int) -> String {
    var minX = s.w, maxX = -1, minY = s.h, maxY = -1
    for y in 0..<s.h { for x in 0..<s.w where s.frames[frame][y * s.w + x] != 0 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
    return maxX < 0 ? "empty" : "x\(minX)-\(maxX) y\(minY)-\(maxY)"
}

/// The outline is whole: every clear cell next to a painted cell (4 neighbours) is ink's, i.e. there is none, and the border cells are clear or ink.
func outlined(_ s: KitSprite) -> Bool {
    let ink = UInt8(colours["ink"] ?? 0)
    for f in s.frames {
        func at(_ x: Int, _ y: Int) -> UInt8 { x >= 0 && y >= 0 && x < s.w && y < s.h ? f[y * s.w + x] : 0 }
        for y in -1...s.h { for x in -1...s.w where at(x, y) == 0 {
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] where at(x + dx, y + dy) != 0 && at(x + dx, y + dy) != ink { return false }
        } }
    }
    return true
}

func paletteOK(_ s: KitSprite) -> Bool { s.frames.allSatisfy { $0.allSatisfy { Int($0) < art.palette.count } } }

// The spread: one kit per form, a building with features, an object pulled by a beast, plus small and large sizes.
let spread: [(String, Kit)] = [
    ("person slim cap lantern", Kit(form: "person", size: "m", main: "green", trim: "wood", parts: ["build": "slim", "skin": "pale", "hair": "short", "hat": "cap", "lower": "overalls", "held": "lantern"])),
    ("person broad brim beard tool", Kit(form: "person", size: "m", main: "amber", trim: "denim", parts: ["build": "broad", "skin": "deep", "hair": "bald", "hat": "brim", "lower": "trousers", "beard": "long", "held": "tool"])),
    ("person tall bonnet skirt basket large", Kit(form: "person", size: "l", main: "purple", trim: "white", parts: ["build": "tall", "skin": "tan", "hair": "braid", "hat": "bonnet", "lower": "skirt", "held": "basket"])),
    ("person stocky hood staff small", Kit(form: "person", size: "s", main: "grey", trim: "stone", parts: ["build": "stocky", "skin": "brown", "hair": "curly", "hat": "hood", "held": "staff", "beard": "mustache"])),
    ("beast quadruped horns", Kit(form: "beast", size: "m", main: "white", trim: "dirt", parts: ["shape": "quadruped", "ears": "floppy", "horns": "short", "tail": "tuft"])),
    ("beast bird", Kit(form: "beast", size: "s", main: "amber", trim: "copper", parts: ["shape": "bird", "tail": "short", "ears": "round"])),
    ("beast small", Kit(form: "beast", size: "s", main: "dirt", trim: "wood", parts: ["shape": "small", "ears": "round", "tail": "bushy"])),
    ("beast crawler", Kit(form: "beast", size: "m", main: "pine", trim: "yellow", parts: ["shape": "crawler", "tail": "long"])),
    ("building gabled brick with features", Kit(form: "building", size: "m", main: "red", trim: "wood", parts: ["base": "square", "top": "gabled", "material": "brick"], features: ["door", "window", "chimney", "smoke"])),
    ("building tall pointed steeple bell", Kit(form: "building", size: "l", main: "white", trim: "stone", parts: ["base": "tall", "top": "pointed", "material": "wood"], features: ["door", "steeple", "bell", "window"])),
    ("building wide thatched porch sign", Kit(form: "building", size: "m", main: "wood", trim: "corn", parts: ["base": "wide", "top": "thatched", "material": "stone"], features: ["porch", "sign", "window", "door"])),
    ("building round canvas cloth", Kit(form: "building", size: "s", main: "yellow", trim: "red", parts: ["base": "round", "top": "canvas", "material": "cloth"], features: ["door"])),
    ("object cart pulled by a mule", Kit(form: "object", size: "m", main: "wood", trim: "grey", parts: ["base": "wide", "top": "flat", "material": "wood"], features: ["wheel"],
                                          pulledBy: Kit(form: "beast", size: "m", main: "dirt", trim: "white", parts: ["shape": "quadruped", "ears": "upright", "tail": "long"]))),
    ("object crate", Kit(form: "object", size: "s", main: "wood", trim: "amber", parts: ["base": "square", "material": "wood", "top": "flat"])),
    ("ground field", Kit(form: "ground", size: "m", main: "dirt", trim: "green", parts: ["base": "field"])),
    ("ground mound", Kit(form: "ground", size: "m", main: "green", trim: "pine", parts: ["base": "mound"])),
    ("water pond", Kit(form: "water", size: "m", main: "denim", trim: "white", parts: ["base": "pond"])),
    ("water spout", Kit(form: "water", size: "s", main: "denim", trim: "white", parts: ["base": "spout"])),
    ("light flame", Kit(form: "light", size: "m", main: "red", trim: "yellow", parts: ["base": "flame"])),
    ("light lamp", Kit(form: "light", size: "m", main: "amber", trim: "white", parts: ["base": "lamp"])),
]

print("== P1 paint golden")
var spreadOK = true
for (label, kit) in spread {
    let s = KitPaint.paint(kit, colours: colours)
    let used = Set(s.frames.flatMap { $0 }.filter { $0 != 0 }).compactMap { names[Int($0)] }.sorted()
    let moving = KitPaint.moves(kit)
    print("kit \(label): \(s.w)x\(s.h) frames=\(s.frames.count) box0=\(box(s, frame: 0)) box1=\(s.frames.count > 1 ? box(s, frame: 1) : "-") ink=\(s.frames[0].filter { $0 == UInt8(colours["ink"] ?? -1) }.count)")
    print("  palette: \(used.joined(separator: " "))")
    let pic = picture(s, frame: 0)
    for r in pic.rows { print("  " + r) }
    print("  " + pic.legend.joined(separator: " "))
    spreadOK = spreadOK && s.frames.count == (moving ? 2 : 1) && s.frames.allSatisfy { $0.count == s.w * s.h } && outlined(s) && paletteOK(s)
        && used.contains("ink") && used.allSatisfy { colours[$0] != nil } && s.w > 2 && s.h > 2
}
check("P1 every spread kit paints with its outline whole, palette names in the art, and a frame count of 2 only when it moves", spreadOK)

// Determinism: the same kit gives the same bytes.
check("P1 painting is deterministic", spread.allSatisfy { KitPaint.paint($0.1, colours: colours).frames == KitPaint.paint($0.1, colours: colours).frames })

// The table covers the bible's vocabulary, and every key a template uses has a colour.
let missing = KitParts.requiredKeys.filter { KitParts.table[$0] == nil }
check("P1 every vocabulary value has a part row (missing: \(missing))", missing.isEmpty)
let known = Set("MmTtSsKWHBLEFDAVNGoO.")
let badKey = KitParts.table.filter { $0.value.rows.contains { $0.contains { !known.contains($0) } } }.keys.sorted()
check("P1 every template uses only known paint keys (bad: \(badKey))", badKey.isEmpty)
let badAlt = KitParts.table.filter { p in p.value.alt.contains { $0.key >= p.value.rows.count || $0.value.count != p.value.rows[$0.key].count } }.keys.sorted()
check("P1 every second-frame row replaces a row of its own width (bad: \(badAlt))", badAlt.isEmpty)
var unnamed: [String] = []
for c in StyleBible.kitColours {
    let k = Kit(form: "person", size: "m", main: c, trim: c)
    for key in Array("MmTtSsKWHBLEFDAVNGoO") where KitPaint.colourName(key, kit: k, colours: colours).flatMap({ colours[$0] }) == nil { unnamed.append("\(c)/\(key)") }
}
check("P1 every kit colour and paint key resolves to a palette name in the art (unresolved: \(unnamed))", unnamed.isEmpty)

// P2: crowd members differ from one another and are stable per seed.
let crowd = (0..<12).map { KitDerive.crowd(beat: "b000000000001", index: $0) }
let pics = crowd.map { KitPaint.paint($0, colours: colours).frames }
check("P2 twelve crowd members paint twelve different sprites", Set(pics.map { "\($0)" }).count == 12)
let again = (0..<12).map { KitPaint.paint(KitDerive.crowd(beat: "b000000000001", index: $0), colours: colours).frames }
check("P2 the same beat gives the same crowd, member for member", pics == again)
let other = (0..<12).map { KitPaint.paint(KitDerive.crowd(beat: "b000000000002", index: $0), colours: colours).frames }
check("P2 another beat gives another crowd", pics != other)

// A thousand derived kits all paint (no crash, a closed outline, art colours).
var allOK = true
for i in 0..<400 {
    let role: EntityRole = [.figure, .place, .thing][i % 3]
    let k = KitDerive.derive(id: "e\(i)", kind: ["mule", "cart", "chapel", "fire", "spring", "tinker", "hill", "crate"][i % 8], role: role, trait: ["red coat", "old and grey", ""][i % 3])
    let s = KitPaint.paint(k, colours: colours)
    allOK = allOK && outlined(s) && paletteOK(s) && s.frames.count == (KitPaint.moves(k) ? 2 : 1) && s.w > 2 && s.h > 2
}
check("P1 400 derived kits all paint with a whole outline and art colours", allOK)

// P3: a stage's cast as one picture shows what its figures drawn one over another show.
let hook = KitSprite(w: 3, h: 2, frames: [[1, 2, 0, 3, 0, 0], [1, 0, 2, 0, 0, 3]])
let post = KitSprite(w: 1, h: 3, frames: [[7, 8, 9]])
func composed(_ p: [CastPiece]) -> (x: Int, y: Int, w: Int, h: Int, frames: [[UInt8]])? { CastPaint.compose(p).map { ($0.x, $0.y, $0.picture.w, $0.picture.h, $0.picture.frames) } }
if let c = composed([CastPiece(sprite: hook, x: -1, y: 5, walks: true), CastPiece(sprite: post, x: 0, y: 4, walks: true)]) {
    check("P3 the picture is cropped to its figures and placed at their corner", c.x == -1 && c.y == 4 && c.w == 3 && c.h == 3)
    check("P3 a later figure covers an earlier one, clear cells do not, and a one-frame figure stands in both frames",
          c.frames == [[0, 7, 0, 1, 8, 0, 3, 9, 0], [0, 7, 0, 1, 8, 2, 0, 9, 3]])
} else { check("P3 two overlapping figures compose", false) }
check("P3 a turned figure is mirrored, in both frames", composed([CastPiece(sprite: hook, x: 0, y: 0, flip: true, walks: true)])?.frames == [[0, 2, 1, 0, 0, 3], [2, 0, 1, 3, 0, 0]])
check("P3 a figure that does not walk keeps its first frame beside one that does",
      composed([CastPiece(sprite: hook, x: 0, y: 0), CastPiece(sprite: hook, x: 3, y: 0, walks: true)])?.frames == [[1, 2, 0, 1, 2, 0, 3, 0, 0, 3, 0, 0], [1, 2, 0, 1, 0, 2, 3, 0, 0, 0, 0, 3]])
check("P3 a cast with nobody walking has one frame", composed([CastPiece(sprite: hook, x: 0, y: 0), CastPiece(sprite: post, x: 4, y: 0, walks: true)])?.frames.count == 1)
check("P3 no figures make no picture", CastPaint.compose([]) == nil)

print(failures == 0 ? "kitpaint: all checks passed" : "kitpaint: \(failures) failed")
exit(failures == 0 ? 0 : 1)
