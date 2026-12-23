// Plants: when a hidden consequence sprouts (docs/design/story-engine.md 2.8). The time is fixed by the world seed and the
// plant's id, so it is the same on every run and on every machine: dueFrom plus a stable hash modulo the window, never
// Swift's randomized Hasher. `Canon.sweep` sprouts every hidden plant whose time has come, a late one included.

import Foundation

public enum Plants {
    /// FNV-1a over the bytes, 64 bit. Stable across runs, unlike `Hasher`.
    static func fnv1a(_ s: String) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01B3 }
        return h
    }

    /// When the plant sprouts: `dueFrom` plus (hash of seed and id) mod the window in seconds, so it falls in [dueFrom, dueTo).
    public static func sproutTime(_ plant: Plant, seed: UInt64) -> Date {
        let span = UInt64(max(0, plant.dueTo.timeIntervalSince(plant.dueFrom)))
        guard span > 0 else { return plant.dueFrom }
        let h = Currents.mix(fnv1a("\(seed)|\(plant.id)"))
        return plant.dueFrom.addingTimeInterval(TimeInterval(h % span))
    }
}
