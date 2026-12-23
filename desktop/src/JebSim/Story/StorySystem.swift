// The story system: which one place the scene shows, and the trips between places. Pure
// model, no drawing: every window and screen renders from the one StorySystem the App
// owns (main.swift), driven by the wall clock, so they all agree. While the scenes
// are paused it still moves on by the clock; a scene that resumes reads the current
// state and never replays a trip.
//
//   places   the homestead (the default), and a camp for each live session
//   home     he acts out the busiest session's record (the lead, held while it talks)
//   calls    the only reasons to leave: each has a priority and a 15 minute life
//   pacing   a home spell before a call may send him (by priority), a few trips an hour
//   visits   they last while the reason does, between 1 and 3 minutes, then home
//   trips    leaving beat, the road (sometimes a wayside encounter), arrival beat
//   thread   one running storyline a day from a fixed pool, one step a trip
//
// No model call and no network: every line is built from the fixed vocabulary in
// JebSim/Data/StoryFiller.swift. The only things taken from a session are its token (for the place
// name), what its record has on, and when it last spoke; the thread state file
// holds the day's thread id and step and nothing else.

import Foundation

public enum Place: Equatable {
    case home, camp(String)
    public var camp: String? { if case .camp(let t) = self { return t } else { return nil } }
}
public enum Reason { case newArea, areaAgain, event, hands, longWork, ship, weather, errand, ended, night, homeward }
public enum Priority: Int, Comparable {
    case low, medium, high
    public static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }
}

/// A reason to go and see a session. The area calls need the record's area key (see `areaKey`).
public enum CallKind {
    case newArea, areaAgain, event, hands, longWork, ship, weather, errand
    public var priority: Priority {
        switch self {
        case .newArea: return .high
        case .areaAgain, .event: return .medium
        case .hands, .longWork, .ship, .weather, .errand: return .low
        }
    }
    public var reason: Reason {
        switch self {
        case .newArea: return .newArea
        case .areaAgain: return .areaAgain
        case .event: return .event
        case .hands: return .hands
        case .longWork: return .longWork
        case .ship: return .ship
        case .weather: return .weather
        case .errand: return .errand
        }
    }
}

public struct Call {
    public let kind: CallKind, token: String, at: Date, seq: Int
    public var priority: Priority { kind.priority }
}

public struct Trip {
    public let id: Int
    public let from: Place, to: Place
    public let start: Date
    public let reason: Reason
    public let leave: String, road: String, arrive: String
    public let wayside: String?   // the act id met on the road (see Act.swift)
    public let roadCast: StageCast?     // what the road beat draws (nil when it draws nothing)
    public let arriveCast: StageCast?   // what the arrival beat draws, at the place he arrives
    let castSeconds: Double             // how long the arrival cast lingers: the beat's duration, at least 90 seconds
    let leaveSeconds: Double, roadSeconds: Double
    public var areaLines = false  // the arrival line is one of the camp's area beats
    public var leaveEnd: Date { start.addingTimeInterval(leaveSeconds) }
    public var end: Date { leaveEnd.addingTimeInterval(roadSeconds) }
    /// The road beat's line is up for the middle third of the walk.
    public var lineFrom: Date { leaveEnd.addingTimeInterval(roadSeconds * 0.375) }
    public var lineTo: Date { leaveEnd.addingTimeInterval(roadSeconds * 0.667) }
}

/// Where a trip gets a planned beat from (the local director's, through the canon). Nil from `beatSource` leaves the filler as it is.
public protocol StoryBeatSource: AnyObject {
    /// The earliest planned beat for `cue` that is due by `at` on its local day, with its bubble line and what it draws. It is marked
    /// shown as it is taken, so it is not offered again. Nil when none is due.
    func takeBeat(cue: Cue, at: Date) -> TakenBeat?
}

/// One drawn thing of a beat's cast: the entity (or crowd member) id, its kit as canonical JSON, and where it rests
/// ("ground", "air:<band>" or "on:<entity id>", already grounded by the gate's rule 4c). `sprite` is its drawn picture, drawn in place
/// of the kit; nil when it has none or it is hidden.
public struct StageKit: Equatable {
    public let id: String
    public let kit: String
    public let rests: String
    public let sprite: EntitySprite?
    public init(id: String, kit: String, rests: String, sprite: EntitySprite? = nil) { self.id = id; self.kit = kit; self.rests = rests; self.sprite = sprite }
}

