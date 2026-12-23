// The Slack Whitelist's pure pieces (docs/design/connectors.md, 3.17 and 3.18). Foundation only.
//
// "Load Slack names" is a lasting setting: names come from the plugin's read-only lookups (the app never calls Slack) and are held in
// memory only, in `SlackNames`: the channel list from the latest list load, the people found by the latest People search and the
// channels found by the latest "Search all of Slack". Every load replaces what it fetched, so people who left Slack drop off. Only the
// names of picked IDs are saved, in world.db. This file holds the held names, the list-load and search state machines (asked, waiting for
// Claude Code, reading, done, an error, no answer after 60 s, stopped part way), when a list load is asked for, and the source protocol.

import Foundation

/// A name as the picker shows it: control, format and line or paragraph separator characters out (bidirectional controls are
/// format characters), trimmed, at most `nameMax` Unicode scalars (as the plugin and world.db count them), trimmed again. Empty or
/// ID-shaped (a capital letter and 8 to 14 capitals or digits: what the plugin refuses too): nil.
func cleanSlackName(_ raw: String) -> String? {
    let drop: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned]
    var scalars = String.UnicodeScalarView()
    scalars.append(contentsOf: raw.unicodeScalars.filter { !drop.contains($0.properties.generalCategory) })
    var cut = String.UnicodeScalarView()
    cut.append(contentsOf: String(scalars).trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.prefix(SlackLoadLimits.nameMax))
    let name = String(cut).trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty || isIDShapedSlackName(name) ? nil : name
}

private func isIDShapedSlackName(_ name: String) -> Bool {
    let u = Array(name.unicodeScalars)
    func cap(_ c: Unicode.Scalar) -> Bool { ("A"..."Z").contains(c) }
    return (9...15).contains(u.count) && cap(u[0]) && u.dropFirst().allSatisfy { cap($0) || ("0"..."9").contains($0) }
}

/// The limits on loading names.
enum SlackLoadLimits {
    static let heldMax = 1000
    static let nameMax = 80
    /// How long the People search box rests before the app asks the source to look it up.
    static let askDebounce: TimeInterval = 0.6
    /// Names older than this are loaded again when the window opens or a session starts.
    static let staleAfter: TimeInterval = 600
    /// A load or search with a live session and no sign of life for this long is judged lost.
    static let answerWait: TimeInterval = 60
    /// How many answered searches are kept for reuse (the oldest goes first).
    static let searchReuseMax = 40
    /// Shortest search text, and longest (in UTF-16 units, what the plugin's check counts).
    static let queryMin = 3
    static let queryMax = 64
    /// A saved name checked against Slack more recently than this needs no new People search; at this age or older it does.
    static let nameFresh: TimeInterval = 7 * 86_400
}

/// Whether the People box should ask Slack on its own for `q` (already normalized): no saved person matches, or one of the matches was last checked a
/// week ago or more, or has no check on record. When every match is fresh the saved people are shown and "Search all of Slack" stays a link.
func slackAutoSearch(q: String, known: [String: String], checked: [String: Date], now: Date) -> Bool {
    let matches = SlackPickerModel.knownMatches(known: known, q: q)
    guard !matches.isEmpty else { return true }
    return matches.contains { id in
        guard let at = checked[id] else { return true }
        return now.timeIntervalSince(at) >= SlackLoadLimits.nameFresh
    }
}

/// Trim; under three characters becomes ""; cut to `queryMax` UTF-16 units without splitting a character's scalars (and trimmed again).
func normalizeSlackQuery(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= SlackLoadLimits.queryMin else { return "" }
    var out = String.UnicodeScalarView(), units = 0
    for sc in trimmed.unicodeScalars {
        let n = String(sc).utf16.count
        if units + n > SlackLoadLimits.queryMax { break }
        out.append(sc)
        units += n
    }
    let cut = String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    return cut.count >= SlackLoadLimits.queryMin ? cut : ""
}

/// A channel or a person, as the picker lists them.
enum SlackNameKind: Equatable { case channel, person }

