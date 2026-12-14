// The sim's time source and wake scheduler. Everything that asks "what time is it" or "wake me at" goes through the
// installed `simClock`, so a script can drive a day with a manual clock (JEB_SIMDAY, Bench.swift) and the app runs on the
// system clock. Foundation only. See docs/design/engine.md section 4.

import Foundation

public protocol SimClock: AnyObject {
    var now: Date { get }
    /// One wake at `at`, under `key`; it replaces any earlier wake with the same key.
    func schedule(at: Date, key: String, _ fire: @escaping () -> Void)
    /// Drops the wake under `key`, if any.
    func cancel(key: String)
}

// sim-lint:system-clock-begin
/// The wall clock, or a fixed moment (JEB_NOW, for a fixture render). Wakes are RunLoop timers on the main loop; a fixed
/// clock schedules none.
public final class SystemSimClock: SimClock {
    private let fixed: Date?
    private var timers: [String: Timer] = [:]
    /// Wakes fired so far (measuring only: logStats prints the count per period).
    public private(set) var fired = 0

    public init(fixed: Date?) { self.fixed = fixed }

    public var now: Date { fixed ?? Date() }

    public func schedule(at: Date, key: String, _ fire: @escaping () -> Void) {
        cancel(key: key)
        guard fixed == nil else { return }
        let t = Timer(timeInterval: max(0.05, at.timeIntervalSince(now) + 0.05), repeats: false) { [weak self] _ in self?.fired += 1; fire() }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timers[key] = t
    }

    public func cancel(key: String) {
        timers.removeValue(forKey: key)?.invalidate()
    }
}

// sim-lint:system-clock-end

/// A clock that only moves when told to: `now` is settable, wakes wait until `advanceToNextWake` or `advance(to:)`.
public final class ManualSimClock: SimClock {
    public var now: Date
    private var pending: [String: (at: Date, seq: Int, fire: () -> Void)] = [:]
    private var seq = 0

    public init(now: Date) { self.now = now }

    public func schedule(at: Date, key: String, _ fire: @escaping () -> Void) {
        seq += 1
        pending[key] = (at, seq, fire)
    }

    public func cancel(key: String) { pending[key] = nil }

    /// The earliest pending wake (ties go to the one scheduled first).
    private var first: (key: String, at: Date, seq: Int, fire: () -> Void)? {
        pending.map { (key: $0.key, at: $0.value.at, seq: $0.value.seq, fire: $0.value.fire) }
            .min { ($0.at, $0.seq) < ($1.at, $1.seq) }
    }

    public var nextWake: Date? { first?.at }
    public var pendingKeys: [String] { pending.keys.sorted() }

    /// Moves `now` to the earliest wake (never backwards) and fires it. False when nothing is pending.
    @discardableResult
    public func advanceToNextWake() -> Bool {
        guard let w = first else { return false }
        pending[w.key] = nil
        if w.at > now { now = w.at }
        w.fire()
        return true
    }

    /// Fires every wake due by `date`, in (time, order scheduled) order, then sets `now` to `date`.
    public func advance(to date: Date) {
        while let w = first, w.at <= date { advanceToNextWake() }
        if date > now { now = date }
    }
}