/// What a planned beat draws: its live figures (people), things, a crowd of seeded onlookers, and the place it is set in (a backdrop).
public struct StageCast: Equatable {
    public let beat: String
    public let people: [StageKit]
    public let things: [StageKit]
    public let crowd: [StageKit]
    public let place: StageKit?
    /// The ids of the named people and things in the beat's `who` order (the Stage draws them in this order); empty means people, then things.
    public let order: [String]
    public init(beat: String, people: [StageKit], things: [StageKit], crowd: [StageKit], place: StageKit?, order: [String] = []) {
        self.beat = beat; self.people = people; self.things = things; self.crowd = crowd; self.place = place; self.order = order
    }
    /// The measuring form: ` cast=p2t1c3@place+s1` (people, things, crowd; "@place" when a place is drawn; "+sN" for N drawn sprites).
    public var debug: String {
        let sprites = (people + things + (place.map { [$0] } ?? [])).filter { $0.sprite != nil }.count
        return "p\(people.count)t\(things.count)c\(crowd.count)" + (place == nil ? "" : "@place") + (sprites == 0 ? "" : "+s\(sprites)")
    }
}

/// A planned beat taken: its id, bubble line, kind, how long it holds the stage, and its cast (nil when it draws nothing).
public struct TakenBeat: Equatable {
    public let id: String, short: String
    public let kind: BeatKind
    public let duration: TimeInterval
    public let cast: StageCast?
    public init(id: String, short: String, kind: BeatKind, duration: TimeInterval = 90, cast: StageCast? = nil) {
        self.id = id; self.short = short; self.kind = kind; self.duration = duration; self.cast = cast
    }
}

public enum StoryKind { case home, camp, road }
public enum StoryPhase { case stay, leave, road, arrive }

/// What a session's record had on at the last look, for the edges that make calls.
private struct Track { var event = false, hands = false, truck = false, weather = false, busySince: Date?, longFired = false, area: String? }

public final class StorySystem {
    public var onChange: (() -> Void)?
    /// When set, a trip's road line and arrival line come from a due planned beat; with none due the filler runs unchanged.
    public weak var beatSource: StoryBeatSource?
    public private(set) var place = Place.home
    private var arrivedAt: Date
    public private(set) var calls: [Call] = []
    public private(set) var acting: String?
    private var tracks: [String: Track] = [:]
    private var last: [String: LiveRecord] = [:]   // each session's last record (a goodbye plays it once the session is gone)
    private var live: [String: LiveRecord] = [:]
    private var trip: Trip?
    private var tripCall: Call?                    // the call the trip in flight answers
    private var visitCall: Call?                   // the call this visit answers (none: a seeded place, a goodbye)
    private var lastTrip: Trip?
    private var stay: (cast: StageCast?, short: String, until: Date, key: String)?   // a camp or home beat's line and cast, while he stays
    private var stayLookAt = Date.distantPast
    /// The world's seed for the easter egg draw; nil draws none. Taken up at the next look.
    var eggSeed: UInt64?
    private var visit: EggVisit?                   // the easter egg visit on today's date, whatever the time
    private var tripCount = 0
    private var tripStarts: [Date] = []            // when each outbound trip started (the hourly limit)
    private var callSeq = 0
    private var errands: (day: String, n: Int) = ("", 0)
    private var areaLast: [String: Date] = [:]     // when each area was last worked (areas data: see noteAreas)
    public private(set) var areas = Areas()        // the areas read from the store (see noteAreas)
    private var thread: (day: String, id: String, step: Int)?
    private let clock: SimClock
    private let config: SimConfig
    private let stateStore: StoryStateStore
    private let textFit: TextFit
    private var started = false
    private var lastSignature = ""

    public init(clock: SimClock, config: SimConfig, stateStore: StoryStateStore, textFit: TextFit, now: Date? = nil) {
        self.clock = clock
        self.config = config
        self.stateStore = stateStore
        self.textFit = textFit
        arrivedAt = now ?? clock.now
        load()
    }

    private func spell(_ p: Priority) -> Double { p == .high ? config.spellHigh : p == .medium ? config.spellMedium : config.spellLow }
    /// A call lasts `callLife` past the home spell its priority needs, so one raised on arrival home still gets its turn.
    private func expiry(_ c: Call) -> Date { c.at.addingTimeInterval(spell(c.kind.priority) + config.callLife) }

