// The looks on show (unlocks.ts looksOf): which unlocked touches the farm wears at a moment. Pure; the calendar comes in.

import Foundation

/// A look on show (unlocks.ts looksOf): id and its variant.
public struct Look: Equatable {
    public let id: String
    public let n: Int
    public init(id: String, n: Int) { self.id = id; self.n = n }
}

/// unlocks.ts looksOf: every look on show at `now` in `calendar`, in draw order.
public func looksOf(_ farm: Farm, now: Date, calendar: Calendar, rainbow: Bool, wet: Bool, star: Int) -> [Look] {
    let has = { (id: String) in farm.unlocks.contains(id) }
    let c = calendar.dateComponents([.hour, .minute, .month, .weekday], from: now)
    let hour = c.hour ?? 12, minutes = hour * 60 + (c.minute ?? 0), month = (c.month ?? 1) - 1, weekday = (c.weekday ?? 1) - 1
    let night = isNightHour(hour)
    var out: [Look] = []
    func add(_ id: String, _ n: Int = 0) { out.append(Look(id: id, n: n)) }
    if has("creek") {
        add("creek")
        if weekday == 6 && hour >= 13 && hour < 18 { add("fisher") }
    }
    if has("washday") && weekday == 1 && hour >= 8 && hour < 17 { add("washday") }
    if has("deer") && hour >= 17 && hour < 21 { add("deer", min(7, (minutes - 17 * 60) / 30)) }
    if has("woodpile") { add("woodpile", farm.pile) }
    if has("garden") { add("garden", month >= 6 && month <= 8 ? 3 : month == 5 || month == 9 ? 2 : month == 4 || month == 3 ? 1 : 0) }
    if has("birdhouse") {
        add("birdhouse")
        if month >= 2 && month <= 8 && hour >= 6 && hour < 11 { add("bluebird") }
    }
    if has("cardinal") && !night { add("cardinal") }
    if has("owl") && (hour >= 21 || hour < 5) { add("owl") }
    if has("butterflies") && month >= 4 && month <= 8 && hour >= 12 && hour < 18 { add("butterflies") }
    if has("drift") && !night {
        if month >= 8 && month <= 10 { add("leaves") } else if month == 11 || month <= 1 { add("snow") }
    }
    if has("afterrain") {
        if wet { add("puddles") }
        if rainbow { add("rainbow") }
    }
    if has("shootingstar") && night && star > 0 { add("star", star) }
    if has("mug") && hour >= 5 && hour < 10 { add("mug") }
    if has("midnightcoffee") && hour >= 0 && hour < 5 && farm.coffee == dateKey(of: now, calendar: calendar) { add("coffee") }
    if has("lunch") && minutes >= 11 * 60 + 30 && minutes < 13 * 60 + 30 { add("lunch") }
    if has("napchair") && farm.upgrades.contains("chair") && hour >= 13 && hour < 15 { add("nap") }
    if has("porchlight") && hour >= 17 && hour < 23 { add("porchlight") }
    if has("sundayhat") && weekday == 0 && hour >= 6 && hour < 21 { add("sundayhat") }
    if has("postcard") && weekday >= 1 && weekday <= 5 && hour >= 10 && hour < 18 { add("postcard") }
    if has("anniversary") && hour >= 6 && hour < 22 && isDateKey(farm.since) && farm.since.dropFirst(5) == dateKey(of: now, calendar: calendar).dropFirst(5)
        && (Int(farm.since.prefix(4)) ?? 9999) < (calendar.component(.year, from: now)) { add("cake") }
    return out
}
