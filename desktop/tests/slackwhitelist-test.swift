// Checks the Slack Whitelist's domain, sample source and view model (desktop/src/SlackWhitelist.swift, SlackSample.swift,
// SlackPickerModel.swift): the held names and their merge and replace rules, the list-load and search state machines, the request rule,
// the snapshot the window draws (tabs, counts, badges, sections, strip) and its exact copy. Compiled with those and Scope.swift by
// run-slackwhitelist-test.sh. Names and IDs are made up.

import Foundation

var failures = 0
func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got), want \(want)") ; failures += 1 }
}

/// For a list of mixed values: compared by what they print.
func checkM(_ name: String, _ got: [Any], _ want: [Any]) {
    if "\(got)" == "\(want)" { print("ok    \(name)") } else { print("FAIL  \(name): got \(got), want \(want)") ; failures += 1 }
}

let t0 = Date(timeIntervalSince1970: 1_000_000)
func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
func entries(_ pairs: [(String, String)]) -> [SlackEntry] { pairs.map { SlackEntry(id: $0.0, name: $0.1) } }
let chans = entries([("C0EXAMPLE01", "general-example"), ("C0EXAMPLE02", "Alpha-example"), ("C0EXAMPLE03", "help-desk-example")])
let live: Set<String> = ["tok"]

func listUpdate(_ phase: SlackListUpdate.Phase, lr: Int = 1, page: Int = 1, more: Bool = false, _ e: [SlackEntry] = chans, err: SlackLoadError? = nil, token: String = "tok") -> SlackLoadUpdate {
    SlackLoadUpdate(token: token, list: SlackListUpdate(lr: lr, phase: phase, page: page, more: more, channels: e, err: err), search: nil)
}
func searchUpdate(_ kind: SlackSearchKind, seq: Int, _ phase: SlackSearchUpdate.Phase, _ e: [SlackEntry] = [], err: SlackLoadError? = nil) -> SlackLoadUpdate {
    SlackLoadUpdate(token: "tok", list: nil, search: SlackSearchUpdate(seq: seq, kind: kind, phase: phase, found: e, err: err))
}
/// Names with a finished list load.
func loadedNames(more: Bool = false, _ e: [SlackEntry] = chans, at when: Date = t0) -> SlackNames {
    var n = SlackNames()
    n.requested(now: when)
    _ = n.apply(listUpdate(.done, more: more, e), now: when)
    return n
}

// W1 the list-load phase machine
do {
    var n = SlackNames()
    check("W1 off", n.status(on: false, liveCount: 1), .off)
    check("W1 nothing yet, no session: waiting", n.status(on: true, liveCount: 0), .waiting)
    n.requested(now: t0)
    check("W1 asked, no session: waiting for Claude Code", n.status(on: true, liveCount: 0), .waiting)
    check("W1 asked, a live session: asked", n.status(on: true, liveCount: 1), .asked)
    check("W1 busy while asked", n.isBusy, true)
    n.tend(now: at(500), live: [])
    check("W1 no session: the 60 s restart, never hung", n.status(on: true, liveCount: 0), .waiting)
    n.tend(now: at(530), live: live)
    check("W1 a session with 30 s on the clock: still asked", n.status(on: true, liveCount: 1), .asked)
    n.tend(now: at(560), live: live)
    check("W1 no answer at 60 s", n.status(on: true, liveCount: 1), .failed(.hung))
    check("W1 not busy once failed", n.isBusy, false)
    n.requested(now: at(600))
    let r = n.apply(listUpdate(.reading, page: 2, chans), now: at(601))
    check("W1 reading page 2", n.status(on: true, liveCount: 1), .reading(page: 2, soFar: 3))
    check("W1 reading finishes nothing", r, SlackApplied())
    n.tend(now: at(650), live: live)
    check("W1 reading, 49 s of quiet: still reading", n.status(on: true, liveCount: 1), .reading(page: 2, soFar: 3))
    n.tend(now: at(661), live: live)
    check("W1 reading, 60 s of quiet: no answer", n.status(on: true, liveCount: 1), .failed(.hung))
    n.requested(now: at(700))
    _ = n.apply(listUpdate(.reading, page: 1, chans), now: at(701))
    n.tend(now: at(702), live: ["other"])
    check("W1 stopped part way: the reading session is gone", n.status(on: true, liveCount: 1), .stopped)
    check("W1 stopped is not busy (Refresh works)", n.isBusy, false)
    n.requested(now: at(710))
    let d = n.apply(listUpdate(.done, page: 3, more: false, chans), now: at(712))
    check("W1 done finishes the list", d, SlackApplied(listFinished: true, listDone: true, searchFinished: false))
    check("W1 loaded", n.status(on: true, liveCount: 1), .loaded)
    check("W1 loadedAt", n.loadedAt, at(712))
    var p = loadedNames(more: true)
    checkM("W1 partial: still loaded, more set", [p.status(on: true, liveCount: 1) == .loaded, p.more], [true, true])
    p.requested(now: at(5))
    let e = p.apply(listUpdate(.error, [], err: .busy), now: at(6))
    check("W1 each error: busy", p.status(on: true, liveCount: 1), .failed(.busy))
    check("W1 an error finishes the load, not done", e, SlackApplied(listFinished: true, listDone: false, searchFinished: false))
    for err in [SlackLoadError.auth, .unreadable] {
        p.requested(now: at(7))
        _ = p.apply(listUpdate(.error, [], err: err), now: at(8))
        check("W1 each error: \(err.rawValue)", p.status(on: true, liveCount: 1), .failed(err))
    }
    p.requested(now: at(9))
    _ = p.apply(listUpdate(.error, []), now: at(9))
    check("W1 an error record with no kind reads as unreadable", p.status(on: true, liveCount: 1), .failed(.unreadable))
    check("W1 the old list is kept through errors", p.channelCount, 3)
}

// W1b a refresh keeps the old list until it is done
do {
    var n = loadedNames(at: t0)
    n.requested(now: at(100))
    _ = n.apply(listUpdate(.reading, page: 1, entries([("C0EXAMPLE09", "brand-new-example")])), now: at(101))
    check("W1b refreshing: the old list stays", n.list.names(of: .channel).map { $0.id }.sorted(), ["C0EXAMPLE01", "C0EXAMPLE02", "C0EXAMPLE03"])
    check("W1b refreshing: the count so far is the new load's", n.status(on: true, liveCount: 1), .reading(page: 1, soFar: 1))
    _ = n.apply(listUpdate(.done, page: 2, entries([("C0EXAMPLE01", "renamed-example"), ("C0EXAMPLE09", "brand-new-example")])), now: at(102))
    check("W1b done: the list is replaced, a departed channel drops", n.list.names(of: .channel).map { $0.id }.sorted(), ["C0EXAMPLE01", "C0EXAMPLE09"])
    check("W1b a rename shows", n.name(for: "C0EXAMPLE01"), "renamed-example")
    var first = SlackNames()
    first.requested(now: t0)
    _ = first.apply(listUpdate(.reading, page: 1, chans), now: at(1))
    check("W1b a first load shows its names as they come", first.channelCount, 3)
}