    /// The hour of the day with its fraction: the config's fixed hour, else the clock's own.
    private func hourNow() -> Double {
        if let fixed = config.fixedHour { return fixed }
        let c = clock.calendar.dateComponents([.hour, .minute], from: clock.now)
        return Double(c.hour ?? 12) + Double(c.minute ?? 0) / 60
    }

    // MARK: Driving

    /// The store changed: take the records in and decide. The caller applies the scenes after this.
    public func ingest(live: [String: LiveRecord], now: Date? = nil) {
        let now = now ?? clock.now
        self.live = live
        sync(now)
        reschedule(now)
        lastSignature = view(now: now).signature
    }

    /// The minute, or a deadline: decide again; the scenes are told if what they draw changed.
    public func tick() {
        let now = clock.now
        sync(now)
        reschedule(now)
        let sig = view(now: now).signature
        if sig != lastSignature { lastSignature = sig; onChange?() }
    }

    /// The areas read from the store, before the next ingest: each area's last worked day (`seen`) is when it was last
    /// worked, and a key with no area yet raises no call. One made and worked today, and not yet visited, is new.
    public func noteAreas(_ read: Areas) {
        areas = read
        let today = dateKey(of: clock.now, calendar: clock.calendar)
        for (key, area) in read {
            if area.day == today && area.seen == today { continue }
            // The mod moves `seen` to today as a session starts there, often before its record arrives: an area
            // already known keeps its earlier day, so a return after a long absence still reads as one.
            if area.seen == today && areaLast[key] != nil { continue }
            if let seen = dateOfKey(area.seen) { areaLast[key] = max(areaLast[key] ?? seen, seen) }
        }
    }

    public var queueCount: Int { calls.count }
    public func record(of token: String) -> LiveRecord? { live[token] ?? last[token] }
    /// The records of the last ingest.
    public var liveRecords: [String: LiveRecord] { live }
    /// Every record `record(of:)` answers for: the live ones, else each session's last.
    public var records: [String: LiveRecord] { last.merging(live) { _, current in current } }
    /// Whether it is night by the config's fixed hour, else the clock's own.
    public var isNight: Bool { night() }
    public var tripCountToday: Int { thread?.step ?? 0 }
    /// Measuring only: the state for a fixture's or a scripted day's check.
    public var debug: String {
        let now = clock.now, v = view(now: now)
        var to = "-"
        if let t = v.trip { if case .camp(let c) = t.to { to = c } else { to = "home" } }
        let waiting = calls.map { "\($0.kind)@\($0.token)" }.joined(separator: ",")
        let areaKey = (v.trip?.to ?? place).camp.flatMap { areaOf(.camp($0))?.key } ?? "-"
        return "place=\(v.kind == .home ? "home" : v.kind == .camp ? "camp:\(v.token ?? "")" : "road") phase=\(v.phase) queue=\(waiting) to=\(to) reason=\(v.trip.map { "\($0.reason)" } ?? "-") acting=\(v.acting ?? "-") step=\(thread?.step ?? -1) area=\(areaKey) arealines=\(v.trip?.areaLines == true ? 1 : 0)\(v.cast.map { " cast=\($0.debug)" } ?? "") line=\(v.line ?? "-")"
    }

    // MARK: The view

    public func view(now: Date) -> StoryView {
        var v = StoryView()
        v.queue = calls.count
        func set(_ p: Place) { if case .camp(let t) = p { v.kind = .camp; v.token = t } else { v.kind = .home; v.acting = acting } }
        if let t = trip {
            v.trip = t
            if now < t.leaveEnd {
                set(t.from); v.phase = .leave; v.line = t.leave; v.goodbye = t.reason == .ended
            } else if now < t.end {
                v.kind = .road; v.phase = .road; v.cast = t.roadCast
                if now >= t.lineFrom && now < t.lineTo { v.line = t.road }
            } else {
                set(t.to); v.phase = .arrive; v.line = t.arrive; v.cast = t.arriveCast
            }
            return v
        }
        set(place)
        if let t = lastTrip, now < t.end.addingTimeInterval(config.arriveSeconds) { v.phase = .arrive; v.line = t.arrive; v.trip = nil }
        if let t = lastTrip, let c = t.arriveCast, now < t.end.addingTimeInterval(t.castSeconds) { v.cast = c }
        else if let s = stay, now < s.until, s.key == stayKey { v.cast = s.cast; v.line = s.short }
        else if v.phase == .stay, let e = visit, now >= e.start, now < e.end { v.cast = e.cast; v.line = e.line }
        return v
    }

