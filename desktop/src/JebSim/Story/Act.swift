// What he meets on the road. The choice is an act id; today each id is the name of the sprite the stage draws for it
// (the stage maps an act id to its sprite one to one).

import Foundation

public struct Wayside {
    public let act: String, day: Bool, night: Bool, lines: [String]
    public init(act: String, day: Bool, night: Bool, lines: [String]) { self.act = act; self.day = day; self.night = night; self.lines = lines }
}

public enum Acts {
    /// The wayside for the seed among those that fit the hour of day; nil if none does.
    public static func wayside(seed: UInt32, night: Bool) -> Wayside? {
        let ok = WAYSIDES.filter { night ? $0.night : $0.day }
        return ok.isEmpty ? nil : ok[Int((seed >> 5) % UInt32(ok.count))]
    }
}