// W2 merge, replace and caps
do {
    var h = SlackHeldNames()
    let changed = h.merge(entries([
        ("C0EXAMPLE01", "  general\u{202E}-example "), ("G0EXAMPLE02", "private-example"), ("D0EXAMPLE03", "dm"),
        ("U0EXAMPLE01", "Sample Person One"), ("W0EXAMPLE02", "Sample Person Two"), ("X0EXAMPLE01", "odd"),
        ("C0EXAMPLE09", "\u{200B}\u{7}  "), ("c0example01", "lower"),
    ]))
    check("W2 changed", changed, true)
    check("W2 channels", h.names(of: .channel).map { $0.id }.sorted(), ["C0EXAMPLE01", "G0EXAMPLE02"])
    check("W2 people", h.names(of: .person).map { $0.id }.sorted(), ["U0EXAMPLE01", "W0EXAMPLE02"])
    check("W2 cleaned", h.name(for: "C0EXAMPLE01"), "general-example")
    check("W2 DM dropped", h.name(for: "D0EXAMPLE03"), nil)
    check("W2 empty-after-clean dropped", h.name(for: "C0EXAMPLE09"), nil)
    check("W2 last write wins", { h.merge(entries([("C0EXAMPLE01", "first"), ("C0EXAMPLE01", "second")])); return h.name(for: "C0EXAMPLE01") }(), Optional("second"))
    check("W2 same value is no change", h.merge(entries([("C0EXAMPLE01", "second")])), false)
    check("W2 long name cut", { h.merge(entries([("C0EXAMPLE01", String(repeating: "a", count: 200))])); return h.name(for: "C0EXAMPLE01")?.count }(), Optional(80))
    h.replace(with: entries([("C0EXAMPLE05", "kept"), ("U0EXAMPLE05", "person-kept")]))
    check("W2 replace drops departed channels and people", [h.names(of: .channel).map { $0.id }, h.names(of: .person).map { $0.id }], [["C0EXAMPLE05"], ["U0EXAMPLE05"]])
    var big = SlackHeldNames()
    let ids = (0..<1100).map { "C" + String(format: "%09d", $0) }
    big.merge(ids.map { SlackEntry(id: $0, name: "n") })
    check("W2 cap", big.count, 1000)
    check("W2 id past cap ignored", big.name(for: ids[1050]), nil)
    big.merge([SlackEntry(id: ids[5], name: "renamed")])
    check("W2 known id updates at cap", big.name(for: ids[5]), "renamed")
    big.forget()
    check("W2 forget", big.isEmpty, true)
    // a people search's results are replaced by the next one
    var n = SlackNames()
    n.beginSearch(kind: .users, q: "sam", seq: 5, now: t0)
    _ = n.apply(searchUpdate(.users, seq: 5, .done, entries([("U0EXAMPLE01", "Sam Lee"), ("U0EXAMPLE02", "Samira")])), now: at(1))
    n.beginSearch(kind: .users, q: "alex", seq: 6, now: at(2))
    _ = n.apply(searchUpdate(.users, seq: 6, .done, entries([("U0EXAMPLE03", "Alex Rivera")])), now: at(3))
    check("W2 people results replace, a departed person drops", n.people.names(of: .person).map { $0.id }, ["U0EXAMPLE03"])
}

// W2c an answered search is reused for the same kind and text, without asking Slack again, until a refresh
do {
    var n = SlackNames()
    check("W2c nothing answered: no reuse", n.reuseSearch(kind: .users, q: "gabe", now: t0), false)
    n.beginSearch(kind: .users, q: "gabe", seq: 5, now: t0)
    check("W2c pending: no reuse", n.reuseSearch(kind: .users, q: "gabe", now: at(1)), false)
    _ = n.apply(searchUpdate(.users, seq: 5, .done, entries([("U0EXAMPLE01", "Gabe Example")])), now: at(2))
    n.beginSearch(kind: .users, q: "sam", seq: 6, now: at(3))
    _ = n.apply(searchUpdate(.users, seq: 6, .done, entries([("U0EXAMPLE02", "Sam Lee")])), now: at(4))
    check("W2c same text within 10 min: reused", n.reuseSearch(kind: .users, q: "gabe", now: at(300)), true)
    check("W2c reused: done, its results held again", [n.peopleSearch?.q == "gabe", n.peopleSearch?.phase == .done, n.people.name(for: "U0EXAMPLE01") == "Gabe Example"], [true, true, true])
    check("W2c other kind: no reuse", n.reuseSearch(kind: .channels, q: "gabe", now: at(300)), false)
    check("W2c no time limit: still reused an hour later", n.reuseSearch(kind: .users, q: "gabe", now: at(3600)), true)
    n.beginSearch(kind: .users, q: "mori", seq: 7, now: at(10))
    _ = n.apply(searchUpdate(.users, seq: 7, .error, err: .busy), now: at(11))
    check("W2c an error is not reused", n.reuseSearch(kind: .users, q: "mori", now: at(12)), false)
    n.requested(now: at(20))
    check("W2c a refresh forgets the answers", n.reuseSearch(kind: .users, q: "sam", now: at(21)), false)
}

// W2b searches: by seq, one at a time, kinds apart
do {
    var n = SlackNames()
    n.beginSearch(kind: .users, q: "sam", seq: 5, now: t0)
    check("W2b asking", n.peopleSearch?.phase, .asking(since: t0))
    check("W2b an older seq is dropped", n.apply(searchUpdate(.users, seq: 4, .done, entries([("U0EXAMPLE01", "Old Result")])), now: at(1)), SlackApplied())
    check("W2b nothing held from it", n.people.isEmpty, true)
    _ = n.apply(searchUpdate(.users, seq: 5, .searching), now: at(1))
    check("W2b searching", n.peopleSearch?.phase, .searching(since: at(1)))
    let done = n.apply(searchUpdate(.users, seq: 5, .done, entries([("U0EXAMPLE01", "Sam Lee")])), now: at(2))
    check("W2b done finishes the search", [done.searchFinished, n.peopleSearch?.phase == .done], [true, true])
    n.beginSearch(kind: .channels, q: "design", seq: 7, now: at(3))
    check("W2b the other kind keeps its own results", [n.peopleSearch?.q, n.otherSearch?.q], ["sam", "design"])
    n.beginSearch(kind: .users, q: "mor", seq: 8, now: at(4))
    check("W2b a new people search drops an unanswered channel search", n.otherSearch == nil, true)
    _ = n.apply(searchUpdate(.users, seq: 8, .error, err: .auth), now: at(5))
    check("W2b an error", n.peopleSearch?.phase, .failed(.auth))
    n.beginSearch(kind: .users, q: "mori", seq: 9, now: at(10))
    n.tend(now: at(80), live: [])
    check("W2b no session: the search waits, its 60 s restart", n.peopleSearch?.phase, .asking(since: at(80)))
    n.tend(now: at(139), live: live)
    check("W2b 59 s with a session: still asking", n.peopleSearch?.phase, .asking(since: at(80)))
    n.tend(now: at(140), live: live)
    check("W2b 60 s with a session: no answer", n.peopleSearch?.phase, .failed(.hung))
    check("W2b forget empties everything", { var m = loadedNames(); m.forget(); return m == SlackNames() }(), true)
}