/// A name Jeb has seen for a Slack ID. `kind` follows from the ID's first letter.
struct SlackName: Equatable {
    let id: String
    let name: String
    let kind: SlackNameKind
}

/// An ID and a raw name, not yet cleaned or checked.
struct SlackEntry: Equatable {
    let id: String
    let name: String
}

/// Why a load or search failed, as the plugin reports it (an enum only, never Slack's own text) or as the app judges it.
enum SlackLoadError: String, Equatable { case auth, hung, busy, unreadable }

/// Which Slack search a text is for: people (`search_users`) or channels (`search_channels`).
enum SlackSearchKind: String, Equatable { case users, channels }

/// The list load's progress as the plugin's sealed record says it.
struct SlackListUpdate: Equatable {
    enum Phase: Equatable { case reading, done, error }
    var lr: Int
    var phase: Phase
    var page = 0
    /// The plugin's list was cut short (its page cap or the size cap): the count is a floor.
    var more = false
    var channels: [SlackEntry] = []
    var err: SlackLoadError?
}

/// The latest search's progress.
struct SlackSearchUpdate: Equatable {
    enum Phase: Equatable { case searching, done, error }
    var seq: Int
    var kind: SlackSearchKind
    var phase: Phase
    var found: [SlackEntry] = []
    var err: SlackLoadError?
}

/// What one opened sealed record says: the list load and/or the search it answers (each only when it is the one the app is waiting for).
struct SlackLoadUpdate: Equatable {
    var token: String
    var list: SlackListUpdate?
    var search: SlackSearchUpdate?
}

/// The names held in memory. Never written to disk.
struct SlackHeldNames: Equatable {
    private var byID: [String: SlackName] = [:]

    var isEmpty: Bool { byID.isEmpty }
    var count: Int { byID.count }

    func names(of kind: SlackNameKind) -> [SlackName] { byID.values.filter { $0.kind == kind } }
    func name(for id: String) -> String? { byID[id]?.name }
    func contains(_ id: String) -> Bool { byID[id] != nil }

    /// The kind an ID's shape says: C or G a channel, U or W a person; a DM (D) or anything else is nil.
    static func kind(ofID id: String) -> SlackNameKind? {
        guard let first = id.first else { return nil }
        switch first {
        case "C", "G": return SlackScope.parseID(id, kind: .channel) == id ? .channel : nil
        case "U", "W": return SlackScope.parseID(id, kind: .person) == id ? .person : nil
        default: return nil
        }
    }

    /// Merges entries; the last write for an ID wins. A bad ID or a name empty after cleaning is dropped, and an ID new past
    /// `heldMax` is ignored. True when anything held changed.
    @discardableResult
    mutating func merge(_ entries: [SlackEntry]) -> Bool {
        var changed = false
        for entry in entries {
            guard let kind = SlackHeldNames.kind(ofID: entry.id), let name = cleanSlackName(entry.name) else { continue }
            if byID[entry.id] == nil && byID.count >= SlackLoadLimits.heldMax { continue }
            let next = SlackName(id: entry.id, name: name, kind: kind)
            if byID[entry.id] != next { byID[entry.id] = next; changed = true }
        }
        return changed
    }

    /// Holds exactly `entries` (what a load fetched): whatever was held before and is not in them is dropped.
    mutating func replace(with entries: [SlackEntry]) {
        byID = [:]
        merge(entries)
    }

    mutating func forget() { byID = [:] }
}

/// The banner body for names found, or nil when there are none (the notifier's "Slack names are ready" sample banner; loading names is now a
/// lasting setting, so the app no longer raises it by itself).
func slackReadyBody(channels: Int, people: Int) -> String? {
    var parts: [String] = []
    if channels > 0 { parts.append(channels == 1 ? "1 channel" : "\(channels) channels") }
    if people > 0 { parts.append(people == 1 ? "1 person" : "\(people) people") }
    guard !parts.isEmpty else { return nil }
    return "Found " + parts.joined(separator: " and ") + ". Open the Slack Whitelist to pick."
}

