// Cadence: when to ask the model for story, and when the local director takes the slot instead (docs/design/story-engine.md 2.9,
// chunk 3.7). Pure decision functions with no timers: every input (now, the calendar, the hours, the day's first and last activity,
// the day's asks, the pending event triggers, the Creative switch) is passed in, and the answer says what to do and, when nothing
// is due, when to look again.
//
// The working window is the setting's hours (default 8 to 17) on weekdays, stretched earlier to the day's first activity and later
// to the last one seen so far. Slots fall at the window's start plus a third and plus two thirds of its span. An event ask (a
// return, people together, a project shift) waits for 10 quiet minutes after the last trigger; at most 2 sent a day (an event taken
// locally costs neither the cap nor a try). Every ask counts
// against ASKS_PER_DAY, retries included, and a slot ask wins over an event ask for the budget. A written ask with no reply after
// 15 minutes goes to the local director. There is one ask file, so while a written ask is inside those 15 minutes no other is made.
//
// Foundation only.

import Foundation

public enum AskState: String { case written, answered, declined, expired, local }

/// One of today's `story_ask` rows: its slot (`am`, `pm`, `event`), when it was made, its tries (retries included) and its state.
public struct AskRecord: Equatable {
    /// The row's id when it came from the world's table (the cadence never reads it; the driver uses it to mark the row).
    public let id: String?
    public let slot: String
    public let at: Date
    public let tries: Int
    public let state: AskState
    public init(slot: String, at: Date, tries: Int, state: AskState, id: String? = nil) { self.id = id; self.slot = slot; self.at = at; self.tries = tries; self.state = state }
}

public struct CadenceInput {
    public var now: Date
    public var calendar: Calendar
    public var hours: (start: Int, end: Int)
    public var firstActivity: Date?
    public var lastActivity: Date?
    public var asks: [AskRecord]
    /// When each event trigger (returned, together, projectShift) arrived and has not been handled.
    public var triggers: [Date]
    public var creative: Bool
    public init(now: Date, calendar: Calendar, hours: (start: Int, end: Int), firstActivity: Date?, lastActivity: Date?, asks: [AskRecord], triggers: [Date], creative: Bool) {
        self.now = now; self.calendar = calendar; self.hours = hours; self.firstActivity = firstActivity; self.lastActivity = lastActivity
        self.asks = asks; self.triggers = triggers; self.creative = creative
    }
}

public enum CadenceDecision: Equatable {
    /// Write an ask for this slot (`am`, `pm` or `event`).
    case ask(String)
    /// Take this slot locally (no ask).
    case local(String)
    /// Nothing is due; look again at this time.
    case wait(Date)
    case none
}

public enum Cadence {
    /// The working window of the day `on` falls in, or nil on a weekend.
    public static func window(on day: Date, calendar: Calendar, hours: (start: Int, end: Int), first: Date?, last: Date?) -> (start: Date, end: Date)? {
        guard StoryLocal.isWorkingDay(day, calendar: calendar),
              var start = calendar.date(bySettingHour: hours.start, minute: 0, second: 0, of: day),
              var end = calendar.date(bySettingHour: hours.end % 24, minute: 0, second: 0, of: day) else { return nil }
        if hours.end >= 24 { end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) ?? end }
        if let first, first < start { start = first }
        if let last, last > end { end = last }
        return (start, end)
    }

    /// The day's two slots, oldest first: the window's start plus a third and plus two thirds of its span. Empty on a weekend.
    public static func slots(on day: Date, calendar: Calendar, hours: (start: Int, end: Int), first: Date?, last: Date?) -> [(slot: String, at: Date)] {
        guard let w = window(on: day, calendar: calendar, hours: hours, first: first, last: last) else { return [] }
        let span = w.end.timeIntervalSince(w.start)
        return [("am", w.start.addingTimeInterval(span / 3)), ("pm", w.start.addingTimeInterval(span * 2 / 3))]
    }

    /// What to do now.
    public static func decide(_ i: CadenceInput) -> CadenceDecision {
        let w = window(on: i.now, calendar: i.calendar, hours: i.hours, first: i.firstActivity, last: i.lastActivity)
        let slots = slots(on: i.now, calendar: i.calendar, hours: i.hours, first: i.firstActivity, last: i.lastActivity)
        let covered = Set(i.asks.map(\.slot))
        // Every try counts, whatever the row's state: an ask that timed out to local was still sent. A slot taken locally with no ask has 0 tries.
        let used = i.asks.reduce(0) { $0 + $1.tries }
        let inHours = w.map { i.now >= $0.start && i.now <= $0.end } ?? false
        let canAsk = i.creative && inHours
        let toCome = slots.filter { !covered.contains($0.slot) }

        // A declined ask (the mod failed twice) goes local at once; a written ask nobody answered by its deadline goes local.
        if let d = i.asks.filter({ $0.state == .declined }).min(by: { $0.at < $1.at }) { return .local(d.slot) }
        let waiting = i.asks.filter { $0.state == .written }.sorted { $0.at < $1.at }
        for a in waiting where a.at.addingTimeInterval(Limits.replyDeadline) <= i.now { return .local(a.slot) }
        let deadlines = waiting.map { $0.at.addingTimeInterval(Limits.replyDeadline) }

        // A new ask would overwrite one still waiting for its reply: wait for that one's deadline first.
        func ask(_ slot: String) -> CadenceDecision { deadlines.first.map { .wait($0) } ?? .ask(slot) }

        // A slot that is due: asked when it can be, local otherwise. Slot asks win over event asks.
        if let due = toCome.first(where: { $0.at <= i.now }) {
            return canAsk && used < Limits.asksPerDay ? ask(due.slot) : .local(due.slot)
        }

        // An event: local at once when no ask is possible; otherwise after the quiet time, within the caps.
        var wake = deadlines + toCome.map(\.at)
        if let last = i.triggers.max() {
            if !canAsk { return .local("event") }
            let settled = last.addingTimeInterval(Limits.eventDebounce)
            if i.now < settled { return .wait(min(settled, wake.min() ?? settled)) }
            let events = i.asks.filter { $0.slot == "event" && $0.tries > 0 }.count   // event asks sent; a local event row (tries 0) is not one
            return events < Limits.eventAsksMax && used + toCome.count < Limits.asksPerDay ? ask("event") : .local("event")
        }
        wake = wake.filter { $0 > i.now }
        return wake.min().map { .wait($0) } ?? .none
    }
}