// request rule
do {
    func ask(_ r: SlackListReason, waiting: Bool = false, busy: Bool = false, loaded: TimeInterval? = nil) -> Bool {
        slackShouldRequestList(reason: r, waiting: waiting, busy: busy, namesLoadedAt: loaded.map { t0.addingTimeInterval(-$0) }, now: t0)
    }
    check("W2c app start, no names: ask", ask(.appStart), true)
    check("W2c session start, no names: ask", ask(.sessionStart), true)
    check("W2c a load is waiting: the automatic reasons do nothing", [ask(.appStart, waiting: true), ask(.sessionStart, waiting: true), ask(.windowOpen, waiting: true)], [false, false, false])
    check("W2c window open, names 599 s old: nothing", ask(.windowOpen, loaded: 599), false)
    check("W2c window open, names 601 s old: ask", ask(.windowOpen, loaded: 601), true)
    check("W2c session start, fresh names: nothing", ask(.sessionStart, loaded: 30), false)
    check("W2c refresh always asks, fresh names or not", [ask(.refresh, loaded: 5), ask(.tryAgain, loaded: 5)], [true, true])
    check("W2c refresh asks when stopped part way (a load waiting, none under way)", ask(.refresh, waiting: true), true)
    check("W2c nothing while busy", [ask(.refresh, busy: true), ask(.tryAgain, busy: true), ask(.windowOpen, busy: true)], [false, false, false])
}

// W15 the People auto-search is skipped when saved people match and were all checked within 7 days
do {
    let now = at(1_000_000), day: TimeInterval = 86_400
    let known = ["U0EXAMPLE05": "Sam Known", "U0EXAMPLE06": "Sammy Other", "U0EXAMPLE07": "Other Person", "C0EXAMPLE05": "sam-channel"]
    func auto(_ checked: [String: Date], _ q: String = "sam") -> Bool { slackAutoSearch(q: q, known: known, checked: checked, now: now) }
    check("W15 the refresh age is 7 days", SlackLoadLimits.nameFresh, 7 * day)
    check("W15 no match: search", auto(["U0EXAMPLE05": now], "zzz"), true)
    check("W15 nothing saved: search", slackAutoSearch(q: "sam", known: [:], checked: [:], now: now), true)
    check("W15 every match fresh: skip", auto(["U0EXAMPLE05": now - 1 * day, "U0EXAMPLE06": now - 6 * day]), false)
    check("W15 one match stale (8 days): search", auto(["U0EXAMPLE05": now - 1 * day, "U0EXAMPLE06": now - 8 * day]), true)
    check("W15 exactly 7 days is stale: search", auto(["U0EXAMPLE05": now - 1 * day, "U0EXAMPLE06": now - 7 * day]), true)
    check("W15 just under 7 days is fresh: skip", auto(["U0EXAMPLE05": now - 7 * day + 1, "U0EXAMPLE06": now]), false)
    check("W15 a match with no check: search", auto(["U0EXAMPLE05": now]), true)
    check("W15 a channel or a non-match being stale does not matter", auto(["U0EXAMPLE05": now, "U0EXAMPLE06": now, "U0EXAMPLE07": now - 99 * day, "C0EXAMPLE05": now - 99 * day]), false)
}

// scopes for the model
let none = SlackScope(isOn: false, channels: [], people: [])
func input(_ s: SlackScope = none, names: SlackNames = loadedNames(), saved: [String: String] = [:], on: Bool = true, tab: SlackTab = .channels,
           filter: String = "", pq: String = "", live: Int = 1, now: Date = at(180)) -> SlackPickerInput {
    SlackPickerInput(scope: s, names: names, saved: saved, on: on, tab: tab, filter: filter, peopleQuery: pq, liveCount: live, now: now)
}
func snap(_ s: SlackScope = none, names: SlackNames = loadedNames(), saved: [String: String] = [:], on: Bool = true, tab: SlackTab = .channels,
          filter: String = "", pq: String = "", live: Int = 1, now: Date = at(180)) -> SlackPickerSnapshot {
    SlackPickerModel.snapshot(input(s, names: names, saved: saved, on: on, tab: tab, filter: filter, pq: pq, live: live, now: now))
}
func rows(_ items: [SlackItem]) -> [SlackPickerRow] { items.compactMap { if case .row(let r) = $0 { return r }; return nil } }
func heads(_ items: [SlackItem]) -> [String] { items.compactMap { if case .head(let h) = $0 { return h }; return nil } }
func notes(_ items: [SlackItem]) -> [String] { items.compactMap { if case .note(let h) = $0 { return h }; return nil } }
func ids(_ items: [SlackItem]) -> [String] { rows(items).map { $0.id } }

