// The picture-safety rules for a model-drawn sprite (chunk 3.17). The same rules as storySpriteOf in mod/hooks/story.ts, held to
// the shared vectors in mod/tests/fixtures/story-contract.ts; the limits are StyleBible's. JebSim cannot see the art, so the app
// passes the font, the palette and the stock sprites in as plain data.
//
// Foundation only.

import Foundation

/// A drawn sprite: `rows` holds h * frames strings of w legend characters or `.` (the drops' grammar, `DropArt.legend`).
public struct EntitySprite: Equatable {
    public let w: Int, h: Int, frames: Int
    public let rows: [String]
    /// Set by the user (the hide switch); a hidden sprite draws the kit.
    public var hidden: Bool
    public init(w: Int, h: Int, frames: Int, rows: [String], hidden: Bool = false) {
        self.w = w; self.h = h; self.frames = frames; self.rows = rows; self.hidden = hidden
    }

    /// A reply's `sprite` value as the mod's check reads it; nil when a field is missing or of the wrong type. No frames is one.
    public init?(_ raw: Any?) {
        func int(_ v: Any?) -> Int? {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return Int(exactly: n.doubleValue)
        }
        guard let d = raw as? [String: Any], let w = int(d["w"]), let h = int(d["h"]), let rows = d["rows"] as? [String],
              let frames = d["frames"] == nil ? 1 : int(d["frames"]) else { return nil }
        self.init(w: w, h: h, frames: frames, rows: rows)
    }
}

public enum SpriteCheck {
    /// What a sprite is checked against.
    public struct References {
        /// Each legend character's colour word. A frame is its colour words, row by row, 0 for a clear cell.
        fileprivate let colours: [Character: UInt32]
        fileprivate let stock: Set<[[UInt32]]>
        /// The 15 bits, top row first, of every letter and digit of the 3x5 font.
        fileprivate let glyphs: Set<Int>

        /// The art as parsed: the font's 15-character glyphs, the palette's colour words (index 0 clear), the colour names' palette
        /// indices, and every stock sprite's frames as palette indices.
        public init(font: [String: String], palette: [UInt32], colours: [String: Int], stock: [(w: Int, h: Int, frames: [[UInt8]])]) {
            func word(_ index: Int) -> UInt32 { index != 0 && palette.indices.contains(index) ? palette[index] : 0 }
            self.colours = DropArt.legend.compactMapValues { colours[$0].map(word) }
            self.stock = Set(stock.flatMap { s in
                s.frames.map { frame in SpriteCheck.trimmed((0..<s.h).map { y in (0..<s.w).map { x in word(Int(frame[y * s.w + x])) } }) }
            })
            glyphs = Set(font.compactMap { key, bits in
                guard key.count == 1, let ch = key.first, ch.isASCII, ch.isLetter || ch.isNumber else { return nil }
                return Int(bits, radix: 2)
            })
        }
    }

    /// Sides and frames within the bible's, `h * frames` rows of `w` legend characters or `.`; every frame opaque enough, no stock
    /// sprite's frame and no text.
    public static func passes(_ sprite: EntitySprite, _ refs: References) -> Bool {
        let w = sprite.w, h = sprite.h, rows = sprite.rows
        guard StyleBible.spriteSides.contains(w), StyleBible.spriteSides.contains(h), StyleBible.spriteFrames.contains(sprite.frames),
              rows.count == h * sprite.frames, rows.reduce(0, { $0 + $1.utf8.count }) <= StyleBible.spriteBytes,
              rows.allSatisfy({ $0.utf8.count == w && $0.allSatisfy { $0 == "." || DropArt.legend[$0] != nil } }) else { return false }
        let need = Int((Double(w * h) * StyleBible.spriteOpaque).rounded(.up))
        return (0..<sprite.frames).allSatisfy { f in
            let grid = rows[f * h..<(f + 1) * h].map { row in row.map { refs.colours[$0] ?? 0 } }
            let opaque = grid.reduce(0) { $0 + $1.filter { $0 != 0 }.count }
            return opaque >= need && !refs.stock.contains(trimmed(grid)) && !hasText(grid, refs.glyphs)
        }
    }

    /// Whether two or more 3x5 windows read as a letter or digit: by their opaque cells, or by the cells of any one colour.
    private static func hasText(_ grid: [[UInt32]], _ glyphs: Set<Int>) -> Bool {
        var found = 0
        for y in 0...(grid.count - 5) {
            for x in 0...(grid[0].count - 3) {
                let cells = (0..<15).map { grid[y + $0 / 3][x + $0 % 3] }
                func isGlyph(_ on: (UInt32) -> Bool) -> Bool { glyphs.contains(cells.reduce(0) { $0 << 1 | (on($1) ? 1 : 0) }) }
                if isGlyph({ $0 != 0 }) || Set(cells).contains(where: { colour in colour != 0 && isGlyph({ $0 == colour }) }) { found += 1 }
                if found >= 2 { return true }
            }
        }
        return false
    }

    /// The frame without its fully clear border rows and columns, so padding does not tell two pictures apart.
    fileprivate static func trimmed(_ grid: [[UInt32]]) -> [[UInt32]] {
        let ys = grid.indices.filter { y in grid[y].contains { $0 != 0 } }
        let xs = (0..<(grid.first?.count ?? 0)).filter { x in grid.contains { $0[x] != 0 } }
        guard let top = ys.first, let bottom = ys.last, let left = xs.first, let right = xs.last else { return [] }
        return grid[top...bottom].map { Array($0[left...right]) }
    }
}