    // MARK: Rules

    private var shown: [String: LiveRecord] = [:]
    private func night() -> Bool { isNightHour(Int(hourNow())) }

    private func sync(_ now: Date) {
        shown = live.filter { $0.value.isCurrent(now: now) && !$0.value.hidden }
        for (t, r) in shown { last[t] = r }
        if let t = trip, now >= t.end { arrive(t, now) }
        if !started { started = true; seedPlace(now) }
        track(now)
        pruneCalls(now)
        updateLead()
        errandCall(now)
        if trip == nil, let (to, reason, call) = decide(now) { begin(to, reason, call, now) }
        if trip == nil { refreshStay(now) } else { stay = nil }
        visit = eggSeed.flatMap { EasterEggs.visit(on: now, seed: $0, calendar: clock.calendar) }
        let keep = Set(shown.keys).union([place, trip?.from, trip?.to].compactMap { p -> String? in if case .camp(let t)? = p { return t } else { return nil } })
        for t in Array(last.keys) where !keep.contains(t) { last[t] = nil }
    }

    private var stayKey: String { if case .camp(let t) = place { return "camp:" + t } else { return "home" } }

    /// While he stays at a camp or at home, a due beat cued there (camp or home) gives the view its line, and its cast when it has one, for
    /// the beat's duration, at least 90 seconds. None is taken until the arrival is over, which would hide it. Looked for at most every
    /// 30 seconds; nothing changes when no such beat is due.
    private func refreshStay(_ now: Date) {
        if let s = stay, s.key == stayKey, now < s.until { return }
        stay = nil
        if let t = lastTrip, now < arrivalEnds(t).max()! { return }
        guard now >= stayLookAt else { return }
        stayLookAt = now.addingTimeInterval(30)
        let cue: Cue = { if case .camp = place { return .camp } else { return .home } }()
        guard let b = beatSource?.takeBeat(cue: cue, at: now) else { return }
        stay = (b.cast, b.short, now.addingTimeInterval(max(b.duration, 90)), stayKey)
    }

    /// When a trip's arrival line comes down and, when it has one, its arrival cast goes.
    private func arrivalEnds(_ t: Trip) -> [Date] {
        [config.arriveSeconds, t.arriveCast == nil ? nil : t.castSeconds].compactMap { $0.map { t.end.addingTimeInterval($0) } }
    }

    private func visiting(_ t: String) -> Bool {
        if place == .camp(t) { return true }
        if let trip, trip.to == .camp(t) { return true }
        return false
    }

    /// The session's area key, when its record carries one.
    private func areaKey(_ token: String, _ r: LiveRecord) -> String? { r.area }

    /// The read area of the camp a place is, from the session's record (live, else its last).
    private func areaOf(_ p: Place) -> (key: String, area: Area)? {
        guard case .camp(let t) = p, let key = record(of: t)?.area, let area = areas[key] else { return nil }
        return (key, area)
    }

    /// A call joins on an edge (a thing turning on), once per kind and session, never for the place he is at.
    private func raise(_ kind: CallKind, _ t: String, _ now: Date) {
        guard !visiting(t), !calls.contains(where: { $0.kind == kind && $0.token == t }) else { return }
        callSeq += 1
        calls.append(Call(kind: kind, token: t, at: now, seq: callSeq))
    }

    /// Finds the edges in each record: a happening, hands, a truck, test weather turning on; a long busy stretch; an area seen first, or after a long absence.
    private func track(_ now: Date) {
        for t in Array(tracks.keys) where shown[t] == nil { tracks[t] = nil }
        for t in shown.keys.sorted() {
            let r = shown[t]!
            var tr = tracks[t] ?? Track()
            if r.event != nil && !tr.event { raise(.event, t, now) }
            if !r.hands.isEmpty && !tr.hands { raise(.hands, t, now) }
            if r.truck != nil && !tr.truck { raise(.ship, t, now) }
            if r.weather != nil && !tr.weather { raise(.weather, t, now) }
            tr.event = r.event != nil; tr.hands = !r.hands.isEmpty; tr.truck = r.truck != nil; tr.weather = r.weather != nil
            if isBusy(r) {
                if tr.busySince == nil { tr.busySince = now }
                if !tr.longFired, now.timeIntervalSince(tr.busySince!) >= config.longWorkSeconds { tr.longFired = true; raise(.longWork, t, now) }
            } else {
                tr.busySince = nil; tr.longFired = false
            }
            if let key = areaKey(t, r), areas[key] != nil {
                if tr.area != key {
                    if let seen = areaLast[key] { if now.timeIntervalSince(seen) >= config.areaAbsence { raise(.areaAgain, t, now) } } else { raise(.newArea, t, now) }
                    tr.area = key
                }
                areaLast[key] = now
            }
            tracks[t] = tr
        }
    }