// W3 the snapshot: tabs, counts, badges, sections
do {
    let a = snap()
    check("W3 channels tab total", a.channelsTotal, "3")
    check("W3 people tab: no search, no count", a.peopleFound, "")
    check("W3 badges", [a.channelsBadge, a.peopleBadge], ["0/50", "0/50"])
    check("W3 sections: Your channels, sorted case-insensitively", [heads(a.channelItems), ids(a.channelItems)], [["Your channels"], ["C0EXAMPLE02", "C0EXAMPLE01", "C0EXAMPLE03"]])
    check("W3 the link when no filter", a.channelItems.last, .link("Not here? Type 3 or more letters, then search all of Slack ›"))
    let s = SlackScope(isOn: true, channels: ["C0EXAMPLE03", "C0EXAMPLE77"], people: [])
    let b = snap(s)
    check("W3 picked first, then yours", [heads(b.channelItems), ids(b.channelItems)], [["Picked", "Your channels"], ["C0EXAMPLE77", "C0EXAMPLE03", "C0EXAMPLE02", "C0EXAMPLE01"]])
    check("W3 an unnamed pick says Name not loaded, tagged not in your list", rows(b.channelItems).first.map { [$0.label, $0.tag, String($0.named)] }, ["Name not loaded", "not in your list", "false"])
    check("W3 a listed pick has no tag", rows(b.channelItems).first { $0.id == "C0EXAMPLE03" }?.tag, "")
    check("W3 a saved name labels a pick not in the list", snap(s, saved: ["C0EXAMPLE77": "left-example"]).channelItems.contains(.row(SlackPickerRow(id: "C0EXAMPLE77", label: "left-example", picked: true, named: true, tag: "not in your list", enabled: true))), true)
    check("W3 a held name wins over a saved one", rows(snap(s, saved: ["C0EXAMPLE03": "stale"]).channelItems).first { $0.id == "C0EXAMPLE03" }?.label, "help-desk-example")
    check("W3 stable on a toggle", ids(snap(SlackScope(isOn: true, channels: ["C0EXAMPLE77", "C0EXAMPLE01"], people: [])).channelItems).filter { $0 != "C0EXAMPLE77" && $0 != "C0EXAMPLE01" }, ["C0EXAMPLE02", "C0EXAMPLE03"])
    checkM("W3 the switches", [b.switchOn, b.switchEnabled, snap().switchEnabled, snap().switchOn], [true, true, false, false])
    // the Load names switch is the setting; off still shows the picks
    let picked = SlackScope(isOn: true, channels: ["C0EXAMPLE77"], people: [])
    let onSnap = snap(picked, on: true), offSnap = snap(picked, on: false)
    checkM("W3 the Load names switch is the setting", [onSnap.loadNames, offSnap.loadNames, snap().loadNames], [true, false, true])
    check("W3 Load names off still shows the picks", ids(offSnap.channelItems).contains("C0EXAMPLE77"), true)
    // the filter is local and instant
    let f = snap(filter: "HELP")
    check("W3 filter by name", ids(f.channelItems), ["C0EXAMPLE03"])
    check("W3 filter by id", ids(snap(filter: "example02").channelItems), ["C0EXAMPLE02"])
    check("W3 filter count", [f.filterCount, a.filterCount], ["1 of 3", "3 channels"])
    let nope = snap(filter: "zzz")
    check("W3 no match note", notes(nope.channelItems), ["None of your channels match “zzz”."])
    check("W3 link names the filter", nope.channelItems.last, .link("Search all of Slack for “zzz” ›"))
    check("W3 a pick that does not match the filter is hidden", ids(snap(s, filter: "alpha").channelItems), ["C0EXAMPLE02"])
}

