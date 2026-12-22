// Chunk 3.17 tests for the drawn sprite (SpriteCheck, and Director.apply taking one in), compiled with jebsim-test.swift by
// run-jebsim-test.sh. main.swift calls runSpriteTests. SP1 reads STORY_SPRITE_VECTORS from the contract fixture and checks them
// against the real font, palette and stock sprites, read from the mod's pixel-art.ts as text.
import Foundation
import JebSim

private func repoText(_ path: String) -> String? {
    ProcessInfo.processInfo.environment["JEBSIM_REPO"].flatMap { try? String(contentsOfFile: $0 + path, encoding: .utf8) }
}

private func references() -> SpriteCheck.References? {
    guard let text = repoText("/mod/hooks/pixel-art.ts") else { return nil }
    let lines = text.components(separatedBy: "\n")
    func literal(_ prefix: String) -> Any? {
        lines.first { $0.hasPrefix(prefix) }.flatMap { try? JSONSerialization.jsonObject(with: Data($0.dropFirst(prefix.count).utf8)) }
    }
    guard let palette = literal("export const PIXEL_PALETTE: readonly number[] = ") as? [Int],
          let colours = literal("export const PIXEL_COLOUR: Readonly<Record<string, number>> = ") as? [String: Int],
          let font = literal("export const PIXEL_FONT: Readonly<Record<string, string>> = ") as? [String: String] else { return nil }
    var stock: [(w: Int, h: Int, frames: [[UInt8]])] = []
    for line in lines where line.hasPrefix("  '") && line.contains(": { w: ") {
        let parts = line.components(separatedBy: "'")
        let numbers = parts[2].components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
        let frames = stride(from: 3, to: parts.count, by: 2).map { i -> [UInt8] in
            let pairs = Array(Data(base64Encoded: parts[i]) ?? Data())
            return stride(from: 0, to: pairs.count, by: 2).flatMap { Array(repeating: pairs[$0 + 1], count: Int(pairs[$0])) }
        }
        stock.append((numbers[0], numbers[1], frames))
    }
    // The palette words only need to tell colours apart: alpha set, as the app's are, so black is not clear.
    return SpriteCheck.References(font: font, palette: palette.enumerated().map { $0 == 0 ? 0 : 0xFF00_0000 | UInt32($1) }, colours: colours, stock: stock)
}

/// STORY_SPRITE_VECTORS: each line `  ['name', 'sprite', 'outcome'],`.
private func vectors() -> [(name: String, json: String, out: String)] {
    guard let ts = repoText("/mod/tests/fixtures/story-contract.ts"), let start = ts.range(of: "export const STORY_SPRITE_VECTORS") else { return [] }
    return ts[start.upperBound...].components(separatedBy: "\n").filter { $0.hasPrefix("  ['") && $0.hasSuffix("'],") }.compactMap { line in
        let parts = String(line.dropFirst(4).dropLast(3)).components(separatedBy: "', '")
        return parts.count == 3 ? (parts[0], parts[1], parts[2]) : nil
    }
}

func runSpriteTests(_ check: (String, Bool) -> Void) {
    let all = vectors()
    guard let refs = references(), !all.isEmpty else { check("SP1 the vectors and the art read", false); return }
    var sprites: [String: EntitySprite] = [:]
    for v in all {
        let raw = try? JSONSerialization.jsonObject(with: Data(v.json.utf8), options: [.fragmentsAllowed])
        let sprite = EntitySprite(raw)
        sprites[v.name] = sprite
        check("SP1 \(v.name) is \(v.out)", (sprite.map { SpriteCheck.passes($0, refs) } ?? false) == (v.out == "kept"))
    }

    guard let good = sprites["a plain picture"], let bad = sprites["a stock sprite frame"] else { check("SP2 the vectors are there", false); return }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 11))!
    // The newcomer made by a reply that draws `sprite` for it, and what the store kept.
    func apply(_ sprite: EntitySprite, refs: SpriteCheck.References?) -> (store: InMemoryCanonStore, entity: CanonEntity?, kit: Kit?) {
        let store = InMemoryCanonStore(seed: 0x57)
        let canon = Canon(store: store, seed: 0x4A45_4253, theme: .appalachian, calendar: cal)
        let tinker = DirectorNewcomer(ref: "n1", role: .figure, kind: "tinker", trait: "mends carts", kit: KitUpgrade.fromGrammar1("revenuer"), sprite: sprite)
        let reply = DirectorReply(id: "a0123456789ab", summary: "A tinker.", thread: .keep, newcomers: [tinker], beats: [], departs: [], interpretations: [], plants: [], wants: [])
        _ = Director.apply(reply, canon: canon, currents: Currents(seed: 0x4A45_4253), fit: Fit30(), sprites: refs, slackHit: { _ in false }, now: now)
        let entity = canon.entities().first
        return (store, entity, entity.map { canon.kit(of: $0) })
    }
    let kept = apply(good, refs: refs)
    check("SP2 an admitted sprite is kept with its newcomer", kept.entity.flatMap { kept.store.loadSprite(entity: $0.id) } == good)
    let rejected = apply(bad, refs: refs)
    check("SP2 a rejected sprite keeps the newcomer with its kit and no sprite",
          rejected.entity != nil && rejected.kit == KitUpgrade.fromGrammar1("revenuer") && rejected.entity.flatMap { rejected.store.loadSprite(entity: $0.id) } == nil)
    let unchecked = apply(good, refs: nil)
    check("SP2 with nothing to check against, no sprite is kept", unchecked.entity != nil && unchecked.entity.flatMap { unchecked.store.loadSprite(entity: $0.id) } == nil)
    if let e = kept.entity {
        let other = EntitySprite(w: 6, h: 6, frames: 1, rows: Array(repeating: "kkkkkk", count: 6))
        check("SP3 a second write is refused and the first kept", !kept.store.saveEntity(e, sprite: other) && kept.store.loadSprite(entity: e.id) == good)
        let hidden = kept.store.setSpriteHidden(entity: e.id, true) && kept.store.loadSprite(entity: e.id)?.hidden == true
        let shown = kept.store.setSpriteHidden(entity: e.id, false) && kept.store.loadSprite(entity: e.id) == good
        check("SP4 a sprite is hidden and shown again, its picture unchanged", hidden && shown)
        check("SP4 an entity with no sprite has nothing to hide", !kept.store.setSpriteHidden(entity: "e000000000000", true))
    }
    let drawn = StageKit(id: "e00000000000a", kit: "{}", rests: "ground", sprite: good)
    let plain = StageKit(id: "e00000000000b", kit: "{}", rests: "ground")
    func cast(_ people: [StageKit]) -> StageCast { StageCast(beat: "b000000000001", people: people, things: [], crowd: [], place: nil) }
    check("SP4 the step line counts the sprites a cast carries, and says nothing with none",
          cast([drawn, plain]).debug == "p2t0c0+s1" && cast([plain]).debug == "p1t0c0")
}
