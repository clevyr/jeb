// Novelty: how much a new gist repeats the live ones (docs/design/story-engine.md 2.8, "do not repeat"). The local director
// subtracts this penalty from a candidate. Gists are normalized (lowercase, letters and spaces only, spaces collapsed); an
// exact match after that is 1000, otherwise the overlap of the two word sets (Jaccard) in thousandths, rounded. The worst
// match over the list counts. Callers pass only the live gists.

import Foundation

public enum Novelty {
    /// Lowercase; every character that is not a letter becomes a space; runs of spaces collapse; the ends are trimmed.
    public static func normalize(_ s: String) -> String {
        let mapped = String(s.lowercased().map { $0.isLetter ? $0 : " " })
        return mapped.split(separator: " ").joined(separator: " ")
    }

    /// 0 (nothing repeated) to 1000 (the same gist again) in thousandths.
    public static func penalty(_ gist: String, against: [String]) -> Int {
        let g = normalize(gist)
        guard !g.isEmpty else { return 0 }
        let words = Set(g.split(separator: " "))
        var worst = 0
        for other in against {
            let o = normalize(other)
            if o == g { return 1000 }
            let ow = Set(o.split(separator: " "))
            let union = words.union(ow).count
            guard union > 0 else { continue }
            let both = words.intersection(ow).count
            worst = max(worst, (2 * both * 1000 + union) / (2 * union))   // rounded to nearest
        }
        return worst
    }
}
