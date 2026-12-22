// KitPaint: any kit as an indexed sprite (docs/design/story-engine.md 2.14, chunk 3.10b). The one generic painter: it reads the kit's parts
// from the data table (JebSim/Data/KitParts.swift), hangs each on the anchors the parts before it offer, resamples to the kit's size, resolves
// the paint keys to palette names, and draws the ink outline one cell round. A moving form (a person, a beast, an object a beast pulls) gets a
// second frame. Deterministic: the same kit and palette always give the same bytes. Foundation only; no part is named here.

import Foundation
import JebSim

/// A painted kit: indexed cells (0 is clear) of the art's palette, one array a frame.
struct KitSprite { let w: Int, h: Int; let frames: [[UInt8]] }

enum KitPaint {
    private struct Point: Hashable { let x: Int, y: Int }
    private typealias Cells = [Point: Character]

    /// The palette name of a paint key for a kit, or nil for a key with no colour.
    static func colourName(_ key: Character, kit: Kit, colours: [String: Int]) -> String? {
        func shade(_ name: String) -> String { colours[name + "_dark"] != nil ? name + "_dark" : (KitParts.shades[name] ?? name) }
        switch key {
        case "M": return kit.main
        case "m": return shade(kit.main)
        case "T": return kit.trim
        case "t": return shade(kit.trim)
        case "S": return KitParts.skins[kit.parts["skin"] ?? ""] ?? "skin"
        case "s": return "skin_dark"
        default: return KitParts.keyColours[key]
        }
    }

    /// The kit's parts in painting order: the form's base (or its default), then every slot's value in slot order, then the features.
    static func parts(of kit: Kit) -> [KitPart] {
        var out: [KitPart] = []
        for slot in kit.parts.keys.sorted() { if let p = KitParts.part(form: kit.form, slot: slot, value: kit.parts[slot]!) { out.append(p) } }
        for f in kit.features { if let p = KitParts.part(form: kit.form, slot: "feature", value: f) { out.append(p) } }
        if !out.contains(where: { $0.at == "root" && !$0.texture }), let d = KitParts.defaultRoots[kit.form].flatMap({ KitParts.table[$0] }) { out.insert(d, at: 0) }
        return out
    }

    /// Whether the kit draws in two frames.
    static func moves(_ kit: Kit) -> Bool { KitParts.movingForms.contains(kit.form) || kit.pulledBy != nil }

    // MARK: Composing the paint keys

    private static func stretched(_ rows: [String], to width: Int) -> [[Character]] {
        let design = max(1, rows.map(\.count).max() ?? 1)
        return rows.map { row in
            let cs = Array(row) + Array(repeating: Character("."), count: design - row.count)
            return (0..<width).map { cs[$0 * design / width] }
        }
    }

    private static func compose(_ kit: Kit, frame: Int) -> Cells {
        var roots: [KitPart] = [], later: [KitPart] = []
        for p in parts(of: kit) { if p.at == "root" && !p.texture { roots.append(p) } else { later.append(p) } }
        var stamps: [(layer: Int, order: Int, cells: Cells, texture: [[Character]]?)] = []
        var anchors: [String: [(x: Int, y: Int, span: Int)]] = [:]
        var order = 0

        func rows(_ p: KitPart, width: Int?) -> [[Character]] {
            var r = p.rows
            if frame == 1 { for (i, row) in p.alt where i < r.count { r[i] = row } }
            return width.map { stretched(r, to: $0) } ?? r.map { Array($0) }
        }
        func place(_ p: KitPart, origin: Point, grid: [[Character]], scale: Double) {
            var cells: Cells = [:]
            for (y, row) in grid.enumerated() { for (x, ch) in row.enumerated() where ch != "." { cells[Point(x: origin.x + x, y: origin.y + y)] = ch } }
            stamps.append((p.layer, order, cells, nil)); order += 1
            for (name, points) in p.anchors {
                for a in points { anchors[name, default: []].append((origin.x + Int(Double(a.x) * scale), origin.y + a.y, grid.first?.count ?? 0)) }
            }
        }
        for p in roots { let g = rows(p, width: nil); place(p, origin: Point(x: -p.pin.x, y: -p.pin.y), grid: g, scale: 1) }
        var pending = later.filter { !$0.texture }
        var progress = true
        while progress && !pending.isEmpty {
            progress = false
            for (i, p) in pending.enumerated() {
                guard let name = p.at.split(separator: ",").map(String.init).first(where: { anchors[$0] != nil }) else { continue }
                for a in anchors[name]! {
                    let width = p.overhang.map { a.span + 2 * $0 }
                    let scale = width.map { Double($0) / Double(max(1, p.width)) } ?? 1
                    place(p, origin: Point(x: a.x - (p.overhang ?? p.pin.x), y: a.y - p.pin.y), grid: rows(p, width: width), scale: scale)
                }
                pending.remove(at: i)
                progress = true
                break
            }
        }
        for p in later where p.texture { stamps.append((p.layer, order, [:], rows(p, width: nil))); order += 1 }
        var canvas: Cells = [:]
        for s in stamps.sorted(by: { ($0.layer, $0.order) < ($1.layer, $1.order) }) {
            if let tile = s.texture, let th = Optional(tile.count), th > 0, let tw = tile.first?.count, tw > 0 {
                for (pt, ch) in canvas where ch == "M" {
                    let c = tile[((pt.y % th) + th) % th][((pt.x % tw) + tw) % tw]
                    if c != "." { canvas[pt] = c }
                }
            } else {
                for (pt, ch) in s.cells { canvas[pt] = ch }
            }
        }
        return canvas
    }

