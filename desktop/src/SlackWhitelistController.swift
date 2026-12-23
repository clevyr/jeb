// Owns the Slack Whitelist and "Load Slack names" while the app runs (docs/design/connectors.md, 3.17 and 3.18): the lasting setting, the
// name source, the held names, the picker window and the consent panel. It is the only caller of writeScope and of the name source. The
// window draws a snapshot and reports clicks; every decision is made in SlackWhitelist.swift and SlackPickerModel.swift.
//
// The setting (flags.json `slackNames`) is asked once, by the consent panel; Features › Slack › Load names (or the window's Load names switch) turns it on and off. While it is on the
// source holds a key and a signal, and the controller asks for a list load when the app starts, when a Claude Code session starts, when the
// window opens (names older than ten minutes) and on Refresh / Try again. Opening the window never asks first. Two timers: a 60 s lease timer
// while the setting is on, and a one-second clock only while a request is waiting or the window is open (it polls the store for the plugin's
// sealed answers, acknowledges a finished one so the plugin empties its record, and judges "no answer"); otherwise the names sit in memory
// and nothing runs. The names are never written to disk: only the picked ones are saved, in world.db (World.syncSlackNames), where a name
// stays, marked as left, after it is unpicked; a list load that finishes saves again, so a rename updates the saved name. Turning the setting
// off forgets every name. When world.db is not open the picks still save as IDs and no name is saved. The app itself never calls Slack: the
// plugin's read-only lookups do, and Jeb never writes to Slack.

import AppKit

/// The sample names under JEB_DEV=1 JEB_SLACK_SAMPLE=1 in a development build, else the sealed names the plugin leaves in the store.
func makeSlackNameSource() -> SlackNameSource {
    slackSampleOn(env: env, bundleId: Bundle.main.bundleIdentifier) ? SampleSlackNames() : SlackStoreNames(home: jebHome, slices: { desktop.slackdirSlices }, live: { desktop.liveSlackTokens }, log: { log($0) })
}

final class SlackWhitelistController {
    private let art: () -> Art?
    private let home: String
    private let source: SlackNameSource
    private let world: () -> World?
    /// The tokens of the live Claude Code sessions Jeb sees right now (main.swift gives the current live records).
    private let live: () -> Set<String>
    private var names = SlackNames()
    private var scope = SlackScope(isOn: false, channels: [], people: [])
    /// `scope` holds the owner's picks: read from scope.json, or written there by an edit. Until then it is only the empty default, and
    /// no name is saved from it.
    private var picksRead = false
    private var tab: SlackTab = .channels
    private var filter = ""
    private var peopleQuery = ""
    /// The names world.db holds for the picked IDs.
    private var saved: [String: String] = [:]
    /// Every person saved, picked or not: warms the People results before Slack answers.
    private var known: [String: String] = [:]
    /// When each saved name was last confirmed against Slack: a People search is skipped while every saved match is fresh.
    private var checked: [String: Date] = [:]
    private var knownLive: Set<String> = []
    /// The bytes of scope.json this run last wrote (or found at the first open), and whether the file has since changed under it:
    /// then the saved names are only read back, not rewritten from it, until the owner makes an edit in the window.
    private var scopeBytes: Data?
    private var scopeChangedOutside = false
    private var window: SlackPickerWindow?
    private var consent: SlackConsent?
    private var clock: Timer?
    private var leaseTimer: Timer?
    private var searchTimer: Timer?

    /// Something the menu shows may have changed.
    var onChange: (() -> Void)?

    init(art: @escaping () -> Art?, home: String = jebHome, source: SlackNameSource = makeSlackNameSource(), world: @escaping () -> World? = { nil }, live: @escaping () -> Set<String> = { [] }) {
        self.art = art
        self.live = live
        self.home = home
        self.world = world
        self.source = source
    }

    /// "Load Slack names" is on.
    var isOn: Bool { source.isOn }

    /// The grey line under "Whitelist…" under Features › Slack in the menu: how fresh the names are, or why they are not loaded.
    var menuLine: String {
        SlackPickerModel.menuLine(on: isOn, names: names, liveCount: live().count, now: Date())
    }

    // MARK: Setting

