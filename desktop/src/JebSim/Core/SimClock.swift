// The sim's time source and wake scheduler. Everything that asks "what time is it" or "wake me at" goes through the
// installed `simClock`, so a script can drive a day with a manual clock (JEB_SIMDAY, Bench.swift) and the app runs on the
// system clock. One scheduler with lanes: `sim` is never paused, `stage:<id>` lanes are pausable scene time. Foundation
// only. See docs/design/engine.md section 4 and docs/design/story-engine.md section 2.4.

import Foundation

/// A named lane of wakes. `sim` is never paused (the story advances while a scene is paused); a `stage:<id>` lane is one
/// scene's time: while it is paused its remaining time is frozen, so on resume every wake's deadline shifts by the
/// paused duration.
public struct SimLane: Hashable {
    public let name: String
    public init(name: String) { self.name = name }
    public static let sim = SimLane(name: "sim")
    public static func stage(_ id: String) -> SimLane { SimLane(name: "stage:" + id) }
    public var isStage: Bool { name != "sim" }
}

/// Identifies one scheduled wake (or one recurring wake for its whole life), for `cancel(_:)`.
public struct SimToken: Hashable {
    public let id: Int
}

public protocol SimClock: AnyObject {
    var now: Date { get }
    var calendar: Calendar { get }

    /// One wake at `at` in `lane`. A wake under a `key` replaces any earlier wake with the same key in the same lane.
    @discardableResult
    func schedule(at: Date, lane: SimLane, key: String?, _ fire: @escaping () -> Void) -> SimToken
    /// One wake `seconds` from now in the lane's own time (a stage lane's time is its scene's, not the wall clock's).
    @discardableResult
    func schedule(after seconds: TimeInterval, lane: SimLane, key: String?, _ fire: @escaping () -> Void) -> SimToken
    /// A wake every `every` seconds of lane time: the first `phase` seconds from now, then on that grid (a missed slot is
    /// skipped, never doubled). The grid is kept in lane time, so a stage lane's fire times shift by each pause.
    @discardableResult
    func recurring(every: TimeInterval, lane: SimLane, phase: TimeInterval, _ fire: @escaping () -> Void) -> SimToken

    func cancel(_ token: SimToken)
    func cancel(key: String, lane: SimLane)
    /// Drops every wake in the lane (a scene tearing down).
    func cancel(lane: SimLane)

    /// Freezes the lane's time: nothing in it fires until `resume`. Pausing `sim` is not allowed (ignored).
    func pause(_ lane: SimLane)
    func resume(_ lane: SimLane)

    /// Wakes fired in the lane so far (measuring only: logStats prints the count per period). A stage lane counts each
    /// group of wakes fired together once; the sim lane counts each one-shot wake (recurring ones are not counted).
    func fired(in lane: SimLane) -> Int

    /// Moves the sim's time forward by `seconds` (dev time skip, chunk 3.14; catch-up, 3.11): sim wakes now due fire in deadline order,
    /// a recurring sim wake fires once for the missed span, stage lanes keep their own time. Zero or negative is ignored.
    func skip(by seconds: TimeInterval)
}

public extension SimClock {
    @discardableResult
    func schedule(at: Date, key: String, _ fire: @escaping () -> Void) -> SimToken { schedule(at: at, lane: .sim, key: key, fire) }
    func cancel(key: String) { cancel(key: key, lane: .sim) }
}

/// The book of wakes shared by both clocks: lanes with their pause state, wakes in lane time. No clock of its own; callers
/// pass `now`. A wake's lane time is its deadline minus the lane's paused total, so a pause moves nothing and a resume
/// shifts the deadlines by the paused duration.
struct WakeBook {
    struct Wake {
        let token: Int
        var seq: Int
        let lane: SimLane
        let key: String?
        var laneTime: Date
        let every: TimeInterval?
        /// Padding after the deadline (system clock only) and the shortest timer delay.
        let pad: TimeInterval
        let minDelay: TimeInterval
        let tolerance: TimeInterval
        let fire: () -> Void
    }
    struct LaneState {
        var shift: TimeInterval = 0
        var pausedAt: Date?
    }