// MARK: Requests

/// Why a list load might be asked for.
enum SlackListReason: Equatable { case appStart, sessionStart, windowOpen, refresh, tryAgain }

/// The one rule for asking: nothing while a load is under way (asked or reading); Refresh and Try again always ask otherwise; the
/// automatic reasons (app start, a session starting, the window opening) ask only when no load is waiting for an answer and the names are
/// missing or more than ten minutes old. With no Claude Code session open the request is still made: it waits, and the first session's
/// read serves it.
func slackShouldRequestList(reason: SlackListReason, waiting: Bool, busy: Bool, namesLoadedAt: Date?, now: Date) -> Bool {
    if busy { return false }
    switch reason {
    case .refresh, .tryAgain: return true
    case .appStart, .sessionStart, .windowOpen:
        if waiting { return false }
        guard let at = namesLoadedAt else { return true }
        return now.timeIntervalSince(at) > SlackLoadLimits.staleAfter
    }
}

// MARK: State

/// The list load, as far as the app can tell.
enum SlackListLoad: Equatable {
    case idle
    /// Asked, no record yet. `since` restarts while no session is live, so the 60 s counts only from when one could answer.
    case asked(since: Date)
    case reading(page: Int, soFar: Int, moved: Date)
    case failed(SlackLoadError)
    /// The session that was reading went away before the load finished.
    case stopped
}

/// One search (People or "Search all of Slack"): its text as sent, its number and where it stands.
struct SlackSearchState: Equatable {
    enum Phase: Equatable {
        case asking(since: Date), searching(since: Date), done, failed(SlackLoadError)
    }
    var q: String
    var seq: Int
    var phase: Phase

    var isPending: Bool {
        switch phase { case .asking, .searching: return true; default: return false }
    }
}

/// A search answer kept for reuse.
struct SlackAnswered: Equatable {
    var found: [SlackEntry]
    var seq: Int
    var at: Date
}

/// What applying an update finished, for the caller to acknowledge and save.
struct SlackApplied: Equatable {
    var listFinished = false
    var listDone = false
    var searchFinished = false
    /// The kind of the search that finished with an answer (not an error), for the caller to stamp its names as checked.
    var searchAnswered: SlackSearchKind?
}

/// The overall state the status strip reports.
enum SlackStatus: Equatable {
    case off, waiting, asked, reading(page: Int, soFar: Int), failed(SlackLoadError), stopped, loaded
}

/// The names Jeb holds in memory and where the loads stand. Everything is forgotten when loading is turned off.
struct SlackNames: Equatable {
    private(set) var list = SlackHeldNames()
    private(set) var people = SlackHeldNames()
    private(set) var others = SlackHeldNames()
    /// The list was cut short: the channel count is a floor ("500+").
    private(set) var more = false
    /// When the last list load finished; nil: no complete list yet.
    private(set) var loadedAt: Date?
    private(set) var load: SlackListLoad = .idle
    private(set) var loadToken: String?
    private(set) var peopleSearch: SlackSearchState?
    private(set) var otherSearch: SlackSearchState?
    /// Answered searches by kind and normalized text, reused until a Refresh or turning loading off forgets them.
    private(set) var answered: [String: SlackAnswered] = [:]

    var channelCount: Int { list.names(of: .channel).count }
    var hasList: Bool { loadedAt != nil }

    /// A list load is under way: asked and waiting for Claude Code to pick it up, or being read.
    var isBusy: Bool {
        switch load { case .asked, .reading: return true; default: return false }
    }

    /// Something is outstanding that the one-second clock should keep an eye on: a load asked, being read or stopped part way (another
    /// session may take it over), or a search out.
    var wantsPolling: Bool { isBusy || load == .stopped || searchPending }

    var searchPending: Bool { (peopleSearch?.isPending ?? false) || (otherSearch?.isPending ?? false) }