// W3b search all of Slack, and people
do {
    var n = loadedNames()
    n.beginSearch(kind: .channels, q: "design", seq: 3, now: at(10))
    var a = snap(names: n, filter: "design")
    checkM("W3b asking: Other channels with the asking loader, no link", [heads(a.channelItems), a.channelItems.contains { if case .load("Asking Claude Code…", _) = $0 { return true }; return false }, a.channelItems.contains { if case .link = $0 { return true }; return false }], [["Other channels"], true, false])
    _ = n.apply(searchUpdate(.channels, seq: 3, .searching), now: at(11))
    a = snap(names: n, filter: "design")
    check("W3b searching copy", a.channelItems.contains(.load("Claude Code is searching Slack for “design”…", "Read only. Results stay on this Mac.")), true)
    _ = n.apply(searchUpdate(.channels, seq: 3, .done, entries([("C0EXAMPLE21", "design-crit"), ("C0EXAMPLE22", "design-systems"), ("C0EXAMPLE01", "general-example")])), now: at(12))
    let picked = SlackScope(isOn: false, channels: ["C0EXAMPLE22"], people: [])
    a = snap(picked, names: n, filter: "design")
    check("W3b done: results tagged not a member; a picked one moves to Picked", [heads(a.channelItems), rows(a.channelItems).map { "\($0.id):\($0.tag)" }], [["Picked", "Other channels"], ["C0EXAMPLE22:", "C0EXAMPLE21:not a member"]])
    check("W3b results for another text are not shown", heads(snap(names: n, filter: "desig").channelItems), [])
    check("W3b no results note", notes(snap(names: { var m = n; m.beginSearch(kind: .channels, q: "zzzz", seq: 4, now: at(20)); _ = m.apply(searchUpdate(.channels, seq: 4, .done, []), now: at(21)); return m }(), filter: "zzzz").channelItems), ["None of your channels match “zzzz”.", "No other channels match “zzzz”."])
    // people
    var p = loadedNames()
    let idle = snap(names: p, tab: .people)
    check("W3b people: nobody picked", [heads(idle.peopleItems), notes(idle.peopleItems)], [["Picked"], ["No one picked yet. Search above to find someone."]])
    checkM("W3b people hint", [idle.peopleHint, snap(names: p, tab: .people, pq: "sa").peopleHint], ["Searches all of Slack through Claude Code. Results usually take a few seconds.", "Keep typing: search starts at 3 letters."])
    p.beginSearch(kind: .users, q: "sam", seq: 1, now: at(10))
    check("W3b people asking", snap(names: p, tab: .people, pq: "sam").peopleItems.contains(.load("Asking Claude Code…", "It picks this up between steps. If Claude Code is idle this can take up to 30 seconds.")), true)
    _ = p.apply(searchUpdate(.users, seq: 1, .done, entries([("U0EXAMPLE01", "Sam Lee"), ("U0EXAMPLE02", "Samira Haddad")])), now: at(12))
    let me = SlackScope(isOn: false, channels: [], people: ["U0EXAMPLE02", "U0EXAMPLE09"])
    let r = snap(me, names: p, saved: ["U0EXAMPLE09": "Saved Person"], tab: .people, pq: " sam ")
    check("W3b people results leave out the picked one, then Picked", [heads(r.peopleItems), ids(r.peopleItems)], [["Results for “sam”", "Picked"], ["U0EXAMPLE01", "U0EXAMPLE02", "U0EXAMPLE09"]])
    // pick a result: it leaves Results and shows under Picked; unpick: it is back in Results
    func sections(_ items: [SlackItem]) -> [String: [String]] {
        var out: [String: [String]] = [:]; var cur = ""
        for it in items { if case .head(let h) = it { cur = h } else if case .row(let row) = it { out[cur, default: []].append(row.id) } }
        return out
    }
    let before = sections(snap(none, names: p, tab: .people, pq: "sam").peopleItems)
    check("W3b2 before a pick: both in Results, none Picked", [before["Results for “sam”"] ?? [], before["Picked"] ?? []], [["U0EXAMPLE01", "U0EXAMPLE02"], []])
    let afterPick = sections(snap(SlackScope(isOn: false, channels: [], people: ["U0EXAMPLE01"]), names: p, tab: .people, pq: "sam").peopleItems)
    check("W3b2 picked: gone from Results, present in Picked", [afterPick["Results for “sam”"] ?? [], afterPick["Picked"] ?? []], [["U0EXAMPLE02"], ["U0EXAMPLE01"]])
    let afterUnpick = sections(snap(none, names: p, tab: .people, pq: "sam").peopleItems)
    check("W3b2 unpicked: back in Results, gone from Picked", [afterUnpick["Results for “sam”"] ?? [], afterUnpick["Picked"] ?? []], [["U0EXAMPLE01", "U0EXAMPLE02"], []])
    let allPicked = snap(SlackScope(isOn: false, channels: [], people: ["U0EXAMPLE01", "U0EXAMPLE02"]), names: p, tab: .people, pq: "sam")
    check("W3b2 every result picked: Results empty, no false none-match note", [sections(allPicked.peopleItems)["Results for “sam”"] ?? [], notes(allPicked.peopleItems)], [[], []])
    // W3c known names (saved, picked or not) show at once as Results while Slack searches, and join its answer
    var asking = SlackNames()
    asking.beginSearch(kind: .users, q: "sam", seq: 2, now: at(20))
    let known = ["U0EXAMPLE05": "SAM Known", "U0EXAMPLE06": "Other Person", "U0EXAMPLE07": "Samuel Picked", "C0EXAMPLE05": "sam-channel"]
    let picked7 = SlackScope(isOn: false, channels: [], people: ["U0EXAMPLE07"])
    let warm = SlackPickerModel.snapshot(SlackPickerInput(scope: picked7, names: asking, known: known, on: true, tab: .people, peopleQuery: "sam", liveCount: 1, now: at(21)))
    check("W3c asking: matching known people listed at once, picked and channels left out", sections(warm.peopleItems)["Results"] ?? [], ["U0EXAMPLE05"])
    check("W3c asking: their saved name shows", rows(warm.peopleItems).first?.label, "SAM Known")
    check("W3c asking: the loader still shows", warm.peopleItems.contains { if case .load = $0 { return true }; return false }, true)
    let merged = SlackPickerModel.snapshot(SlackPickerInput(scope: none, names: p, known: known, on: true, tab: .people, peopleQuery: "sam", liveCount: 1, now: at(21)))
    check("W3c done: Slack's answer and known matches together", sections(merged.peopleItems)["Results for “sam”"] ?? [], ["U0EXAMPLE05", "U0EXAMPLE01", "U0EXAMPLE07", "U0EXAMPLE02"].sorted { a, b in
        let l = ["U0EXAMPLE05": "SAM Known", "U0EXAMPLE01": "Sam Lee", "U0EXAMPLE07": "Samuel Picked", "U0EXAMPLE02": "Samira Haddad"]
        return l[a]!.lowercased() < l[b]!.lowercased() })
    // W3d saved people that match and need no search: Results, the rows and the link to search all of Slack
    do {
        let known = ["U0EXAMPLE05": "SAM Known", "C0EXAMPLE05": "sam-channel"]
        func snapK(_ names: SlackNames, pq: String = "sam", on: Bool = true) -> SlackPickerSnapshot {
            SlackPickerModel.snapshot(SlackPickerInput(scope: none, names: names, known: known, on: on, tab: .people, peopleQuery: pq, liveCount: 1, now: at(21)))
        }
        func link(_ items: [SlackItem]) -> [String] { items.compactMap { if case .link(let l) = $0 { return l }; return nil } }
        let fresh = snapK(loadedNames())
        check("W3e a saved match, no search: Results, the row, then the link", [heads(fresh.peopleItems), ids(fresh.peopleItems), link(fresh.peopleItems)], [["Results", "Picked"], ["U0EXAMPLE05"], ["Search all of Slack for “sam” ›"]])
        check("W3e the link is the model's own label", link(fresh.peopleItems), [SlackPickerModel.linkLabel("sam")])
        check("W3e no saved match: no link", link(snapK(loadedNames(), pq: "zzz").peopleItems), [])
        check("W3e too short: no link", link(snapK(loadedNames(), pq: "sa").peopleItems), [])
        check("W3e loading off: no link", link(snapK(loadedNames(), on: false).peopleItems), [])
        var failed = loadedNames()
        failed.beginSearch(kind: .users, q: "sam", seq: 2, now: at(1))
        _ = failed.apply(searchUpdate(.users, seq: 2, .error, err: .busy), now: at(2))
        check("W3e failed: the note and the link again", [notes(snapK(failed).peopleItems), link(snapK(failed).peopleItems)], [["Slack is busy, try again in a minute.", "No one picked yet. Search above to find someone."], ["Search all of Slack for “sam” ›"]])
        var done = loadedNames()
        done.beginSearch(kind: .users, q: "sam", seq: 3, now: at(1))
        _ = done.apply(searchUpdate(.users, seq: 3, .done, entries([("U0EXAMPLE01", "Sam Lee")])), now: at(2))
        check("W3e done: no link", link(snapK(done).peopleItems), [])
        var asking = loadedNames()
        asking.beginSearch(kind: .users, q: "sam", seq: 4, now: at(1))
        check("W3e asking: no link", link(snapK(asking).peopleItems), [])
    }
    check("W3b people tab shows N found", r.peopleFound, "2 found")
    check("W3b a saved name labels a picked person not in the results", rows(r.peopleItems).last?.label, "Saved Person")
    checkM("W3b results for other text are hidden, the count too", [snap(me, names: p, tab: .people, pq: "samx").peopleFound, heads(snap(me, names: p, tab: .people, pq: "samx").peopleItems)], ["", ["Picked"]])
    _ = p.apply(searchUpdate(.users, seq: 1, .done, []), now: at(13))
    check("W3b no one matches", notes(snap(tab: .people, pq: "sam").peopleItems).first, "No one picked yet. Search above to find someone.")
    check("W3b no one matches note", notes(snap(names: p, tab: .people, pq: "sam").peopleItems).first, "No one in Slack matches “sam”.")
    check("W3b a search error in the list", notes(snap(names: { var m = loadedNames(); m.beginSearch(kind: .users, q: "bob", seq: 2, now: at(1)); _ = m.apply(searchUpdate(.users, seq: 2, .error, err: .busy), now: at(2)); return m }(), tab: .people, pq: "bob").peopleItems).first, "Slack is busy, try again in a minute.")
}

// W3c the 50 cap
do {
    let full = SlackScope(isOn: false, channels: (0..<50).map { "C" + String(format: "%09d", $0) }, people: [])
    let a = snap(full)
    checkM("W3c badge at 50, flagged full", [a.channelsBadge, a.channelsFull, a.peopleFull], ["50/50", true, false])
    checkM("W3c other boxes are disabled, picked ones stay enabled", [rows(a.channelItems).filter { !$0.picked }.allSatisfy { !$0.enabled }, rows(a.channelItems).filter { $0.picked }.allSatisfy { $0.enabled }], [true, true])
    checkM("W3c the cap note shows on the full tab", [a.footer, snap(full, tab: .people).footer, snap().footer], ["50 is the most, unpick one first.", SlackPickerModel.footer, SlackPickerModel.footer])
    check("W3c under 50 everything is enabled", rows(snap().channelItems).allSatisfy { $0.enabled }, true)
}