    /// Launch with the setting already on: loading starts and asks for the list (the clean-up of an earlier run's signal already ran).
    func start() {
        guard AppFlagsFile.load().slackNames == true, !isOn else { return }
        if !picksRead { readPicks() }   // before the first load: a finished list saves names against them
        let now = Date()
        source.start(now: now)
        knownLive = live()
        log("slack names: loading on")
        request(.appStart)
        syncTimers()
        onChange?()
    }

    /// The Features › Slack › Load names item (and the window's Load names switch): off turns it off; on turns it on, asking first if the owner was never asked.
    func toggleLoading() {
        if isOn { setLoading(false); return }
        if AppFlagsFile.load().slackNames == nil { askConsent { [weak self] in self?.render() } } else { setLoading(true) }
    }

    /// The window's "Load names" switch: the same two paths as the menu item (on asks first if never asked, off turns it off).
    func setLoadNames(_ on: Bool) {
        if on == isOn { render(); return }
        toggleLoading()
    }

    /// Whether the menu shows the item ticked.
    var loadingChecked: Bool { isOn }

    private func setLoading(_ on: Bool) {
        if on {
            guard !isOn else { return }
            if !picksRead { readPicks() }
            source.turnOn(now: Date())
            knownLive = live()
            log("slack names: loading on")
            request(.appStart)
            if window != nil { source.setWindow(open: true) }
        } else {
            guard isOn else { return }
            source.turnOff()
            names.forget()
            log("slack names: loading off; names forgotten")
        }
        syncTimers()
        render()
        onChange?()
    }