    /// Whether a call's reason is still on in the session's record (a call for a thing that has gone is dropped).
    private func stillOn(_ k: CallKind, _ r: LiveRecord) -> Bool {
        switch k {
        case .event: return r.event != nil
        case .hands: return !r.hands.isEmpty
        case .ship: return r.truck != nil
        case .weather: return r.weather != nil
        case .longWork: return isBusy(r)
        case .newArea, .areaAgain, .errand: return true
        }
    }

    /// Drops calls that waited their life out, or whose session is gone or is the place he is at. A happening, a ship, hands
    /// or weather is news he goes to hear about after it is over; only a long work stretch ends with the work.
    private func pruneCalls(_ now: Date) {
        calls.removeAll { c in
            guard let r = shown[c.token], !visiting(c.token), now < expiry(c) else { return true }
            return c.kind == .longWork && !stillOn(c.kind, r)
        }
    }

    /// At home he acts out the busiest session's record; the lead holds while busy or talking.
    private func updateLead() {
        guard place == .home else { return }
        acting = pickLead(shown, current: acting, now: clock.now)
    }

    /// A step of the day's thread that needs a place: at most two a day, at set hours, when a session is live and the long home spell is up.
    private func errandCall(_ now: Date) {
        guard place == .home, trip == nil, !shown.isEmpty, !night() else { return }
        let day = dateKey(of: now, calendar: clock.calendar)
        if errands.day != day { errands = (day, 0) }
        guard errands.n < config.errandsPerDay, Int(hourNow()) >= config.errandHours[errands.n], now.timeIntervalSince(arrivedAt) >= config.spellLow,
              !calls.contains(where: { $0.kind == .errand }) else { return }
        let toks = shown.keys.sorted()
        raise(.errand, toks[Int(hashOf("\(day)|errand|\(errands.n)") % UInt32(toks.count))], now)
        if calls.contains(where: { $0.kind == .errand }) { errands.n += 1 }
    }

    /// JEB_PLACE=home|<token> (fixtures and scripted days): where he starts, and how long ago he got there.
    private func seedPlace(_ now: Date) {
        guard let seed = config.placeSeed, !seed.isEmpty else { return }
        let since = config.placeSince
        if seed == "home" {
            place = .home
            arrivedAt = now.addingTimeInterval(-(since ?? 0))
            acting = shown.keys.sorted().first
        } else {
            place = .camp(seed)
            arrivedAt = now.addingTimeInterval(-(since ?? 60))
        }
    }

    /// The call to answer now: the highest priority, first come first served, that the pacing allows. `direct` is a hop from one visit to
    /// the next call (medium or high only, no home spell); otherwise from home, after the spell its priority needs. Night: high calls only.
    private func nextCall(_ now: Date, direct: Bool) -> Call? {
        guard tripStarts.filter({ now.timeIntervalSince($0) < config.tripWindow }).count < config.tripLimit else { return nil }
        let stayed = now.timeIntervalSince(arrivedAt), isNight = night()
        let ok = calls.filter { c in
            if isNight && c.priority != .high { return false }
            return direct ? c.priority >= .medium : stayed >= spell(c.priority)
        }
        return ok.min { ($1.priority, $0.seq) < ($0.priority, $1.seq) }
    }

    /// Whether the visit's reason has run its course (a thing on lasts while it is on; the rest take the default stay).
    private func visitOver(_ t: String, _ r: LiveRecord, stayed: Double) -> Bool {
        if stayed >= config.capStay { return true }
        guard let c = visitCall, c.token == t else { return stayed >= config.defaultStay }
        switch c.kind {
        case .event, .hands, .ship, .weather: return !stillOn(c.kind, r)
        case .newArea, .areaAgain, .longWork, .errand: return stayed >= config.defaultStay
        }
    }