    var lanes: [SimLane: LaneState] = [:]
    var wakes: [Int: Wake] = [:]
    private var seq = 0
    private var tokens = 0

    func shift(of lane: SimLane, at now: Date) -> TimeInterval {
        let s = lanes[lane] ?? LaneState()
        return s.shift + (s.pausedAt.map { now.timeIntervalSince($0) } ?? 0)
    }

    func isPaused(_ lane: SimLane) -> Bool { lanes[lane]?.pausedAt != nil }

    /// The deadline in clock time (meaningful while the lane runs).
    func due(_ w: Wake) -> Date { w.laneTime.addingTimeInterval(lanes[w.lane]?.shift ?? 0) }

    @discardableResult
    mutating func add(at: Date, now: Date, lane: SimLane, key: String?, every: TimeInterval? = nil,
                      pad: TimeInterval, minDelay: TimeInterval, tolerance: TimeInterval, _ fire: @escaping () -> Void) -> SimToken {
        if let key { cancel(key: key, lane: lane) }
        seq += 1
        tokens += 1
        wakes[tokens] = Wake(token: tokens, seq: seq, lane: lane, key: key, laneTime: at.addingTimeInterval(-shift(of: lane, at: now)),
                             every: every, pad: pad, minDelay: minDelay, tolerance: tolerance, fire: fire)
        return SimToken(id: tokens)
    }

    mutating func cancel(_ token: SimToken) { wakes[token.id] = nil }
    mutating func cancel(key: String, lane: SimLane) {
        for (t, w) in wakes where w.lane == lane && w.key == key { wakes[t] = nil }
    }
    mutating func cancel(lane: SimLane) {
        for (t, w) in wakes where w.lane == lane { wakes[t] = nil }
        if lanes[lane]?.pausedAt == nil { lanes[lane] = nil }
    }

    mutating func pause(_ lane: SimLane, now: Date) {
        guard lane.isStage else { return }
        var s = lanes[lane] ?? LaneState()
        if s.pausedAt == nil { s.pausedAt = now }
        lanes[lane] = s
    }

    /// Moves every deadline in a lane by `by` seconds (a time skip moves the sim lane's wall-clock deadlines earlier).
    mutating func shiftLane(_ lane: SimLane, by s: TimeInterval) {
        var st = lanes[lane] ?? LaneState()
        st.shift += s
        lanes[lane] = st
    }

    mutating func resume(_ lane: SimLane, now: Date) {
        guard var s = lanes[lane], let p = s.pausedAt else { return }
        s.shift += now.timeIntervalSince(p)
        s.pausedAt = nil
        lanes[lane] = s
    }

    /// Wakes in lanes that are running, in (deadline, order scheduled) order.
    var running: [(wake: Wake, due: Date)] {
        wakes.values.filter { !isPaused($0.lane) }.map { ($0, due($0)) }.sorted { ($0.due, $0.wake.seq) < ($1.due, $1.wake.seq) }
    }

    var earliest: (wake: Wake, due: Date)? {
        wakes.values.filter { !isPaused($0.lane) }.map { ($0, due($0)) }.min { ($0.due, $0.wake.seq) < ($1.due, $1.wake.seq) }
    }

    /// Takes a fired wake off the book; a recurring one goes back on at its next grid slot after `now`, same token.
    mutating func take(_ w: Wake, now: Date) {
        wakes[w.token] = nil
        guard let every = w.every else { return }
        var next = w.laneTime.addingTimeInterval(every)
        let ltNow = now.addingTimeInterval(-shift(of: w.lane, at: now))
        if next <= ltNow {
            let missed = (ltNow.timeIntervalSince(next) / every).rounded(.down) + 1
            next = next.addingTimeInterval(missed * every)
        }
        seq += 1
        var again = w
        again.seq = seq
        again.laneTime = next
        wakes[w.token] = again
    }
}

