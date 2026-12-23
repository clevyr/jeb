// The Slack Whitelist window's view model: from the picks, the held names and where loading stands, what the window shows (two tabs, a
// status strip, the lists with their sections, notes, loaders and the "Search all of Slack" link, the 50 badges), and the edits a click or
// the Add ID field makes. Foundation only. The window renders a snapshot verbatim; an edit returns the new scope (or a message) and
// writes nothing. All copy lives here (the strings of the approved mocks), so the test can pin it.

import Foundation

struct SlackPickerRow: Equatable {
    let id: String
    let label: String
    let picked: Bool
    /// False for a pick whose name is neither held nor saved.
    let named: Bool
    /// A small grey word at the right of the row: "not a member", "not in your list", or "".
    var tag = ""
    /// False for a box that cannot be ticked because 50 are picked in its list.
    var enabled = true
}

/// One line of a tab's list.
enum SlackItem: Equatable {
    case head(String)
    case row(SlackPickerRow)
    case note(String)
    /// A loader row: the three-square loader, a line and a grey line under it.
    case load(String, String)
    /// A block of text with a bold first line (the strip's explanation), shown at the top of the list.
    case message(String, String)
    /// The "Search all of Slack" link.
    case link(String)
}

enum SlackTab: Equatable { case channels, people }

/// The status strip at the top of the panel.
struct SlackStrip: Equatable {
    enum Dot: Equatable { case green, amber, red, muted }
    enum Button: Equatable { case refresh(enabled: Bool), tryAgain, turnOn }
    var dot: Dot
    /// The three-square loader instead of the dot.
    var loader = false
    var title: String
    var detail = ""
    var button: Button?
    var noteTitle = ""
    var noteDetail = ""
}

struct SlackPickerSnapshot: Equatable {
    var tab: SlackTab
    var strip: SlackStrip
    /// The numbers in the tab labels: "12", "500+", "" for channels; "3 found" or "" for people.
    var channelsTotal: String
    var peopleFound: String
    var channelsBadge: String
    var peopleBadge: String
    var channelsFull: Bool
    var peopleFull: Bool
    var channelItems: [SlackItem]
    var peopleItems: [SlackItem]
    /// "12 of 40" / "12 channels" next to the Channels filter.
    var filterCount: String
    var peopleHint: String
    var peopleSearchEnabled: Bool
    var switchOn: Bool
    var switchEnabled: Bool
    var dms: Bool
    /// The "Load names" switch: the setting itself (names loading is on), whether or not anything is picked.
    var loadNames: Bool
    var footer: String
}

/// What the snapshot is made from.
struct SlackPickerInput {
    var scope: SlackScope
    var names: SlackNames
    var saved: [String: String] = [:]
    /// Every person ever saved, picked or not (unpicked ones included): shown at once as Results while Slack searches.
    var known: [String: String] = [:]
    /// "Load Slack names" is on.
    var on: Bool
    var tab: SlackTab = .channels
    var filter = ""
    var peopleQuery = ""
    var liveCount = 0
    var now: Date
}

struct SlackPickerError: Error, Equatable {
    let message: String
}

enum SlackPickerModel {
    static let notLoaded = "Name not loaded"
    static let footer = "Only picked names are saved. Other names stay in memory and reload each time."
    static let capNote = "50 is the most, unpick one first."
    static let nothingPickedNote = "Nothing picked: Jeb counts no Slack activity."

    // The consent panel (SlackConsent).
    static let consentTitle = "Load Slack names?"
    static let consentIntro = "Jeb reads your Slack channel list through Claude Code’s Slack connector, so the whitelist is ready when you open it."
    static let consentBullets = [
        "Loads when Jeb starts, when a Claude Code session starts, and when you open Slack Whitelist.",
        "Read only. Jeb never posts to Slack.",
        "Names are kept in memory and reload each time, so people who leave Slack drop off. Only the names you pick are saved.",
    ]
    static let consentOutro = "You’re asked once. Turn it off any time in Features › Slack › Load names, or in the whitelist window."
    static let consentButtons = (no: "Not now", yes: "Load names")

