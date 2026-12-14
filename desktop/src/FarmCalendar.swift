// The farm's day arithmetic that reads the local calendar (Calendar.current), which JebSim never does: the date key of a
// moment, whole days between two keys, and the farm's festival tint and creative drops for a given moment.

import Foundation
import JebSim

func dateKeyOf(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

/// Whole days from one date key to another (local calendar).
func daysBetween(_ from: String, _ to: String) -> Int {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
    guard let a = f.date(from: from), let b = f.date(from: to) else { return Int.max }
    return Calendar.current.dateComponents([.day], from: a, to: b).day ?? Int.max
}

extension Farm {
    /// The creative sprites on show now (drops.ts dropLooks): structures, then live decor in its hours; at most 8.
    func dropLooks(now: Date) -> [(sprite: DropSprite, art: DropArt?)] {
        let today = dateKeyOf(now), hour = Calendar.current.component(.hour, from: now)
        var out: [(sprite: DropSprite, art: DropArt?)] = []
        func add(_ s: DropSprite) {
            let custom = art.first { $0.id == s.sprite }
            guard dropSpriteNames[s.sprite] != nil || custom != nil, out.count < 8 else { return }
            out.append((s, custom))
        }
        structures.forEach { $0.forEach(add) }
        for item in decor {
            let age = daysBetween(item.day, today)
            let live = item.lasts == "week" ? age >= 0 && age < 7 : age == 0
            if live && (item.window.map { hour >= $0.from && hour < $0.to } ?? true) { item.sprites.forEach(add) }
        }
        return out
    }

    func festivalTint(now: Date) -> String { festival.d != "" && festival.d == dateKeyOf(now) ? festival.tint : "" }
}