// sim-lint:system-clock-begin
/// The wall clock plus a skew (the dev time skip; 0 unless skipped), or a fixed moment (JEB_NOW, for a fixture render). The book keeps
/// every lane in wall-clock time: a sim wake asked for at sim time `at` is booked at `at - skew`, and a skip moves the sim lane's booked
/// deadlines earlier by the skip, so stage lanes and the run loop never see the skew. One RunLoop timer (common mode) is armed for the
/// earliest due wake. Stage lanes and recurring wakes keep running on real time under a fixed clock (as the scene clock
/// and the app tick did before); only a one-shot `sim` wake is dropped, as a fixed clock never schedules the story.
public final class SystemSimClock: SimClock {
    private let fixed: Date?
    private var book = WakeBook()
    private var timer: Timer?
    private var armed: (token: Int, ready: Date)?
    private var counts: [SimLane: Int] = [:]
    /// Wakes fired so far in the sim lane (measuring only: logStats prints the count per period).
    public var fired: Int { counts[.sim] ?? 0 }

    /// Seconds the sim runs ahead of the wall clock (dev time skip; only grows).
    public private(set) var skew: TimeInterval

    public init(fixed: Date?, skew: TimeInterval = 0) {
        self.fixed = fixed
        self.skew = max(0, skew)
    }

    public var now: Date { (fixed ?? Date()).addingTimeInterval(skew) }
    public var calendar: Calendar { Calendar.current }
    public func fired(in lane: SimLane) -> Int { counts[lane] ?? 0 }

    @discardableResult
    public func schedule(at: Date, lane: SimLane, key: String?, _ fire: @escaping () -> Void) -> SimToken {
        let isSim = !lane.isStage
        let token = book.add(at: isSim ? at.addingTimeInterval(-skew) : at, now: Date(), lane: lane, key: key, pad: isSim ? 0.05 : 0, minDelay: isSim ? 0.05 : 0.001,
                             tolerance: isSim ? 0.05 : 0.03, fire)
        if fixed != nil && isSim { book.cancel(token) } else { rearm() }
        return token
    }

    @discardableResult
    public func schedule(after seconds: TimeInterval, lane: SimLane, key: String?, _ fire: @escaping () -> Void) -> SimToken {
        schedule(at: (lane.isStage ? Date() : now).addingTimeInterval(seconds), lane: lane, key: key, fire)
    }

    @discardableResult
    public func recurring(every: TimeInterval, lane: SimLane, phase: TimeInterval, _ fire: @escaping () -> Void) -> SimToken {
        let t = Date()
        let token = book.add(at: t.addingTimeInterval(phase), now: t, lane: lane, key: nil, every: every, pad: 0, minDelay: 0.001,
                             tolerance: lane.isStage ? 0.03 : every / 10, fire)
        rearm()
        return token
    }

    public func cancel(_ token: SimToken) { book.cancel(token); rearm() }
    public func cancel(key: String, lane: SimLane) { book.cancel(key: key, lane: lane); rearm() }
    public func cancel(lane: SimLane) { book.cancel(lane: lane); rearm() }
    public func pause(_ lane: SimLane) { book.pause(lane, now: Date()); rearm() }
    public func resume(_ lane: SimLane) { book.resume(lane, now: Date()); rearm() }

    public func skip(by seconds: TimeInterval) {
        guard seconds > 0 else { return }
        skew += seconds
        book.shiftLane(.sim, by: -seconds)
        rearm()
    }

    private func rearm() {
        guard let e = book.earliest else { timer?.invalidate(); timer = nil; armed = nil; return }
        let ready = e.due.addingTimeInterval(e.wake.pad)
        if let a = armed, a.token == e.wake.token, a.ready == ready, timer != nil { return }
        timer?.invalidate()
        let t = Timer(timeInterval: max(e.wake.minDelay, ready.timeIntervalSince(Date())), repeats: false) { [weak self] _ in self?.run() }
        t.tolerance = e.wake.tolerance
        RunLoop.main.add(t, forMode: .common)
        timer = t
        armed = (e.wake.token, ready)
    }

