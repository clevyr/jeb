// The sim's settings, handed in by the app (which reads the environment once; JebSim never does). The story's durations
// are in seconds, divided by the story scale (measuring only: a scripted day in minutes).

import Foundation

public struct SimConfig {
    /// Story durations are divided by this (at least 1).
    public let storyScale: Double
    /// Where the story starts: "home" or a session token, and how many seconds ago he got there (fixtures and scripted days).
    public let placeSeed: String?
    public let placeSince: Double?
    /// A fixed hour of the day (with its fraction), in place of the clock's.
    public let fixedHour: Double?

    public init(storyScale: Double = 1, placeSeed: String? = nil, placeSince: Double? = nil, fixedHour: Double? = nil) {
        self.storyScale = max(1, storyScale)
        self.placeSeed = placeSeed
        self.placeSince = placeSince
        self.fixedHour = fixedHour
    }

    private func secs(_ s: Double) -> Double { s / storyScale }
    public var minStay: Double { secs(60) }
    public var capStay: Double { secs(180) }
    public var defaultStay: Double { secs(90) }
    public var spellLow: Double { secs(900) }
    public var spellMedium: Double { secs(300) }
    public var spellHigh: Double { secs(60) }
    public var callLife: Double { secs(900) }
    public var tripWindow: Double { secs(3600) }
    public var tripLimit: Int { 4 }
    public var longWorkSeconds: Double { secs(1800) }
    public var leaveSeconds: Double { secs(5) }
    public var roadSeconds: Double { secs(12) }
    public var arriveSeconds: Double { secs(6) }
    public var errandsPerDay: Int { 2 }
    public var errandHours: [Int] { [10, 15] }
    public var areaAbsence: TimeInterval { 3 * 86400 }
}