    // The strip.
    static let offTitle = "Loading names is off"
    static let offNote = ("Jeb isn’t reading Slack.", "Picks still work. Add a channel or person by ID below; saved names still show.")
    static let waitingTitle = "Waiting for Claude Code"
    static let waitingNote = ("Names load when a Claude Code session is open.", "Start Claude Code and this list fills in. Your picks still work, and you can add a channel or person by ID below.")
    static let askedTitle = "Asked Claude Code"
    static let askedNote = ("Waiting for Claude Code to pick this up.", "It checks between steps. When Claude Code is idle this can take up to 30 seconds.")
    static let authTitle = "Slack isn’t connected"
    static let authNote = ("Claude Code has no Slack connector.", "Connect Slack in claude.ai › Settings › Connectors, then press Try again.")
    static let hungTitle = "Slack didn’t answer"
    static let busyTitle = "Slack is busy, try again in a minute."
    static let unreadableTitle = "Couldn’t read Slack’s answer."
    static let stoppedTitle = "Stopped part way. Press Refresh to load the rest."

    // The lists.
    static let headPicked = "Picked"
    static let headYours = "Your channels"
    static let headOthers = "Other channels"
    static let tagNotMember = "not a member"
    static let tagNotInList = "not in your list"
    static let peopleHintIdle = "Searches all of Slack through Claude Code. Results usually take a few seconds."
    static let peopleHintShort = "Keep typing: search starts at 3 letters."
    static let loadAsking = ("Asking Claude Code…", "It picks this up between steps. If Claude Code is idle this can take up to 30 seconds.")
    static let linkShort = "Not here? Type 3 or more letters, then search all of Slack ›"
    static let nonePicked = "No one picked yet. Search above to find someone."
    static let switchCountOnly = "Count only picked"
    static let switchDMs = "Include their DMs"
    static let switchLoadNames = "Load names"

    // Tips: the "?" beside an option (and the tooltips on the Refresh button and the picked badge).
    static let tipLoadNames = "Jeb reads your Slack channel list through Claude Code so this window is ready when you open it. Read only. Names stay in memory; only your picks are saved."
    static let tipCountOnly = "On: Jeb counts only Slack activity in the channels and people you pick. Off: every Slack call counts."
    static let tipDMs = "Also counts direct and group messages from the people you pick (only their own messages)."
    static let tipAddID = "Add a channel (C…) or person (U…) by its Slack ID, for one that isn't in the lists."
    static let tipRefresh = "Load your channel list from Slack again."
    static let tipBadge = "Picked, out of 50."

    static func linkLabel(_ q: String) -> String { "Search all of Slack for “\(q)” ›" }
    static func loadSearching(_ q: String) -> (String, String) { ("Claude Code is searching Slack for “\(q)”…", "Read only. Results stay on this Mac.") }
    static func noneMatchYours(_ q: String) -> String { "None of your channels match “\(q)”." }
    static func noneMatchOthers(_ q: String) -> String { "No other channels match “\(q)”." }
    static func noneMatchPeople(_ q: String) -> String { "No one in Slack matches “\(q)”." }
    static func resultsFor(_ q: String) -> String { "Results for “\(q)”" }

    private static func plural(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }

    /// "just now", "3 min ago", "1 hour ago", "2 hours ago", "1 day ago".
    static func ago(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86_400 { return plural(s / 3600, "hour", "hours") + " ago" }
        return plural(s / 86_400, "day", "days") + " ago"
    }