    private func decide(_ now: Date) -> (Place, Reason, Call?)? {
        let stayed = now.timeIntervalSince(arrivedAt)
        switch place {
        case .camp(let t):
            guard let r = shown[t] else { // ended: the goodbye, then home (or on to a call of medium or more)
                let next = nextCall(now, direct: true)
                return (next.map { .camp($0.token) } ?? .home, .ended, next)
            }
            guard stayed >= config.minStay else { return nil }
            if night() && visitCall?.priority != .high { return (.home, .night, nil) }
            guard visitOver(t, r, stayed: stayed) else { return nil }
            if let next = nextCall(now, direct: true) { return (.camp(next.token), next.kind.reason, next) }
            return (.home, .homeward, nil)
        case .home:
            guard let c = nextCall(now, direct: false) else { return nil }
            return (.camp(c.token), c.kind.reason, c)
        }
    }

    private func begin(_ to: Place, _ reason: Reason, _ call: Call?, _ now: Date) {
        if case .camp(let n) = to {
            calls.removeAll { $0.token == n }
            tripStarts.append(now)
        }
        tripStarts.removeAll { now.timeIntervalSince($0) >= config.tripWindow }
        tripCall = call
        tripCount += 1
        trip = makeTrip(from: place, to: to, reason: reason, now: now)
    }

    private func arrive(_ t: Trip, _ now: Date) {
        place = t.to
        arrivedAt = t.end
        lastTrip = t
        trip = nil
        visitCall = t.to == .home ? nil : tripCall
        tripCall = nil
        acting = nil
        if t.to == .home { updateLead() }
    }

    // MARK: One wake at the next deadline

    private let wakeKey = "story"

    private func reschedule(_ now: Date) {
        clock.cancel(key: wakeKey)
        guard let at = nextWake(now) else { return }
        clock.schedule(at: at, key: wakeKey) { [weak self] in self?.tick() }
    }

    private func nextWake(_ now: Date) -> Date? {
        var c: [Date] = []
        if let t = trip {
            c += [t.leaveEnd, t.lineFrom, t.lineTo, t.end]
        } else {
            if let t = lastTrip { c += arrivalEnds(t) }
            if let s = stay { c.append(s.until) }
            if let e = visit { c += [e.start, e.end] }
            switch place {
            case .home:
                for k in calls { c += [expiry(k), arrivedAt.addingTimeInterval(spell(k.kind.priority))] }
                if !shown.isEmpty { c.append(arrivedAt.addingTimeInterval(config.spellLow)) }
                if let a = acting, let r = shown[a], !r.line.isEmpty { c.append(Date(timeIntervalSince1970: r.saidAt / 1000 + 8)) }
            case .camp:
                c += [arrivedAt.addingTimeInterval(config.minStay), arrivedAt.addingTimeInterval(config.defaultStay), arrivedAt.addingTimeInterval(config.capStay)]
                for k in calls { c.append(expiry(k)) }
            }
            if calls.count > 0 || place == .home, let oldest = tripStarts.min() { c.append(oldest.addingTimeInterval(config.tripWindow)) }
            for tr in tracks.values { if let b = tr.busySince, !tr.longFired { c.append(b.addingTimeInterval(config.longWorkSeconds)) } }
        }
        return c.filter { $0 > now }.min()
    }

    // MARK: Thread state (story.json: the day's thread id and step, and the date)

    private func load() {
        guard let data = stateStore.load(), let t = StoryState.decode(data) else { return }
        thread = t
    }

    private func persist() {
        guard let t = thread else { return }
        stateStore.save(StoryState.encode(day: t.day, id: t.id, step: t.step))
    }

    // MARK: Making a trip