// W3d states: names off, no session
do {
    let off = snap(names: SlackNames(), saved: ["C0EXAMPLE05": "saved-example"], on: false)
    checkM("W3d off: the strip, Turn on, the note", [off.strip.title, off.strip.button == .turnOn, off.strip.noteTitle], ["Loading names is off", true, "Jeb isn’t reading Slack."])
    check("W3d off: picks still show their saved names, no link", off.channelItems.first, .message("Jeb isn’t reading Slack.", "Picks still work. Add a channel or person by ID below; saved names still show."))
    let offPicked = snap(SlackScope(isOn: false, channels: ["C0EXAMPLE05"], people: []), names: SlackNames(), saved: ["C0EXAMPLE05": "saved-example"], on: false)
    check("W3d off: a saved name labels the pick", rows(offPicked.channelItems).map { $0.label }, ["saved-example"])
    checkM("W3d off: no link, no search", [offPicked.channelItems.contains { if case .link = $0 { return true }; return false }, offPicked.peopleSearchEnabled], [false, false])
    let waiting = snap(names: { var n = SlackNames(); n.requested(now: t0); return n }(), live: 0)
    checkM("W3d no session: waiting for Claude Code, Refresh disabled", [waiting.strip.title, waiting.strip.button == .refresh(enabled: false)], ["Waiting for Claude Code", true])
}

// W4 exact copy
do {
    func strip(_ s: SlackStatus, count: Int = 12, more: Bool = false, age: TimeInterval? = nil) -> SlackStrip { SlackPickerModel.strip(s, count: count, more: more, listAge: age) }
    func text(_ s: SlackStrip) -> String { [s.title, s.detail, s.noteTitle, s.noteDetail].filter { !$0.isEmpty }.joined(separator: " | ") }
    check("W4 loaded", text(strip(.loaded, age: 180)), "12 channels | · updated 3 min ago")
    check("W4 loaded, one channel", strip(.loaded, count: 1, age: 0).title, "1 channel")
    check("W4 partial", text(strip(.loaded, count: 500, more: true, age: 5)), "500+ channels | · updated just now | Showing the first 500 channels. | Slack has more. Use Search all of Slack to find the rest.")
    check("W4 loading", text(strip(.reading(page: 0, soFar: 120))), "Loading channels… | 120 so far")
    check("W4 reading", text(strip(.reading(page: 2, soFar: 180))), "Reading page 2 | · 180 channels so far")
    check("W4 no session", text(strip(.waiting)), "Waiting for Claude Code | Names load when a Claude Code session is open. | Start Claude Code and this list fills in. Your picks still work, and you can add a channel or person by ID below.")
    check("W4 asked", text(strip(.asked)), "Asked Claude Code | Waiting for Claude Code to pick this up. | It checks between steps. When Claude Code is idle this can take up to 30 seconds.")
    check("W4 refreshing", text(strip(.asked, age: 840)), "Refreshing. | List below is from 14 min ago.")
    check("W4 not connected", text(strip(.failed(.auth))), "Slack isn’t connected | Claude Code has no Slack connector. | Connect Slack in claude.ai › Settings › Connectors, then press Try again.")
    check("W4 no answer, with a list", text(strip(.failed(.hung), age: 7200)), "Slack didn’t answer | No reply after 60 seconds. | The list below is from 2 hours ago. Your picks are safe.")
    check("W4 busy", text(strip(.failed(.busy))), "Slack is busy, try again in a minute.")
    check("W4 unreadable", text(strip(.failed(.unreadable))), "Couldn’t read Slack’s answer.")
    check("W4 stopped", text(strip(.stopped)), "Stopped part way. Press Refresh to load the rest.")
    check("W4 off", text(strip(.off)), "Loading names is off | Jeb isn’t reading Slack. | Picks still work. Add a channel or person by ID below; saved names still show.")
    check("W4 buttons", [strip(.loaded, age: 1).button, strip(.failed(.auth)).button, strip(.off).button, strip(.asked).button, strip(.stopped).button], [SlackStrip.Button.refresh(enabled: true), .tryAgain, .turnOn, .refresh(enabled: false), .refresh(enabled: true)])
    check("W4 dots", [strip(.loaded, age: 1).dot, strip(.failed(.busy)).dot, strip(.off).dot, strip(.reading(page: 1, soFar: 1)).dot], [SlackStrip.Dot.green, .red, .muted, .amber])
    check("W4 the loader replaces the dot while loading", [strip(.reading(page: 1, soFar: 1)).loader, strip(.asked).loader, strip(.loaded, age: 1).loader], [true, true, false])
    check("W4 ago", [SlackPickerModel.ago(5), SlackPickerModel.ago(60), SlackPickerModel.ago(3599), SlackPickerModel.ago(3600), SlackPickerModel.ago(7200), SlackPickerModel.ago(90_000), SlackPickerModel.ago(200_000)],
          ["just now", "1 min ago", "59 min ago", "1 hour ago", "2 hours ago", "1 day ago", "2 days ago"])
    checkM("W4 consent", [SlackPickerModel.consentTitle, SlackPickerModel.consentIntro, SlackPickerModel.consentBullets.joined(separator: "|"), SlackPickerModel.consentOutro, SlackPickerModel.consentButtons.no, SlackPickerModel.consentButtons.yes],
          ["Load Slack names?", "Jeb reads your Slack channel list through Claude Code’s Slack connector, so the whitelist is ready when you open it.",
           "Loads when Jeb starts, when a Claude Code session starts, and when you open Slack Whitelist.|Read only. Jeb never posts to Slack.|Names are kept in memory and reload each time, so people who leave Slack drop off. Only the names you pick are saved.",
           "You’re asked once. Turn it off any time in Features › Slack › Load names, or in the whitelist window.", "Not now", "Load names"])
    checkM("W4 switches and footer", [SlackPickerModel.switchCountOnly, SlackPickerModel.switchDMs, SlackPickerModel.switchLoadNames, SlackPickerModel.footer, SlackPickerModel.capNote],
          ["Count only picked", "Include their DMs", "Load names", "Only picked names are saved. Other names stay in memory and reload each time.", "50 is the most, unpick one first."])
    checkM("W4 menu line", [SlackPickerModel.menuLine(on: true, names: loadedNames(at: t0), liveCount: 1, now: at(180)), SlackPickerModel.menuLine(on: false, names: SlackNames(), liveCount: 0, now: t0),
                           SlackPickerModel.menuLine(on: true, names: SlackNames(), liveCount: 0, now: t0)], ["3 channels · updated 3 min ago", "Loading names is off", "Waiting for Claude Code"])
    checkM("W4 debounce is 600 ms, search from 3 letters", [SlackLoadLimits.askDebounce, Double(SlackLoadLimits.queryMin)], [0.6, 3.0])
    checkM("W4 normalize", [normalizeSlackQuery("  ann lee "), normalizeSlackQuery("al"), normalizeSlackQuery(String(repeating: "x", count: 100)).count], ["ann lee", "", 64])
}