    /// The held name of an ID, from any of the three sets.
    func name(for id: String) -> String? { list.name(for: id) ?? people.name(for: id) ?? others.name(for: id) }

    /// A list load was asked for (the source made a new request). A refresh also forgets the answered searches.
    mutating func requested(now: Date) {
        load = .asked(since: now)
        loadToken = nil
        answered = [:]
    }

    private static func answeredKey(_ kind: SlackSearchKind, _ q: String) -> String { kind.rawValue + "|" + q }

    /// Shows an answered search again without asking Slack: true when the same kind and text was answered before.
    mutating func reuseSearch(kind: SlackSearchKind, q: String, now: Date) -> Bool {
        guard let hit = answered[SlackNames.answeredKey(kind, q)] else { return false }
        let state = SlackSearchState(q: q, seq: hit.seq, phase: .done)
        switch kind {
        case .users: peopleSearch = state; people.replace(with: hit.found)
        case .channels: otherSearch = state; others.replace(with: hit.found)
        }
        return true
    }

    private mutating func remember(_ kind: SlackSearchKind, _ st: SlackSearchState, _ found: [SlackEntry], now: Date) {
        if answered.count >= SlackLoadLimits.searchReuseMax, let oldest = answered.min(by: { $0.value.at < $1.value.at })?.key { answered[oldest] = nil }
        answered[SlackNames.answeredKey(kind, st.q)] = SlackAnswered(found: found, seq: st.seq, at: now)
    }

    /// A search was sent: it replaces the earlier one of its kind, and drops an unanswered one of the other kind (the plugin takes one at a time).
    mutating func beginSearch(kind: SlackSearchKind, q: String, seq: Int, now: Date) {
        let state = SlackSearchState(q: q, seq: seq, phase: .asking(since: now))
        switch kind {
        case .users:
            peopleSearch = state
            people.forget()
            if otherSearch?.isPending == true { otherSearch = nil }
        case .channels:
            otherSearch = state
            others.forget()
            if peopleSearch?.isPending == true { peopleSearch = nil }
        }
    }

    /// Applies an opened record. A progressive list shows only while there is no complete one yet: a refresh keeps the old list until it is done.
    mutating func apply(_ update: SlackLoadUpdate, now: Date) -> SlackApplied {
        var out = SlackApplied()
        if let l = update.list {
            switch l.phase {
            case .reading:
                load = .reading(page: l.page, soFar: l.channels.count, moved: now)
                loadToken = update.token
                if loadedAt == nil { list.replace(with: l.channels); more = l.more }
            case .done:
                list.replace(with: l.channels)
                more = l.more
                loadedAt = now
                load = .idle
                loadToken = nil
                out.listFinished = true
                out.listDone = true
            case .error:
                load = .failed(l.err ?? .unreadable)
                loadToken = nil
                out.listFinished = true
            }
        }
        if let s = update.search {
            switch s.kind {
            case .users:
                if var st = peopleSearch, st.seq == s.seq { out.searchFinished = SlackNames.step(&st, s, into: &people, now: now); peopleSearch = st; if st.phase == .done { remember(.users, st, s.found, now: now); out.searchAnswered = .users } }
            case .channels:
                if var st = otherSearch, st.seq == s.seq { out.searchFinished = SlackNames.step(&st, s, into: &others, now: now); otherSearch = st; if st.phase == .done { remember(.channels, st, s.found, now: now); out.searchAnswered = .channels } }
            }
        }
        return out
    }

    private static func step(_ st: inout SlackSearchState, _ s: SlackSearchUpdate, into held: inout SlackHeldNames, now: Date) -> Bool {
        switch s.phase {
        case .searching:
            st.phase = .searching(since: now)
            return false
        case .done:
            held.replace(with: s.found)
            st.phase = .done
            return true
        case .error:
            st.phase = .failed(s.err ?? .unreadable)
            return true
        }
    }