    private func makeTrip(from: Place, to: Place, reason: Reason, now: Date) -> Trip {
        let day = dateKey(of: now, calendar: clock.calendar)
        if thread?.day != day {
            let previous = thread?.id
            var i = Int(hashOf(day) % UInt32(THREADS.count))
            if THREADS[i].id == previous { i = (i + 1) % THREADS.count }
            thread = (day, THREADS[i].id, 0)
        }
        var th = thread!
        let def = THREADS.first { $0.id == th.id } ?? THREADS[0]
        let evening = Int(hourNow()) >= 17
        var step: StepDef
        if th.step >= CLOSED_STEP {
            step = CODA[tripCount % CODA.count]
        } else if th.step == 0 {
            step = def.open
        } else if to == .home && evening && th.step >= 2 && calls.isEmpty {
            step = def.close
            th.step = CLOSED_STEP - 1
        } else {
            step = def.mid[(th.step - 1) % def.mid.count]
        }
        th.step = min(CLOSED_STEP, th.step + 1)
        thread = th
        persist()

        let seed = hashOf("\(day)|\(th.id)|\(th.step)|\(tripCount)")
        let month = clock.calendar.component(.month, from: now)
        let toArea = areaOf(to)?.area
        let slots = Slots(place: name(of: to), from: name(of: from), carry: def.carry, tod: todWord(), season: seasonWord(month),
                          weather: weatherWord(seed: seed, month: month), dog: "Blue", reason: pick(REASONS[reason]!, seed))
        // A planned beat for the road replaces the road line and the wayside; one for the arrival replaces the arrival line (the area's beat too).
        let roadBeat = beatSource?.takeBeat(cue: .road, at: now)
        let arriveBeat = beatSource?.takeBeat(cue: .arrive, at: now)
        let wayside = roadBeat == nil && seed % 3 == 0 ? Acts.wayside(seed: seed, night: night()) : nil
        let leave = reason == .ended ? expand(pick(GOODBYES, seed), slots) : expand(step.leave, slots)
        var road = roadBeat?.short ?? wayside.map { expand(pick($0.lines, seed >> 3), slots) } ?? expand(step.road, slots)
        var arrive = arriveBeat?.short ?? expand(step.arrive, slots)
        var fromArea = false
        // A camp with a read area: the arrival is one of its beats, and the road (when no one is met on it) sometimes its lore.
        if reason != .ended, let a = toArea {
            if arriveBeat == nil, let l = fitLine(a.beats.map(\.line), seed >> 7) { arrive = l; fromArea = true }
            if wayside == nil, roadBeat == nil, (seed >> 11) % 2 == 0, let l = fitLine(a.lore, seed >> 9) { road = l }
        }
        return Trip(id: tripCount, from: from, to: to, start: now, reason: reason, leave: leave, road: road, arrive: arrive, wayside: wayside?.act,
                    roadCast: roadBeat?.cast, arriveCast: arriveBeat?.cast, castSeconds: max(arriveBeat?.duration ?? 0, 90), leaveSeconds: config.leaveSeconds, roadSeconds: config.roadSeconds, areaLines: fromArea)
    }

    private func name(of p: Place) -> String {
        if case .camp(let t) = p { return areaOf(p)?.area.name ?? placeName(t) }
        return "home"
    }

    /// One of the lines, picked by the seed from those that wrap into two bubble lines at most; nil if none does.
    private func fitLine(_ lines: [String], _ seed: UInt32) -> String? {
        let fit = lines.filter { l in
            let w = textFit.lines(l)
            return w.count <= 2 && !(w.last?.hasSuffix("..") ?? true)
        }
        return fit.isEmpty ? nil : pick(fit, seed)
    }

    private func todWord() -> String {
        let h = Int(hourNow())
        return h < 5 || h >= 21 ? "tonight" : h < 11 ? "this mornin'" : h < 17 ? "this afternoon" : "this evenin'"
    }

    private func seasonWord(_ month: Int) -> String {
        (3...5).contains(month) ? "spring" : (6...8).contains(month) ? "summer" : (9...11).contains(month) ? "fall" : "winter"
    }

    /// Weather from what the sessions show (a storm, fog, wet ground), else a word for the season.
    private func weatherWord(seed: UInt32, month: Int) -> String {
        if shown.values.contains(where: { $0.event?.id == "storm" }) { return "stormy" }
        if shown.values.contains(where: { $0.event?.id == "fog" }) { return "foggy" }
        if shown.values.contains(where: { $0.wet }) { return "damp" }
        let words = [["frosty", "bitter", "gray"], ["damp", "clear", "breezy"], ["muggy", "hot", "clear"], ["crisp", "clear", "windy"]]
        let i = (3...5).contains(month) ? 1 : (6...8).contains(month) ? 2 : (9...11).contains(month) ? 3 : 0
        return words[i][Int(seed % 3)]
    }
}