// W5 namesToSave after a load (a rename updates the saved name)
do {
    let s = SlackScope(isOn: false, channels: ["C0EXAMPLE01", "C0EXAMPLE77"], people: ["U0EXAMPLE02"])
    var n = loadedNames()
    let plan = SlackPickerModel.namesToSave(scope: s, names: n)!
    check("W5 picks with kinds", plan.picks.map { "\($0.id):\($0.kind)" }, ["C0EXAMPLE01:channel", "C0EXAMPLE77:channel", "U0EXAMPLE02:person"])
    check("W5 names only for held picks", plan.names, ["C0EXAMPLE01": "general-example"])
    n.requested(now: at(10))
    _ = n.apply(listUpdate(.done, entries([("C0EXAMPLE01", "renamed-example")])), now: at(11))
    check("W5 after a load that renamed it, the new name is saved", SlackPickerModel.namesToSave(scope: s, names: n)!.names, ["C0EXAMPLE01": "renamed-example"])
    n.beginSearch(kind: .users, q: "sam", seq: 1, now: at(12))
    _ = n.apply(searchUpdate(.users, seq: 1, .done, entries([("U0EXAMPLE02", "Sam Lee")])), now: at(13))
    check("W5 a picked person found by search is saved", SlackPickerModel.namesToSave(scope: s, names: n)!.names["U0EXAMPLE02"], "Sam Lee")
    check("W5 held but unpicked is not saved", SlackPickerModel.namesToSave(scope: s, names: loadedNames())!.names["C0EXAMPLE02"], nil)
    let empty = SlackPickerModel.namesToSave(scope: none, names: n)!
    check("W5 nothing picked", [empty.picks.count, empty.names.count], [0, 0])
    let nothing = SlackPickerModel.namesToSave(scope: s, names: SlackNames())!
    check("W5 nothing held: picks kept, no names", [nothing.picks.count, nothing.names.count], [3, 0])
    // readScope gives nil for a missing and for an unreadable scope.json: that is not "nothing picked", so there is nothing to save
    check("W5 picks not read: no plan", SlackPickerModel.namesToSave(scope: nil, names: n) == nil, true)
    check("W5 an unreadable scope.json: no plan", SlackPickerModel.namesToSave(scope: SlackScope.decode(Data("not a scope".utf8)), names: n) == nil, true)
}

// W6 toggle + cap
do {
    var s = none
    if case .success(let n) = SlackPickerModel.toggle(s, kind: .channel, id: "C0EXAMPLE02") { s = n }
    check("W6 pick", s.channels, ["C0EXAMPLE02"])
    if case .success(let n) = SlackPickerModel.toggle(s, kind: .person, id: "U0EXAMPLE01") { s = n }
    check("W6 pick person", s.people, ["U0EXAMPLE01"])
    if case .success(let n) = SlackPickerModel.toggle(s, kind: .channel, id: "C0EXAMPLE02") { s = n }
    check("W6 unpick", s.channels, [])
    let full = SlackScope(isOn: false, channels: (0..<50).map { "C" + String(format: "%09d", $0) }, people: [])
    check("W6 51st refused", SlackPickerModel.toggle(full, kind: .channel, id: "C000000099"), .failure(SlackPickerError(message: "50 is the most, unpick one first.")))
    check("W6 unpick at 50 ok", { if case .success(let n) = SlackPickerModel.toggle(full, kind: .channel, id: "C000000000") { return n.channels.count }; return -1 }(), 49)
    let on = SlackScope(isOn: true, channels: ["C0EXAMPLE02"], people: [])
    check("W6 unpick last keeps switch on", { if case .success(let n) = SlackPickerModel.toggle(on, kind: .channel, id: "C0EXAMPLE02") { return n.isOn }; return false }(), true)
}

// W7 add ID
do {
    func add(_ s: SlackScope, _ raw: String) -> Result<SlackScope, SlackPickerError> { SlackPickerModel.add(s, raw: raw) }
    let bad = SlackPickerError(message: "Not a channel (C…) or person (U…) ID")
    check("W7 channel", { if case .success(let n) = add(none, "  c0example01 ") { return n.channels }; return [] }(), ["C0EXAMPLE01"])
    check("W7 group", { if case .success(let n) = add(none, "G0EXAMPLE01") { return n.channels }; return [] }(), ["G0EXAMPLE01"])
    check("W7 person", { if case .success(let n) = add(none, "u0example01") { return n.people }; return [] }(), ["U0EXAMPLE01"])
    check("W7 workspace user", { if case .success(let n) = add(none, "W0EXAMPLE01") { return n.people }; return [] }(), ["W0EXAMPLE01"])
    check("W7 DM refused", add(none, "D0EXAMPLE01"), .failure(bad))
    check("W7 garbage refused", add(none, "general"), .failure(bad))
    check("W7 empty refused", add(none, "  "), .failure(bad))
    check("W7 too short refused", add(none, "C0EX"), .failure(bad))
    check("W7 already picked", add(SlackScope(isOn: false, channels: ["C0EXAMPLE01"], people: []), "c0example01"), .failure(SlackPickerError(message: "Already picked")))
    let full = SlackScope(isOn: false, channels: [], people: (0..<50).map { "U" + String(format: "%09d", $0) })
    check("W7 full", add(full, "U0EXAMPLE01"), .failure(SlackPickerError(message: "50 is the most, unpick one first.")))
}

// W8 switches
do {
    check("W8 countOnly refused with no picks", SlackPickerModel.setCountOnly(none, true), .failure(SlackPickerError(message: "Pick a channel or person first")))
    let picked = SlackScope(isOn: false, channels: ["C0EXAMPLE01"], people: [])
    check("W8 countOnly on", { if case .success(let n) = SlackPickerModel.setCountOnly(picked, true) { return n.isOn }; return false }(), true)
    check("W8 countOnly off", { if case .success(let n) = SlackPickerModel.setCountOnly(SlackScope(isOn: true, channels: ["C0EXAMPLE01"], people: []), false) { return n.isOn }; return true }(), false)
    let onEmpty = snap(SlackScope(isOn: true, channels: [], people: []))
    checkM("W8 on with nothing picked counts nothing", [onEmpty.switchOn, onEmpty.switchEnabled], [true, true])
    check("W8 on with nothing picked note", onEmpty.footer, SlackPickerModel.nothingPickedNote)
    check("W8 off with nothing picked", snap(none).switchEnabled, false)
    check("W8 countOnly off with nothing picked", { if case .success(let n) = SlackPickerModel.setCountOnly(SlackScope(isOn: true, channels: [], people: []), false) { return n.isOn }; return true }(), false)
    check("W8 dms off", SlackPickerModel.setDMs(picked, false).dms, false)
    check("W8 dms keeps picks", SlackPickerModel.setDMs(picked, false).channels, ["C0EXAMPLE01"])
}

