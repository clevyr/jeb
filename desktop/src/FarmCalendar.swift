// The farm's day arithmetic on the local calendar (Calendar.current), which JebSim never reads: the rules themselves are in
// JebSim/Farm (Festival.swift, Almanac.swift, Unlocks.swift); these hand them the app's calendar.

import Foundation
import JebSim

func dateKeyOf(_ date: Date) -> String {
    dateKey(of: date, calendar: Calendar.current)
}

extension Farm {
    func dropLooks(now: Date) -> [(sprite: DropSprite, art: DropArt?)] { dropLooks(now: now, calendar: Calendar.current) }
    func festivalTint(now: Date) -> String { festivalTint(now: now, calendar: Calendar.current) }
}