    /// The app is quitting: the signal goes (the setting stays), the names are forgotten and both windows close.
    func tearDown() {
        source.stop()
        names.forget()
        clock?.invalidate(); clock = nil
        leaseTimer?.invalidate(); leaseTimer = nil
        searchTimer?.invalidate(); searchTimer = nil
        consent?.onChoice = nil
        consent?.dismiss()
        consent = nil
        if let w = window {
            window = nil
            w.onClose = nil
            w.window.close()
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: Asking

    /// The one question, asked once: Load names turns loading on, Not now writes false (zero Slack calls).
    private func askConsent(then done: @escaping () -> Void) {
        if let consent, consent.isVisible { consent.show(); return }
        let c = SlackConsent(art: art())
        c.onChoice = { [weak self] yes in
            guard let self else { return }
            self.consent = nil
            if yes { self.setLoading(true) } else { setSlackNamesFlag(home: self.home, false); log("slack names: not now") }
            done()
            self.onChange?()
        }
        consent = c
        c.show()
    }

    // MARK: Window

    /// Shows the window straight away. A first-time open asks the one question first; either answer opens the window.
    func openFromMenu() {
        if let window { window.show(); return }
        if AppFlagsFile.load().slackNames == nil { askConsent { [weak self] in self?.openWindow() } } else { openWindow() }
    }

    private func openWindow() {
        if let window { window.show(); return }
        readPicks()
        let onDisk = FileManager.default.contents(atPath: scopePath(home: home))
        if scopeBytes == nil { scopeBytes = onDisk }
        else if onDisk != scopeBytes && !scopeChangedOutside {
            scopeChangedOutside = true
            log("slack whitelist: scope.json changed outside Jeb; saved names are not rewritten until an edit")
        }
        saveNames()
        tab = .channels
        filter = ""
        peopleQuery = ""
        let w = SlackPickerWindow(art: art())
        w.onTab = { [weak self] t in self?.tab = t; self?.render(); self?.window?.focusSearch(t) }
        w.onFilter = { [weak self] text in self?.filter = text; self?.render() }
        w.onPeopleQuery = { [weak self] text in self?.peopleQueryChanged(text) }
        w.onSearchOther = { [weak self] in self?.searchOther() }
        w.onSearchPeople = { [weak self] in self?.searchPeople() }
        w.onToggle = { [weak self] id in self?.toggle(id) }
        w.onCountOnly = { [weak self] on in self?.edit { SlackPickerModel.setCountOnly($0, on) } }
        w.onDMs = { [weak self] on in self?.edit { .success(SlackPickerModel.setDMs($0, on)) } }
        w.onLoadNames = { [weak self] on in self?.setLoadNames(on) }
        w.onAdd = { [weak self] raw in self?.add(raw) }
        w.onButton = { [weak self] b in self?.stripPressed(b) }
        w.onClose = { [weak self] in self?.windowClosed() }
        window = w
        // A Dock icon and a place in Command-Tab while the picker is open, so it can be found again. A run that is not an
        // .app bundle (the dev binary) has no icon of its own, so it is drawn from the art.
        NSApp.setActivationPolicy(.regular)
        if Bundle.main.bundleIdentifier == nil, let a = art(), let icon = runtimeAppIcon(art: a) { NSApp.applicationIconImage = icon }
        if isOn { source.setWindow(open: true); request(.windowOpen) }
        syncTimers()
        render()
        w.show()
        log("slack whitelist window opened")
    }

    private func windowClosed() {
        searchTimer?.invalidate()
        searchTimer = nil
        if isOn { source.setWindow(open: false) }
        NSApp.setActivationPolicy(.accessory)
        // The window object is mid-callback; let it finish before it is dropped.
        DispatchQueue.main.async { [weak self] in self?.window = nil; self?.syncTimers() }
        log("slack whitelist window closed")
    }

    private func stripPressed(_ b: SlackStrip.Button) {
        switch b {
        case .refresh: request(.refresh)
        case .tryAgain: request(.tryAgain)
        case .turnOn: setLoadNames(true)   // the same path as the menu: asks first if the owner was never asked
        }
    }

    // MARK: Requests

    /// Asks the source for a list load (it applies the dedupe rules); a new request puts the names in "asked".
    private func request(_ reason: SlackListReason) {
        guard isOn else { return }
        let now = Date()
        if source.requestList(reason, namesLoadedAt: names.loadedAt, busy: names.isBusy, now: now) { names.requested(now: now) }
        syncTimers()
        render()
    }

    /// A Claude Code session appeared or went (main.swift calls this when the store's live records changed). A new one, with the names
    /// missing or old, asks for a load; with no session open an earlier request just waits and the first session's read serves it.
    func sessionsChanged() {
        guard isOn else { return }
        let now = live()
        let fresh = !now.subtracting(knownLive).isEmpty
        knownLive = now
        if fresh { request(.sessionStart) } else { render() }
    }

    /// The People box changed: the list reacts at once (results are for the text in the box only); Slack is asked after 600 ms of rest.
    private func peopleQueryChanged(_ text: String) {
        peopleQuery = text
        render()
        searchTimer?.invalidate()
        guard isOn else { searchTimer = nil; return }
        let t = Timer(timeInterval: SlackLoadLimits.askDebounce, repeats: false) { [weak self] _ in
            guard let self else { return }
            let q = normalizeSlackQuery(self.peopleQuery)
            // Saved people that match and were checked within a week are shown as they are; the link asks Slack.
            if !q.isEmpty, !slackAutoSearch(q: q, known: self.known, checked: self.checked, now: Date()) { return }
            self.sendSearch(.users, self.peopleQuery)
        }
        RunLoop.main.add(t, forMode: .common)
        searchTimer = t
    }

    /// "Search all of Slack" for the Channels filter text.
    private func searchOther() { sendSearch(.channels, filter) }

    /// "Search all of Slack" for the People text, however fresh the saved matches are.
    private func searchPeople() { sendSearch(.users, peopleQuery) }

    private func sendSearch(_ kind: SlackSearchKind, _ text: String) {
        guard isOn else { return }
        let q = normalizeSlackQuery(text)
        guard !q.isEmpty else { return }
        let existing = kind == .users ? names.peopleSearch : names.otherSearch
        if let existing, existing.q == q, existing.isPending { return }
        let now = Date()
        if names.reuseSearch(kind: kind, q: q, now: now) { render(); return }
        guard let seq = source.search(kind: kind, q: q, now: now) else { return }
        names.beginSearch(kind: kind, q: q, seq: seq, now: now)
        syncTimers()
        render()
    }

    // MARK: Clock

    /// The timers that should be running: the lease while the setting is on; the one-second clock while a request is waiting or the window is open.
    private func syncTimers() {
        if isOn, leaseTimer == nil {
            let t = Timer(timeInterval: SlackHarvestLimits.leaseTick, repeats: true) { [weak self] _ in self?.source.renew(now: Date()) }
            RunLoop.main.add(t, forMode: .common)
            leaseTimer = t
        } else if !isOn { leaseTimer?.invalidate(); leaseTimer = nil }
        let needClock = isOn && (window != nil || names.wantsPolling)
        if needClock, clock == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            clock = t
        } else if !needClock { clock?.invalidate(); clock = nil }
    }

    private func tick() {
        guard isOn else { syncTimers(); return }
        let now = Date()
        var listDone = false, searchDone = false
        var confirmed: [String: String] = [:]
        for update in source.poll(now: now) {
            let applied = names.apply(update, now: now)
            if applied.listFinished { source.ack(list: true, search: false) }
            if applied.searchFinished { source.ack(list: false, search: true) }
            listDone = listDone || applied.listDone
            searchDone = searchDone || applied.searchFinished
            if applied.listDone { confirm(names.list.names(of: .channel), into: &confirmed) }
            switch applied.searchAnswered {
            case .users: confirm(names.people.names(of: .person), into: &confirmed)
            case .channels: confirm(names.others.names(of: .channel), into: &confirmed)
            case nil: break
            }
        }
        names.tend(now: now, live: live())
        if listDone || searchDone { saveNames() }
        if !confirmed.isEmpty { stampChecked(confirmed, now: now) }
        syncTimers()
        render()
        onChange?()
    }

    // MARK: Render

    private func render() {
        guard let window else { return }
        window.render(SlackPickerModel.snapshot(SlackPickerInput(scope: scope, names: names, saved: saved, known: known, on: isOn, tab: tab, filter: filter, peopleQuery: peopleQuery, liveCount: live().count, now: Date())))
    }

    // MARK: Saved names

    /// Takes the picks from scope.json. A missing or unreadable file leaves them empty and not read.
    private func readPicks() {
        let read = readScope(home: home)
        scope = read ?? SlackScope(isOn: false, channels: [], people: [])
        picksRead = read != nil
    }

    /// Saves the names of the picked IDs that are held now (World marks the unpicked rows as left), then reads back what is saved.
    /// With the picks not read, or changed outside Jeb, it only reads back.
    private func saveNames() {
        guard let w = world() else { return }
        guard !scopeChangedOutside, let plan = SlackPickerModel.namesToSave(scope: picksRead ? scope : nil, names: names) else { refreshSaved(); return }
        w.syncSlackNames(picks: plan.picks, names: plan.names, now: Date())
        saved = w.slackNames()
        known = w.slackNames(includeLeft: true)
        checked = w.slackNameChecks()
    }

    private func confirm(_ found: [SlackName], into out: inout [String: String]) {
        for n in found { out[n.id] = n.name }
    }

    /// Slack just reported these names: a saved row gets its check time moved (and a new name, if it changed). Nothing new is saved.
    private func stampChecked(_ found: [String: String], now: Date) {
        guard let w = world() else { return }
        w.stampSlackNames(found, now: now)
        refreshSaved()
    }

    /// Reads the saved names back, and warms the known names (every person saved, picked or not) for instant search results.
    private func refreshSaved() {
        if let w = world() { saved = w.slackNames(); known = w.slackNames(includeLeft: true); checked = w.slackNameChecks() }
    }

    // MARK: Picks

    private func toggle(_ id: String) {
        let kind: SlackNameKind = id.hasPrefix("U") || id.hasPrefix("W") ? .person : .channel
        edit { SlackPickerModel.toggle($0, kind: kind, id: id) }
    }

    private func add(_ raw: String) {
        if edit({ SlackPickerModel.add($0, raw: raw) }) { window?.clearAddField() }
    }

    /// Applies an edit to the picks and saves them (only when the file's bytes would change). A refusal shows its message; a failed
    /// save puts the picks back and says so. True when the edit was kept.
    @discardableResult
    private func edit(_ change: (SlackScope) -> Result<SlackScope, SlackPickerError>) -> Bool {
        switch change(scope) {
        case .failure(let error):
            window?.showMessage(error.message)
            render()
            return false
        case .success(let next):
            let data = next.encode()
            if FileManager.default.contents(atPath: scopePath(home: home)) != data, !writeScope(next, home: home) {
                window?.showMessage("Couldn’t save picks")
                render()
                return false
            }
            scope = next
            picksRead = true
            scopeBytes = data
            scopeChangedOutside = false
            saveNames()
            window?.showMessage(nil)
            render()
            onChange?()
            return true
        }
    }
}