    /// The strip for a status. `listAge` is how old the list is (nil: none), `count` the channels held, `more` the cut-short flag.
    static func strip(_ status: SlackStatus, count: Int, more: Bool, listAge: TimeInterval?) -> SlackStrip {
        let hasList = listAge != nil
        let agoText = listAge.map(ago) ?? ""
        switch status {
        case .off:
            return SlackStrip(dot: .muted, title: offTitle, button: .turnOn, noteTitle: offNote.0, noteDetail: offNote.1)
        case .waiting:
            let note = hasList ? ("", "") : waitingNote
            return SlackStrip(dot: .muted, title: waitingTitle, button: .refresh(enabled: false), noteTitle: note.0, noteDetail: note.1)
        case .asked:
            if hasList { return SlackStrip(dot: .amber, loader: true, title: "Refreshing.", detail: "List below is from \(agoText).", button: .refresh(enabled: false)) }
            return SlackStrip(dot: .amber, loader: true, title: askedTitle, button: .refresh(enabled: false), noteTitle: askedNote.0, noteDetail: askedNote.1)
        case .reading(let page, let soFar):
            if page >= 1 {
                return SlackStrip(dot: .amber, loader: true, title: "Reading page \(page)", detail: "· \(plural(soFar, "channel", "channels")) so far", button: .refresh(enabled: false))
            }
            return SlackStrip(dot: .amber, loader: true, title: "Loading channels…", detail: soFar > 0 ? "\(soFar) so far" : "", button: .refresh(enabled: false))
        case .failed(let e):
            switch e {
            case .auth: return SlackStrip(dot: .red, title: authTitle, button: .tryAgain, noteTitle: authNote.0, noteDetail: authNote.1)
            case .hung:
                return SlackStrip(dot: .red, title: hungTitle, button: .tryAgain, noteTitle: "No reply after 60 seconds.",
                                  noteDetail: hasList ? "The list below is from \(agoText). Your picks are safe." : "Your picks are safe.")
            case .busy: return SlackStrip(dot: .red, title: busyTitle, button: .tryAgain)
            case .unreadable: return SlackStrip(dot: .red, title: unreadableTitle, button: .tryAgain)
            }
        case .stopped:
            return SlackStrip(dot: .amber, title: stoppedTitle, button: .refresh(enabled: true))
        case .loaded:
            let total = more ? "\(count)+ channels" : plural(count, "channel", "channels")
            let updated = "· updated \(agoText)"
            if more {
                return SlackStrip(dot: .amber, title: total, detail: updated, button: .refresh(enabled: true),
                                  noteTitle: "Showing the first \(count) channels.", noteDetail: "Slack has more. Use Search all of Slack to find the rest.")
            }
            return SlackStrip(dot: .green, title: total, detail: updated, button: .refresh(enabled: true))
        }
    }

    /// What a search failure says in a list.
    static func searchError(_ e: SlackLoadError) -> String {
        switch e {
        case .auth: return authTitle + ". " + authNote.1.replacingOccurrences(of: "press Try again", with: "search again")
        case .hung: return hungTitle + ". Search again."
        case .busy: return busyTitle
        case .unreadable: return unreadableTitle
        }
    }