    /// One look at the clock. While no session is live an asked load or search waits (its 60 s start over); with one, 60 s of nothing is "no
    /// answer"; a load that was being read by a session that is gone is stopped part way.
    mutating func tend(now: Date, live: Set<String>) {
        switch load {
        case .asked(let since):
            if live.isEmpty { load = .asked(since: now) }
            else if now.timeIntervalSince(since) >= SlackLoadLimits.answerWait { load = .failed(.hung) }
        case .reading(_, _, let moved):
            if let token = loadToken, !live.contains(token) { load = .stopped }
            else if now.timeIntervalSince(moved) >= SlackLoadLimits.answerWait { load = .failed(.hung) }
        default: break
        }
        peopleSearch = tended(peopleSearch, now: now, live: live)
        otherSearch = tended(otherSearch, now: now, live: live)
    }

    private func tended(_ search: SlackSearchState?, now: Date, live: Set<String>) -> SlackSearchState? {
        guard var st = search else { return nil }
        switch st.phase {
        case .asking(let since), .searching(let since):
            if live.isEmpty { st.phase = .asking(since: now) }
            else if now.timeIntervalSince(since) >= SlackLoadLimits.answerWait { st.phase = .failed(.hung) }
        default: break
        }
        return st
    }

    func status(on: Bool, liveCount: Int) -> SlackStatus {
        guard on else { return .off }
        switch load {
        case .asked: return liveCount == 0 ? .waiting : .asked
        case .reading(let page, let soFar, _): return .reading(page: page, soFar: soFar)
        case .failed(let e): return .failed(e)
        case .stopped: return .stopped
        case .idle: return hasList ? .loaded : (liveCount == 0 ? .waiting : .asked)
        }
    }

    mutating func forget() { self = SlackNames() }
}

// MARK: Source

/// Where names come from: `SlackStoreNames` (SlackHarvest.swift) in the app, `SampleSlackNames` in a dev build, `NoSlackNames` in tests.
protocol SlackNameSource: AnyObject {
    /// Loading is on (a key is held and the signal is out).
    var isOn: Bool { get }
    /// A list load is waiting for its answer (the app has not yet acknowledged a done or error record).
    var isWaiting: Bool { get }
    /// The owner turned "Load Slack names" on: the setting is written, then loading starts.
    func turnOn(now: Date)
    /// The owner turned it off: the signal goes first, then the key; the setting is written false.
    func turnOff()
    /// The setting was already on at launch: loading starts.
    func start(now: Date)
    /// Loading ends (turned off, or the app is quitting): the signal goes and the key is dropped; the setting is left as it is.
    func stop()
    /// The lease is renewed when less than ten minutes of it remain.
    func renew(now: Date)
    /// Asks for a list load when `slackShouldRequestList` says so. True when a new request went out.
    @discardableResult
    func requestList(_ reason: SlackListReason, namesLoadedAt: Date?, busy: Bool, now: Date) -> Bool
    /// The search text (already debounced); nil when it normalizes to nothing. Otherwise the search's number.
    func search(kind: SlackSearchKind, q: String, now: Date) -> Int?
    /// The app has what it needs from the answered list load and/or search: the signal for it is cleared.
    func ack(list: Bool, search: Bool)
    /// The picker window opened or closed.
    func setWindow(open: Bool)
    /// What the plugin's sealed records say now (each changed record opened once).
    func poll(now: Date) -> [SlackLoadUpdate]
}

extension SlackNameSource {
    func ack() { ack(list: true, search: true) }
}

final class NoSlackNames: SlackNameSource {
    var isOn: Bool { false }
    var isWaiting: Bool { false }
    func turnOn(now: Date) {}
    func turnOff() {}
    func start(now: Date) {}
    func stop() {}
    func renew(now: Date) {}
    func requestList(_ reason: SlackListReason, namesLoadedAt: Date?, busy: Bool, now: Date) -> Bool { false }
    func search(kind: SlackSearchKind, q: String, now: Date) -> Int? { nil }
    func ack(list: Bool, search: Bool) {}
    func setWindow(open: Bool) {}
    func poll(now: Date) -> [SlackLoadUpdate] { [] }
}