// W10 sample source
do {
    let src = SampleSlackNames()
    func ids(_ u: [SlackLoadUpdate]) -> [String] { u.flatMap { ($0.list?.channels ?? []).map { $0.id } } }
    checkM("W10 off: nothing", [src.isOn, src.poll(now: t0).count], [false, 0])
    src.start(now: t0)
    checkM("W10 requestList goes out, then waits", [src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0), src.isWaiting, src.requestList(.sessionStart, namesLoadedAt: nil, busy: false, now: at(1))], [true, true, false])
    check("W10 nothing before the first page", src.poll(now: at(0.5)).count, 0)
    checkM("W10 a first page", { let u = src.poll(now: at(1)); return [u.first?.list?.phase == .reading, u.first?.list?.lr == 1] }(), [true, true])
    let done = src.poll(now: at(4))
    check("W10 done with all the channels", ids(done), ["C0EXAMPLE01", "C0EXAMPLE02", "C0EXAMPLE03", "C0EXAMPLE04", "C0EXAMPLE05"])
    src.ack(list: true, search: false)
    checkM("W10 acknowledged: quiet", [src.isWaiting, src.poll(now: at(9)).count], [false, 0])
    let seq = src.search(kind: .users, q: "person t", now: at(10))
    check("W10 a search", seq, 1)
    check("W10 not before 2 s", src.poll(now: at(11)).count, 0)
    let found = src.poll(now: at(12))
    check("W10 its results are the matching people", found.first?.search?.found.map { $0.id }, ["U0EXAMPLE02", "U0EXAMPLE03"])
    check("W10 delivered once", src.poll(now: at(13)).count, 0)
    check("W10 too short a text is ignored", src.search(kind: .users, q: "pe", now: at(14)), nil)
    src.stop()
    checkM("W10 stopped delivers nothing", [src.isOn, src.poll(now: at(100)).count], [false, 0])
    checkM("W10 NoSlackNames", [NoSlackNames().poll(now: t0).count, NoSlackNames().isOn, NoSlackNames().search(kind: .users, q: "alice", now: t0) == nil], [0, false, true])
    let rx = try! NSRegularExpression(pattern: "^[CU]0EXAMPLE[0-9]{2}$")
    check("W10 id regex", (SampleSlackNames.channels + SampleSlackNames.others + SampleSlackNames.people).allSatisfy { rx.firstMatch(in: $0.id, range: NSRange($0.id.startIndex..., in: $0.id)) != nil }, true)
}

// W11 banner body
do {
    check("W11 both", slackReadyBody(channels: 5, people: 4), "Found 5 channels and 4 people. Open the Slack Whitelist to pick.")
    check("W11 singular", slackReadyBody(channels: 1, people: 1), "Found 1 channel and 1 person. Open the Slack Whitelist to pick.")
    check("W11 none", slackReadyBody(channels: 0, people: 0), nil)
}

// W12 tips
do {
    check("W12 load names", SlackPickerModel.tipLoadNames, "Jeb reads your Slack channel list through Claude Code so this window is ready when you open it. Read only. Names stay in memory; only your picks are saved.")
    check("W12 count only", SlackPickerModel.tipCountOnly, "On: Jeb counts only Slack activity in the channels and people you pick. Off: every Slack call counts.")
    check("W12 dms", SlackPickerModel.tipDMs, "Also counts direct and group messages from the people you pick (only their own messages).")
    check("W12 add id", SlackPickerModel.tipAddID, "Add a channel (C…) or person (U…) by its Slack ID, for one that isn't in the lists.")
    check("W12 refresh", SlackPickerModel.tipRefresh, "Load your channel list from Slack again.")
    check("W12 badge", SlackPickerModel.tipBadge, "Picked, out of 50.")
    check("W12 all non-empty", [SlackPickerModel.tipLoadNames, SlackPickerModel.tipCountOnly, SlackPickerModel.tipDMs, SlackPickerModel.tipAddID, SlackPickerModel.tipRefresh, SlackPickerModel.tipBadge].allSatisfy { !$0.isEmpty }, true)
}

// W13 cleanSlackName: cut at 80 Unicode scalars (not graphemes), and an ID-shaped name is no name
do {
    let marks = String(repeating: "\u{0301}", count: 10)
    let long = String(repeating: "a" + marks, count: 80)
    let cut = cleanSlackName(long)
    check("W13 80 base letters with 10 marks each: at most 80 scalars", (cut?.unicodeScalars.count ?? 999) <= 80, true)
    check("W13 and cut at exactly 80 scalars", cut?.unicodeScalars.count, 80)
    check("W13 a plain 80-letter name is kept whole", cleanSlackName(String(repeating: "n", count: 80))?.count, 80)
    check("W13 a longer one is cut to 80", cleanSlackName(String(repeating: "n", count: 120))?.count, 80)
    check("W13 a person ID is no name", cleanSlackName("U0EXAMPLE01"), nil)
    check("W13 a channel ID is no name", cleanSlackName("C0EXAMPLE01"), nil)
    check("W13 an ID-shaped name after cleaning is no name", cleanSlackName(" \u{200B}U0EXAMPLE01 "), nil)
    check("W13 a lower-case name is a name", cleanSlackName("u0example01"), "u0example01")
    check("W13 a name with a space is a name", cleanSlackName("Example Person"), "Example Person")
    check("W13 a short capital word is a name", cleanSlackName("ALPHA"), "ALPHA")
}

// W14 a reused search puts nothing in what is saved unless the ID is picked
do {
    var n = SlackNames()
    n.beginSearch(kind: .users, q: "gabe", seq: 5, now: t0)
    _ = n.apply(searchUpdate(.users, seq: 5, .done, entries([("U0EXAMPLE01", "Gabe Example")])), now: at(1))
    n.beginSearch(kind: .users, q: "sam", seq: 6, now: at(3))
    _ = n.apply(searchUpdate(.users, seq: 6, .done, entries([("U0EXAMPLE02", "Sam Lee")])), now: at(4))
    check("W14 the search is reused", n.reuseSearch(kind: .users, q: "gabe", now: at(300)), true)
    check("W14 no picks: nothing to save", SlackPickerModel.namesToSave(scope: none, names: n)!.names, [:])
    let one = SlackScope(isOn: false, channels: [], people: ["U0EXAMPLE01"])
    check("W14 one pick: exactly that ID", SlackPickerModel.namesToSave(scope: one, names: n)!.names, ["U0EXAMPLE01": "Gabe Example"])
}

exit(failures == 0 ? 0 : 1)