    static func snapshot(_ i: SlackPickerInput) -> SlackPickerSnapshot {
        let status = i.names.status(on: i.on, liveCount: i.liveCount)
        let listAge = i.names.loadedAt.map { i.now.timeIntervalSince($0) }
        let bar = strip(status, count: i.names.channelCount, more: i.names.more, listAge: listAge)
        let hasPicks = !i.scope.channels.isEmpty || !i.scope.people.isEmpty
        let chanFull = i.scope.channels.count >= SlackScope.maxItems, peopleFull = i.scope.people.count >= SlackScope.maxItems
        let f = i.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let pq = i.peopleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let message: [SlackItem] = bar.noteTitle.isEmpty ? [] : [.message(bar.noteTitle, bar.noteDetail)]

        let yoursTotal = i.names.list.names(of: .channel).count
        let yoursMatch = i.names.list.names(of: .channel).filter { matches($0.name, $0.id, f) }.count
        let channelsTotal = yoursTotal == 0 ? "" : (i.names.more ? "\(yoursTotal)+" : "\(yoursTotal)")
        var peopleFound = ""
        if let st = i.names.peopleSearch, st.q == normalizeSlackQuery(pq), st.phase == .done { peopleFound = "\(i.names.people.names(of: .person).count) found" }
        let hint = pq.count > 0 && pq.count < SlackLoadLimits.queryMin ? peopleHintShort : peopleHintIdle
        let full = (i.tab == .channels && chanFull) || (i.tab == .people && peopleFull)

        return SlackPickerSnapshot(
            tab: i.tab, strip: bar,
            channelsTotal: channelsTotal, peopleFound: peopleFound,
            channelsBadge: "\(i.scope.channels.count)/\(SlackScope.maxItems)", peopleBadge: "\(i.scope.people.count)/\(SlackScope.maxItems)",
            channelsFull: chanFull, peopleFull: peopleFull,
            channelItems: message + channelItems(i, f: f, full: chanFull),
            peopleItems: message + peopleItems(i, q: pq, full: peopleFull),
            filterCount: f.isEmpty ? plural(yoursTotal, "channel", "channels") : "\(yoursMatch) of \(yoursTotal)",
            peopleHint: hint, peopleSearchEnabled: i.on,
            switchOn: i.scope.isOn, switchEnabled: hasPicks || i.scope.isOn, dms: i.scope.dms, loadNames: i.on,
            footer: full ? capNote : (i.scope.isOn && !hasPicks ? nothingPickedNote : footer))
    }

    private static func matches(_ name: String?, _ id: String, _ q: String) -> Bool {
        if q.isEmpty { return true }
        return (name?.localizedCaseInsensitiveContains(q) ?? false) || id.localizedCaseInsensitiveContains(q)
    }

    private static func label(_ id: String, names: SlackNames, saved: [String: String]) -> (String, Bool) {
        if let n = names.name(for: id) ?? saved[id] { return (n, true) }
        return (notLoaded, false)
    }

    /// Unnamed first, then by label (case-insensitive), then ID: never depends on whether a row is picked, so a click does not move it.
    private static func sorted(_ rows: [SlackPickerRow]) -> [SlackPickerRow] {
        rows.sorted { a, b in
            if a.named != b.named { return !a.named }
            let order = a.label.caseInsensitiveCompare(b.label)
            if order != .orderedSame { return order == .orderedAscending }
            return a.id < b.id
        }
    }

    private static func row(_ id: String, _ i: SlackPickerInput, picks: Set<String>, full: Bool, tag: String = "") -> SlackPickerRow {
        let (text, named) = label(id, names: i.names, saved: i.saved.merging(i.known) { a, _ in a })
        let picked = picks.contains(id)
        return SlackPickerRow(id: id, label: text, picked: picked, named: named, tag: tag, enabled: picked || !full)
    }