    // MARK: Indexed grids

    private struct Grid { var w: Int, h: Int, px: [UInt8] }

    /// One kit as an indexed grid (no outline) for each frame, all the same size.
    private static func grids(_ kit: Kit, colours: [String: Int]) -> [Grid] {
        let frames = (0..<(moves(kit) ? 2 : 1)).map { compose(kit, frame: $0) }
        let keys = frames.flatMap { $0.keys }
        guard let minX = keys.map(\.x).min(), let maxX = keys.map(\.x).max(), let minY = keys.map(\.y).min(), let maxY = keys.map(\.y).max() else {
            return frames.map { _ in Grid(w: 1, h: 1, px: [0]) }
        }
        let w = maxX - minX + 1, h = maxY - minY + 1
        let q = KitParts.sizeQuarters[kit.form]?[kit.size] ?? KitParts.defaultQuarters[kit.size] ?? 4
        let nw = max(1, w * q / 4), nh = max(1, h * q / 4)
        var cache: [Character: UInt8] = [:]
        func index(_ ch: Character) -> UInt8 {
            if let c = cache[ch] { return c }
            let i = colourName(ch, kit: kit, colours: colours).flatMap { colours[$0] }.map { UInt8(clamping: $0) } ?? 0
            cache[ch] = i
            return i
        }
        return frames.map { cells in
            var px = [UInt8](repeating: 0, count: nw * nh)
            for y in 0..<nh { for x in 0..<nw {
                let sx = x * 4 / q, sy = y * 4 / q
                if let ch = cells[Point(x: minX + sx, y: minY + sy)] { px[y * nw + x] = index(ch) }
            } }
            return Grid(w: nw, h: nh, px: px)
        }
    }

    /// A kit's frames joined with the beast that pulls it, on the right, bottoms level, a trace between.
    private static func joined(_ kit: Kit, colours: [String: Int]) -> [Grid] {
        let own = grids(kit, colours: colours)
        guard let beast = kit.pulledBy else { return own }
        let pulled = grids(beast, colours: colours)
        let wood = UInt8(clamping: colours["wood"] ?? 0)
        return own.indices.map { f in
            let a = own[f], b = pulled[min(f, pulled.count - 1)]
            let gap = KitParts.pullGap, w = a.w + gap + b.w, h = max(a.h, b.h)
            var px = [UInt8](repeating: 0, count: w * h)
            for y in 0..<a.h { for x in 0..<a.w { px[(h - a.h + y) * w + x] = a.px[y * a.w + x] } }
            for y in 0..<b.h { for x in 0..<b.w { px[(h - b.h + y) * w + a.w + gap + x] = b.px[y * b.w + x] } }
            for x in 0..<gap where h >= 3 { px[(h - 3) * w + a.w + x] = wood }
            return Grid(w: w, h: h, px: px)
        }
    }

    /// The kit as a sprite: its grids with the ink outline round every opaque cell (one cell bigger on every side), like a drop's picture.
    static func paint(_ kit: Kit, colours: [String: Int]) -> KitSprite {
        let ink = UInt8(clamping: colours["ink"] ?? 0)
        let all = joined(kit, colours: colours), grids0 = all[0]
        let frames = all.map { g -> [UInt8] in
            let w = g.w + 2, h = g.h + 2
            func at(_ x: Int, _ y: Int) -> UInt8 { x >= 0 && y >= 0 && x < g.w && y < g.h ? g.px[y * g.w + x] : 0 }
            var out = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w {
                let own = at(x - 1, y - 1)
                if own != 0 { out[y * w + x] = own }
                else if at(x - 2, y - 1) != 0 || at(x, y - 1) != 0 || at(x - 1, y - 2) != 0 || at(x - 1, y) != 0 { out[y * w + x] = ink }
            } }
            return out
        }
        return KitSprite(w: grids0.w + 2, h: grids0.h + 2, frames: frames)
    }
}

// MARK: - The cast as one picture

/// One figure of a stage: its sprite, where its top-left stands on the band, whether it faces the other way and whether its frames run.
struct CastPiece {
    let sprite: KitSprite
    let x: Int, y: Int
    var flip = false
    var walks = false
}

enum CastPaint {
    /// The pieces, back to front, as one picture cropped to them, and the band place of its top-left. Two frames when any piece walks (a
    /// piece that does not keeps its first in both), else one.
    static func compose(_ pieces: [CastPiece]) -> (x: Int, y: Int, picture: KitSprite)? {
        guard let x0 = pieces.map(\.x).min(), let y0 = pieces.map(\.y).min(),
              let x1 = pieces.map({ $0.x + $0.sprite.w }).max(), let y1 = pieces.map({ $0.y + $0.sprite.h }).max() else { return nil }
        let w = x1 - x0, h = y1 - y0
        let count = pieces.contains { $0.walks && $0.sprite.frames.count > 1 } ? 2 : 1
        let frames = (0..<count).map { f -> [UInt8] in
            var out = [UInt8](repeating: 0, count: w * h)
            for p in pieces {
                let s = p.sprite, cells = s.frames[p.walks ? f % s.frames.count : 0]
                for y in 0..<s.h {
                    let row = (p.y - y0 + y) * w + p.x - x0
                    for x in 0..<s.w {
                        let c = cells[y * s.w + (p.flip ? s.w - 1 - x : x)]
                        if c != 0 { out[row + x] = c }
                    }
                }
            }
            return out
        }
        return (x0, y0, KitSprite(w: w, h: h, frames: frames))
    }
}