    /// Fires everything due within 2 ms, in (deadline, order scheduled) order; each stage lane's group counts once.
    private func run() {
        timer = nil
        armed = nil
        let t = Date().addingTimeInterval(0.002)
        let due = book.running.filter { $0.due.addingTimeInterval($0.wake.pad) <= t }
        var stageLanes = Set<SimLane>()
        for d in due {
            book.take(d.wake, now: Date())
            if d.wake.lane.isStage { stageLanes.insert(d.wake.lane) } else if d.wake.every == nil { counts[.sim, default: 0] += 1 }
        }
        for lane in stageLanes { counts[lane, default: 0] += 1 }
        for d in due { d.wake.fire() }
        rearm()
    }
}

// sim-lint:system-clock-end

/// A clock that only moves when told to: `now` is settable, wakes wait until `advanceToNextWake` or `advance(to:)`.
/// Paused lanes hold their wakes (their deadlines shift on resume, measured on this clock's `now`).
public final class ManualSimClock: SimClock {
    public var now: Date
    public var calendar: Calendar
    private var book = WakeBook()
    private var counts: [SimLane: Int] = [:]

    public init(now: Date, calendar: Calendar = Calendar(identifier: .gregorian)) {
        self.now = now
        self.calendar = calendar
    }

    public func fired(in lane: SimLane) -> Int { counts[lane] ?? 0 }

    @discardableResult
    public func schedule(at: Date, lane: SimLane, key: String?, _ fire: @escaping () -> Void) -> SimToken {
        book.add(at: at, now: now, lane: lane, key: key, pad: 0, minDelay: 0, tolerance: 0, fire)
    }

    @discardableResult
    public func schedule(after seconds: TimeInterval, lane: SimLane, key: String?, _ fire: @escaping () -> Void) -> SimToken {
        schedule(at: now.addingTimeInterval(seconds), lane: lane, key: key, fire)
    }

    @discardableResult
    public func recurring(every: TimeInterval, lane: SimLane, phase: TimeInterval, _ fire: @escaping () -> Void) -> SimToken {
        book.add(at: now.addingTimeInterval(phase), now: now, lane: lane, key: nil, every: every, pad: 0, minDelay: 0, tolerance: 0, fire)
    }

    public func cancel(_ token: SimToken) { book.cancel(token) }
    public func cancel(key: String, lane: SimLane) { book.cancel(key: key, lane: lane) }
    public func cancel(lane: SimLane) { book.cancel(lane: lane) }
    public func pause(_ lane: SimLane) { book.pause(lane, now: now) }
    public func resume(_ lane: SimLane) { book.resume(lane, now: now) }

    /// The earliest pending wake in a running lane (ties go to the one scheduled first).
    public var nextWake: Date? { book.earliest?.due }
    public var pendingKeys: [String] { book.wakes.values.compactMap(\.key).sorted() }

    /// Moves `now` to the earliest wake (never backwards) and fires it. False when nothing is pending.
    @discardableResult
    public func advanceToNextWake() -> Bool {
        guard let e = book.earliest else { return false }
        if e.due > now { now = e.due }
        book.take(e.wake, now: now)
        counts[e.wake.lane, default: 0] += 1
        e.wake.fire()
        return true
    }

    /// The manual clock's skip is an advance: every wake due by `now + seconds` fires in order.
    public func skip(by seconds: TimeInterval) {
        guard seconds > 0 else { return }
        advance(to: now.addingTimeInterval(seconds))
    }

    /// Fires every wake due by `date`, in (time, order scheduled) order, then sets `now` to `date`.
    public func advance(to date: Date) {
        while let e = book.earliest, e.due <= date { advanceToNextWake() }
        if date > now { now = date }
    }
}