    private static func channelItems(_ i: SlackPickerInput, f: String, full: Bool) -> [SlackItem] {
        let picks = Set(i.scope.channels)
        var items: [SlackItem] = []
        let listed = i.names.list.names(of: .channel)
        var pickedChannels: [SlackPickerRow] = []
        for id in i.scope.channels {
            let (text, named) = label(id, names: i.names, saved: i.saved)
            guard matches(named ? text : nil, id, f) else { continue }
            let gone = i.names.hasList && !i.names.list.contains(id) && !i.names.others.contains(id)
            pickedChannels.append(row(id, i, picks: picks, full: full, tag: gone ? tagNotInList : ""))
        }
        let pickedRows = sorted(pickedChannels)
        let rest = sorted(listed.filter { !picks.contains($0.id) && matches($0.name, $0.id, f) }.map { row($0.id, i, picks: picks, full: full) })
        if !pickedRows.isEmpty { items.append(.head(headPicked)); items += pickedRows.map(SlackItem.row) }
        if !rest.isEmpty { items.append(.head(headYours)); items += rest.map(SlackItem.row) }
        if pickedRows.isEmpty && rest.isEmpty && !f.isEmpty && i.on && !listed.isEmpty { items.append(.note(noneMatchYours(f))) }
        // "Search all of Slack" results, only for the text now in the box.
        let q = normalizeSlackQuery(f)
        var searched = false
        if i.on, let st = i.names.otherSearch, !q.isEmpty, st.q == q {
            switch st.phase {
            case .asking:
                searched = true
                items.append(.head(headOthers)); items.append(.load(loadAsking.0, loadAsking.1))
            case .searching:
                searched = true
                let l = loadSearching(q)
                items.append(.head(headOthers)); items.append(.load(l.0, l.1))
            case .done:
                searched = true
                let found = sorted(i.names.others.names(of: .channel).filter { !picks.contains($0.id) && matches($0.name, $0.id, q) }
                    .map { row($0.id, i, picks: picks, full: full, tag: tagNotMember) })
                items.append(.head(headOthers))
                items += found.isEmpty ? [.note(noneMatchOthers(q))] : found.map(SlackItem.row)
            case .failed(let e):
                items.append(.head(headOthers)); items.append(.note(searchError(e)))
            }
        }
        if i.on && !searched { items.append(.link(q.isEmpty ? linkShort : linkLabel(q))) }
        return items
    }

    /// The IDs of saved people whose name has every word of the search in it (case and accents ignored).
    private static func knownMatches(_ i: SlackPickerInput, q: String) -> Set<String> { knownMatches(known: i.known, q: q) }

    /// The same match over a plain ID-to-name map, for the auto-search policy (`slackAutoSearch`).
    static func knownMatches(known: [String: String], q: String) -> Set<String> {
        let words = q.split(separator: " ").map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        guard !words.isEmpty else { return [] }
        return Set(known.filter { id, name in
            (id.hasPrefix("U") || id.hasPrefix("W")) && words.allSatisfy { name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains($0) }
        }.keys)
    }

    private static func knownRows(_ i: SlackPickerInput, q: String, picks: Set<String>, full: Bool) -> [SlackItem] {
        sorted(knownMatches(i, q: q).filter { !picks.contains($0) }.map { row($0, i, picks: picks, full: full) }).map(SlackItem.row)
    }

    private static func peopleItems(_ i: SlackPickerInput, q pq: String, full: Bool) -> [SlackItem] {
        let picks = Set(i.scope.people)
        var items: [SlackItem] = []
        let q = normalizeSlackQuery(pq)
        if i.on, !q.isEmpty, i.names.peopleSearch?.q != q {
            // Saved people that match and were checked lately: shown as they are, Slack is asked only when the link is pressed.
            let rows = knownRows(i, q: q, picks: picks, full: full)
            if !knownMatches(i, q: q).isEmpty { items.append(.head("Results")); items += rows; items.append(.link(linkLabel(q))) }
        }
        if i.on, let st = i.names.peopleSearch, !q.isEmpty, st.q == q {
            switch st.phase {
            case .asking:
                items.append(.head("Results")); items += knownRows(i, q: q, picks: picks, full: full); items.append(.load(loadAsking.0, loadAsking.1))
            case .searching:
                let l = loadSearching(q)
                items.append(.head("Results")); items += knownRows(i, q: q, picks: picks, full: full); items.append(.load(l.0, l.1))
            case .done:
                // A picked person is listed under Picked only; unpicking puts them back here while the search text matches.
                let all = i.names.people.names(of: .person)
                let ids = Set(all.map { $0.id }).union(knownMatches(i, q: q))
                let found = sorted(ids.filter { !picks.contains($0) }.map { row($0, i, picks: picks, full: full) })
                items.append(.head(resultsFor(q)))
                items += all.isEmpty ? [.note(noneMatchPeople(q))] : found.map(SlackItem.row)
            case .failed(let e):
                items.append(.head(resultsFor(q))); items.append(.note(searchError(e))); items.append(.link(linkLabel(q)))
            }
        }
        let pickedRows = sorted(i.scope.people.map { row($0, i, picks: picks, full: full) })
        items.append(.head(headPicked))
        items += pickedRows.isEmpty ? [.note(nonePicked)] : pickedRows.map(SlackItem.row)
        return items
    }

    /// The menu's grey line under Features › Slack › "Whitelist…": how fresh the names are, or why they are not loaded.
    static func menuLine(on: Bool, names: SlackNames, liveCount: Int, now: Date) -> String {
        let age = names.loadedAt.map { now.timeIntervalSince($0) }
        let s = strip(names.status(on: on, liveCount: liveCount), count: names.channelCount, more: names.more, listAge: age)
        return s.detail.hasPrefix("·") ? s.title + " " + s.detail : s.title
    }

    /// What to hand World to save: the picks (ID and kind) and the held name of each picked ID that has one. Which rows leave or stay is
    /// World's job; a pick with no held name keeps whatever name World already saved for it. Nil when the picks were not read (`scope` nil:
    /// scope.json is missing or unreadable): an empty plan would mark every saved name as left.
    static func namesToSave(scope: SlackScope?, names: SlackNames) -> (picks: [(id: String, kind: String)], names: [String: String])? {
        guard let scope else { return nil }
        let picks = scope.channels.map { (id: $0, kind: "channel") } + scope.people.map { (id: $0, kind: "person") }
        var out: [String: String] = [:]
        for pick in picks { if let name = names.name(for: pick.id) { out[pick.id] = name } }
        return (picks, out)
    }

    // MARK: edits

    private static func hasPicks(_ s: SlackScope) -> Bool { !s.channels.isEmpty || !s.people.isEmpty }

    /// The edit's scope: sorted lists. The count-only switch stays as it was when the last pick goes: on with nothing picked counts no
    /// Slack activity, so unpicking never widens what Jeb counts.
    private static func settled(_ s: SlackScope) -> SlackScope {
        var out = s
        out.channels.sort()
        out.people.sort()
        return out
    }

    /// Picks the ID, or unpicks it if it is picked. A pick past 50 in its list is refused.
    static func toggle(_ scope: SlackScope, kind: SlackNameKind, id: String) -> Result<SlackScope, SlackPickerError> {
        var next = scope
        var list = kind == .channel ? scope.channels : scope.people
        if let at = list.firstIndex(of: id) {
            list.remove(at: at)
        } else {
            guard list.count < SlackScope.maxItems else { return .failure(SlackPickerError(message: capNote)) }
            list.append(id)
        }
        if kind == .channel { next.channels = list } else { next.people = list }
        return .success(settled(next))
    }

    /// Adds a typed ID: trimmed, capitals, C or G a channel, U or W a person. Anything else, a DM ID included, is refused.
    static func add(_ scope: SlackScope, raw: String) -> Result<SlackScope, SlackPickerError> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let kind: SlackNameKind
        if SlackScope.pickID(text, kind: .channel) != nil { kind = .channel }
        else if SlackScope.parseID(text, kind: .person) != nil { kind = .person }
        else { return .failure(SlackPickerError(message: "Not a channel (C…) or person (U…) ID")) }
        if scope.channels.contains(text) || scope.people.contains(text) { return .failure(SlackPickerError(message: "Already picked")) }
        return toggle(scope, kind: kind, id: text)
    }

    /// The count-only switch. Turning it on with nothing picked is refused; turning it off always works.
    static func setCountOnly(_ scope: SlackScope, _ on: Bool) -> Result<SlackScope, SlackPickerError> {
        if on && !hasPicks(scope) { return .failure(SlackPickerError(message: "Pick a channel or person first")) }
        var next = scope
        next.isOn = on
        return .success(settled(next))
    }

    static func setDMs(_ scope: SlackScope, _ on: Bool) -> SlackScope {
        var next = scope
        next.dms = on
        return settled(next)
    }
}
