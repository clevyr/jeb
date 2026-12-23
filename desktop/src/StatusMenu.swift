// The menu-bar item: Jeb's head (from the parsed art) and a small menu to manage
// the desktop. The app stays an accessory (no Dock icon). The menu is built each
// time it opens (menuNeedsUpdate), so nothing runs while it is closed.
// While a world.db migration runs the status line reads "Upgrading Jeb's data..." and every item is off (MigrationGate).
//
// "Check for Updates" starts the update agent of the install mode (jebHome/install-mode: release runs
// `jebctl follow`, dev the updater) with `launchctl kickstart`; the agents do the work and keep every gate.
// A click first writes jebHome/check-now (the agents skip the quiet wait for it). Above the item an info line: the last
// result from jebHome/update-status.json ("Up to date · 14:02", "Update failed: ..."), else the last release tag and when it
// was checked (release-state.json), or the build stamp. The item reads "Update in Progress — <phase> (i of n), <elapsed>"
// while that agent's lock is held (a check, a build or the watch after a swap), "Update taking longer than expected" after
// 30 min, "Checking for Updates…" for up to 60 s after a click until a status appears (then "Couldn't start the update"),
// and "Updates Paused" with jebHome/updates-paused. Both lines refresh every second while the menu is open (UpdateStatus.swift
// holds the pure logic). The whole block is left out when the agent's plist is not installed (JEB_LAUNCHAGENTS overrides ~/Library/LaunchAgents).
// A kickstart that finds no service (launchd dropped the agent) bootstraps the plist and retries (AgentHeal.swift); when
// that fails too, the info line says "Couldn't start the update — run jebctl doctor" at once.
//
// JEB_MENU_TEST=1 (testing only) also listens for the distributed notification
// "com.jeb.desktop.menu-test" whose object is a menu item's title: the item's
// action runs as if chosen, and the menu's state is logged. "status" only logs;
// "icon" writes the icon over light and dark backgrounds to JEB_MENU_TEST_DIR.

import AppKit
import JebSim

final class StatusMenu: NSObject, NSMenuDelegate {
    private let app: App
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var infoItem: NSMenuItem?
    private var checkItem: NSMenuItem?
    private var agent: (mode: String, label: String, lock: String)?
    private var clickedAt: Double?
    private var startProblem: String?      // the last click could not start the agent (AgentHeal); cleared by the next click
    private var refreshTimer: Timer?
    /// Shows one of every banner (main.swift wires it to the notifier).
    var onSample: (() -> Void)?
    private var menuOpen = false
    /// While a world.db migration runs (MigrationGate.swift): one status line, everything else off.
    private var gate: MigrationGate { MigrationGate(migrating: app.migrating) }

    init(app: App) {
        self.app = app
        super.init()
        menu.delegate = self
        // the migration can start before this menu exists (the first build reads app.migrating) or while it is open
        app.onMigratingChange = { [weak self] in self?.migrationChanged() }
        menu.autoenablesItems = false
        item.menu = menu
        setIcon(art: app.art)
        if env["JEB_MENU_TEST"] == "1" {
            DistributedNotificationCenter.default().addObserver(forName: .init("com.jeb.desktop.menu-test"), object: nil, queue: .main) { [weak self] note in
                self?.test(note.object as? String ?? "")
            }
            log("menu test hook on")
        }
    }

    /// Jeb's head, hat to beard: the top 20 rows of his idle sprite (the band's
    /// jebHead box, plus the rows a taller holiday variant adds), one point per art pixel, in his own colours. 1x and 2x
    /// bitmaps, both whole-number scaled, so it is crisp either way.
    func setIcon(art: Art) {
        guard let button = item.button else { return }
        let reps = [1, 2].compactMap { k in art.image("jeb-idle", rows: art.headRows("jeb-idle", 20), scale: k).map(NSBitmapImageRep.init(cgImage:)) }
        guard reps.count == 2 else {
            button.image = nil
            button.title = devMark(env: env).map { "Jeb \($0)" } ?? "Jeb"
            return
        }
        // Always 20 pt tall: a taller crop (a holiday costume) scales down to fit, width in proportion.
        let size = NSSize(width: 20 * Double(reps[0].pixelsWide) / Double(reps[0].pixelsHigh), height: 20)
        let image = NSImage(size: size)
        reps.forEach { $0.size = image.size; image.addRepresentation($0) }
        image.isTemplate = false
        button.image = image
        button.imageScaling = .scaleNone
        if let mark = devMark(env: env) {
            button.title = mark
            button.imagePosition = .imageLeft
            button.font = NSFont.monospacedSystemFont(ofSize: 9, weight: .bold)
            button.toolTip = "Jeb Desktop (dev)"
        } else {
            button.title = ""
            button.toolTip = "Jeb Desktop"
        }
    }

    // MARK: The menu, built on open

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: gate.statusLine(devStatusLine(statusLine(), env: env)), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(action(app.manualPause ? "Resume" : "Pause", #selector(togglePause)))

        let rates = NSMenu()
        for r in Rate.allCases {
            let entry = action(r.rawValue, #selector(chooseRate(_:)))
            entry.state = r == rate ? .on : .off
            entry.representedObject = r.rawValue
            rates.addItem(entry)
        }
        menu.addItem(submenu("Frame rate", rates))
        let broadcast = action("Broadcast Window", #selector(toggleBroadcast))
        broadcast.state = app.broadcast != nil ? .on : .off
        menu.addItem(broadcast)
        let follow = action("Follow the Action", #selector(toggleBroadcastFollow))
        follow.state = app.broadcastFollow ? .on : .off
        menu.addItem(follow)
        let prefs = NotifyPrefsFile.load()
        let notify = NSMenu()
        let updates = action("Updates", #selector(toggleNotifyUpdates))
        updates.state = prefs.updates ? .on : .off
        notify.addItem(updates)
        let holidays = action("Holiday Greetings", #selector(toggleNotifyHolidays))
        holidays.state = prefs.holidays ? .on : .off
        notify.addItem(holidays)
        let sound = action("Sound", #selector(toggleNotifySound))
        sound.state = prefs.sound ? .on : .off
        notify.addItem(sound)
        notify.addItem(.separator())
        notify.addItem(action("Show Sample Banners", #selector(showSampleBanners)))
        menu.addItem(submenu("Notifications", notify))
        // Features: the app's feature flags (flags.json, read by the mod), each with a tooltip saying what it does.
        let features = NSMenu()
        // a session whose Claude Code option is off shows the creative drops disabled
        let dropsOffInClaude = app.liveRecords.contains(where: { $0.dropsOff })
        let drops = action(dropsOffInClaude ? "Creative Drops (off in Claude Code)" : "Creative Drops", #selector(toggleCreativeDrops))
        drops.isEnabled = !dropsOffInClaude
        drops.state = !dropsOffInClaude && AppFlagsFile.load().creativeDrops ? .on : .off
        describe(drops, dropsOffInClaude
            ? "Off in Claude Code: turn it on with /plugin,\nJeb, Configure options, to use this switch."
            : "Weekday surprises at 9:00, 12:00 and 15:00, and a place\nfor each project. Up to 9 Haiku calls a day on your account.\nOff stops new ones; what's on the farm stays.")
        features.addItem(drops)
        features.addItem(.separator())
        let slack = NSMenu()
        let slackNames = action("Load names", #selector(toggleSlackNames))
        slackNames.state = (app.slackController?.loadingChecked ?? (AppFlagsFile.load().slackNames == true)) ? .on : .off
        describe(slackNames, "Jeb reads your Slack channel list through Claude Code's\nSlack connector, so the whitelist is ready when you open it.\nRead only. Names stay in memory; only picks are saved.")
        slack.addItem(slackNames)
        let whitelist = action("Whitelist…", #selector(openSlackWhitelist))
        whitelist.state = readScope(home: jebHome)?.isOn == true ? .on : .off
        describe(whitelist, app.slackController?.menuLine
            ?? "Count only the Slack channels and people you pick.\nOff counts every Slack call. Jeb never writes to Slack.")
        slack.addItem(whitelist)
        features.addItem(submenu("Slack", slack))
        menu.addItem(submenu("Features", features))
        #if JEB_DEV_BUILD
        if devMark(env: env) != nil { menu.addItem(submenu("Dev", devMenu())) }
        #endif

        menu.addItem(.separator())
        agent = updateAgent()
        infoItem = nil
        checkItem = nil
        if let agent = agent {
            let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            let check = action("Check for Updates", #selector(checkForUpdates))
            check.representedObject = agent.label
            menu.addItem(check)
            menu.addItem(.separator())
            infoItem = info
            checkItem = check
            refreshUpdateItems()
        }
        menu.addItem(action("Reload art", #selector(reloadArt)))
        menu.addItem(action("Save Screenshot", #selector(saveScreenshot)))
        menu.addItem(action("New world...", #selector(newWorld)))
        menu.addItem(action("Restart", #selector(restart)))
        menu.addItem(.separator())
        menu.addItem(action("Quit Jeb Desktop", #selector(quit)))
        if gate.migrating { disableAll(menu) }
    }

    /// Every item but the status line (the first) off, submenus included, so none can be opened.
    private func disableAll(_ m: NSMenu) {
        for (i, entry) in m.items.enumerated() where !(m === menu && i == 0) {
            entry.isEnabled = gate.enabled(entry.isEnabled)
            if let sub = entry.submenu { disableAll(sub) }
        }
    }

    /// The migration started or ended. An open menu shows stale items, so close it; the next open is built from the new state.
    private func migrationChanged() {
        if menuOpen { menu.cancelTracking() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        refreshTimer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refreshUpdateItems() }
        RunLoop.main.add(t, forMode: .common)       // .common includes event tracking: the menu is open
        refreshTimer = t
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        entry.target = self
        return entry
    }

    /// Shows what an item does in small grey lines under its title (a status-bar menu of a background app does not
    /// reliably show tooltips), and as its tooltip too. The title itself is kept for the menu test hook and accessibility.
    private func describe(_ entry: NSMenuItem, _ text: String) {
        entry.toolTip = text.replacingOccurrences(of: "\n", with: " ")
        let title = NSMutableAttributedString(string: entry.title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        title.append(NSAttributedString(string: "\n" + text, attributes: [
            .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        entry.attributedTitle = title
    }

    private func submenu(_ title: String, _ sub: NSMenu) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.submenu = sub
        return entry
    }

    private func statusLine() -> String {
        if let reason = app.pauseReason { return "Paused — \(reason)" }
        return rate == .adaptive ? "Running · up to \(calmFps) fps calm, \(fps) passing (adaptive)" : "Running · up to \(fps) fps"
    }

    // MARK: Updates

    /// The install mode's update agent, or nil when its plist is not installed (a dev/run instance).
    private func updateAgent() -> (mode: String, label: String, lock: String)? {
        let mode = ((try? String(contentsOfFile: jebHome + "/install-mode", encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let release = mode == "release"
        let label = release ? "com.jeb.desktop.release" : "com.jeb.desktop.update"
        let agents = env["JEB_LAUNCHAGENTS"] ?? NSHomeDirectory() + "/Library/LaunchAgents"
        guard FileManager.default.fileExists(atPath: "\(agents)/\(label).plist") else { return nil }
        return (release ? "release" : "dev", label, release ? "release.lock" : "updater.lock")
    }

    /// Re-derives the info and action lines in place (the open menu is never rebuilt).
    private func refreshUpdateItems() {
        guard let agent = agent, let info = infoItem, let check = checkItem else { return }
        let status = (try? Data(contentsOf: URL(fileURLWithPath: jebHome + "/update-status.json"))).flatMap(UpdateStatus.parse)
        let lines = UpdateText.lines(status: status, lockHeld: lockHeld(jebHome + "/" + agent.lock), paused: FileManager.default.fileExists(atPath: jebHome + "/updates-paused"),
                                     clickedAt: clickedAt, now: Date().timeIntervalSince1970)
        info.title = startProblem ?? lines.info ?? updateInfoLine(agent.mode)
        check.title = lines.action
        check.isEnabled = gate.enabled(lines.enabled)
    }

    private func updateInfoLine(_ mode: String) -> String {
        guard mode == "release" else { return "Dev build \(buildStamp)" }
        let state = (try? Data(contentsOf: URL(fileURLWithPath: jebHome + "/release-state.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let last = state?["last"] as? [String: Any]
        let tag = last?["result"] as? String == "ok" ? last?["tag"] as? String : nil
        var line = "Version \(tag ?? "unknown")"
        if let checked = (state?["checked"] as? NSNumber)?.doubleValue {
            let minutes = max(0, Int((Date().timeIntervalSince1970 - checked) / 60))
            line += " · checked " + (minutes < 1 ? "just now" : minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago")
        }
        return line
    }

    /// True when another process holds the lock (a non-blocking flock, released at once; a missing file is not held).
    private func lockHeld(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    // MARK: Actions

    @objc private func checkForUpdates(_ sender: NSMenuItem) {
        guard gate.actionsAllowed else { return }
        guard let label = sender.representedObject as? String else { return }
        let target = "gui/\(getuid())/\(label)"
        log("menu: check for updates (\(label))")
        clickedAt = Date().timeIntervalSince1970
        FileManager.default.createFile(atPath: jebHome + "/check-now", contents: nil, attributes: [.posixPermissions: 0o600])       // the agents skip the quiet wait for it
        startProblem = nil
        if AgentHeal.dryRun {
            log("menu: would kickstart \(target)")
            return
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["kickstart", target]
        task.terminationHandler = { [weak self] p in
            log("menu: kickstart \(target) exited \(p.terminationStatus)")
            guard p.terminationStatus != 0 else { return }
            // launchd may have dropped the agent (plist still installed): load it again and retry, else say so
            AgentHeal.afterKickstart(label: label) { line in
                self?.clickedAt = nil
                self?.startProblem = line
                self?.refreshUpdateItems()
            }
        }
        do { try task.run() } catch { log("menu: kickstart failed: \(error)") }
    }

    @objc private func toggleBroadcast() {
        guard gate.actionsAllowed else { return }
        app.toggleBroadcast()
    }

    @objc private func toggleBroadcastFollow() {
        guard gate.actionsAllowed else { return }
        app.broadcastFollow.toggle()
    }

    @objc private func toggleNotifyUpdates() {
        guard gate.actionsAllowed else { return }
        NotifyPrefsFile.update { $0.updates.toggle() }
        log("menu: update notifications \(NotifyPrefsFile.load().updates ? "on" : "off")")
    }

    @objc private func toggleNotifyHolidays() {
        guard gate.actionsAllowed else { return }
        NotifyPrefsFile.update { $0.holidays.toggle() }
        log("menu: holiday greetings \(NotifyPrefsFile.load().holidays ? "on" : "off")")
    }

    @objc private func toggleNotifySound() {
        guard gate.actionsAllowed else { return }
        NotifyPrefsFile.update { $0.sound.toggle() }
        log("menu: banner sound \(NotifyPrefsFile.load().sound ? "on" : "off")")
    }

    @objc private func toggleCreativeDrops() {
        guard gate.actionsAllowed else { return }
        AppFlagsFile.update { $0.creativeDrops.toggle() }
        log("menu: creative drops \(AppFlagsFile.load().creativeDrops ? "on" : "off")")
    }

    /// Features › Slack › Load names: turns the lasting setting off, or on (asking once, the first time, if the owner was never asked).
    @objc private func toggleSlackNames() {
        guard gate.actionsAllowed else { return }
        app.slackWhitelist.toggleLoading()
    }

    /// Features › Slack › Whitelist…: opens the Slack Whitelist window straight away (the first time ever it asks the one "Load Slack names?" question first).
    @objc private func openSlackWhitelist() {
        guard gate.actionsAllowed else { return }
        app.slackWhitelist.openFromMenu()
    }

    @objc private func showSampleBanners() {
        guard gate.actionsAllowed else { return }
        log("menu: sample banners")
        onSample?()
    }

    @objc private func togglePause() {
        guard gate.actionsAllowed else { return }
        app.manualPause.toggle()
        log(app.manualPause ? "menu: paused" : "menu: resumed")
    }

    @objc private func chooseRate(_ sender: NSMenuItem) {
        guard gate.actionsAllowed else { return }
        guard let value = sender.representedObject as? String, let r = Rate(rawValue: value) else { return }
        rate = r
        app.applyRateToViews()
        log("menu: frame rate \(r.rawValue) (\(fps) moving, \(calmFps) calm)")
    }

    @objc private func reloadArt() {
        guard gate.actionsAllowed else { return }
        if app.artSource.reload() { app.useNewArt(); log("menu: art reloaded") } else { log("menu: art not reloaded (see above)") }
    }

    @objc private func saveScreenshot() {
        guard gate.actionsAllowed else { return }
        do {
            let paths = try app.screenshots()
            log("menu: screenshot saved \(paths.count) file(s)")
            if let last = paths.last { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: last)]) }
        } catch { log("menu: screenshot failed: \(error)") }
    }

    /// New world...: asks first (Cancel is the default button), then World.newWorld() backs up and clears the story; Slack names and the farm stay.
    @objc private func newWorld() {
        guard gate.actionsAllowed else { return }
        let alert = NSAlert()
        alert.messageText = "Start a new world?"
        alert.informativeText = "Jeb's townsfolk and story are cleared. Slack names and the farm are kept."
        alert.addButton(withTitle: "Cancel")      // the first button is the default
        alert.addButton(withTitle: "New World")
        guard alert.runModal() == .alertSecondButtonReturn else { log("menu: new world cancelled"); return }
        guard let world else { log("menu: new world not started (no world store)"); return }
        let result = world.newWorld()
        if case .done = result {   // drops what the sim and the driver still hold from the old story
            attachWorldCanon(world)
            storyDirector?.newWorld()
        }
        world.writeViewNow()
        switch result {
        case .done(let epoch, let backup):
            log("menu: new world, epoch \(epoch), backup \(backup)")
            #if JEB_DEV_BUILD
            devResetSkew(world)
            #endif
        case .notDone(let reason): log("menu: new world not started: \(reason)")
        }
    }

    #if JEB_DEV_BUILD
    private var inspector: StoryInspectorPanel?
    private var simCompare: SimComparePanel?

    /// The Dev submenu (dev builds only): the time skip (main.swift devTimeSkip) and how far the sim clock runs ahead.
    private func devMenu() -> NSMenu {
        let dev = NSMenu()
        let skew = (simClock as? SystemSimClock)?.skew ?? 0
        let line = NSMenuItem(title: String(format: "Clock +%.1fh", skew / 3600), action: nil, keyEquivalent: "")
        line.isEnabled = false
        dev.addItem(line)
        for (title, tag) in [("Skip 1 Hour", "1h"), ("Skip 3 Hours", "3h"), ("Skip to Next Slot", "slot"), ("Skip to Next Morning", "morning")] {
            let entry = action(title, #selector(devSkip(_:)))
            entry.representedObject = tag
            dev.addItem(entry)
        }
        dev.addItem(.separator())
        dev.addItem(action("Story Inspector…", #selector(openInspector)))
        dev.addItem(action("What Changed in the Sim…", #selector(openSimCompare)))
        return dev
    }

    /// Opens the dev story inspector (StoryInspector.swift), kept for the menu's life.
    @objc private func openInspector() {
        if inspector == nil {
            inspector = StoryInspectorPanel(read: { spoilers in
                storyDirector?.inspectorInput(spoilers: spoilers, skew: (simClock as? SystemSimClock)?.skew ?? 0, home: jebHome)
            }, hide: { storyDirector?.setSpriteHidden(entity: $0, $1) })
        }
        inspector?.show()
    }

    /// Opens the sim comparison (SimComparePanel.swift), kept for the menu's life. It plays its own sim and never touches the running one.
    @objc private func openSimCompare() {
        if simCompare == nil { simCompare = SimComparePanel(baseline: SimBaseline(home: jebHome)) }
        simCompare?.show()
    }

    @objc private func devSkip(_ sender: NSMenuItem) {
        guard gate.actionsAllowed else { return }
        switch sender.representedObject as? String {
        case "1h": devTimeSkip(.hours(1))
        case "3h": devTimeSkip(.hours(3))
        case "slot": devTimeSkip(.nextSlot)
        case "morning": devTimeSkip(.nextMorning)
        default: break
        }
    }

    /// After New world in a dev build: the skew goes back to 0 with a restart, after the outage count (dated on the skewed clock) is
    /// dropped, so nothing in the world is left dated ahead of the wall clock. New world already emptied story_ask.
    private func devResetSkew(_ world: World) {
        guard devMark(env: env) != nil, let clock = simClock as? SystemSimClock, clock.skew > 0 else { return }
        try? world.withStory { s in try s.deleteMeta("outage_days"); try s.deleteMeta("outage_last") }
        guard DevSkew.reset(home: jebHome) else { log("dev: the time skew could not be reset"); return }
        app.startSuccessor(because: "dev: new world resets the time skew")
    }
    #endif

    @objc private func restart() {
        guard gate.actionsAllowed else { return }
        app.startSuccessor(because: "menu: restart")
    }

    @objc private func quit() {
        guard gate.actionsAllowed else { return }
        log("menu: quit")
        writeQuitMarker() // the watchdog starts nothing until a login or `jebctl start` clears it
        requestShutdown(reason: .appQuit) // exit 0: a launch agent with KeepAlive SuccessfulExit=false leaves it quit
    }

    // MARK: Testing

    private func test(_ title: String) {
        menuNeedsUpdate(menu)
        func describe(_ m: NSMenu, _ indent: String = "") -> [String] {
            m.items.flatMap { i -> [String] in
                guard !i.isSeparatorItem else { return [] }
                return ["\(indent)\(i.state == .on ? "✓ " : "")\(i.title)\(i.isEnabled ? "" : " (disabled)")"] + (i.submenu.map { describe($0, indent + "  ") } ?? [])
            }
        }
        log("menu test: \(describe(menu).joined(separator: " | "))")
        log("menu test: item visible \(item.isVisible), button frame on screen \(item.button?.window.map { NSStringFromRect($0.frame) } ?? "none")")
        if title == "icon", let dir = env["JEB_MENU_TEST_DIR"], let image = item.button?.image {
            for (name, colour) in [("light", NSColor(white: 0.93, alpha: 1)), ("dark", NSColor(white: 0.16, alpha: 1))] {
                let out = NSImage(size: NSSize(width: 60, height: 24))
                out.lockFocus()
                colour.setFill()
                NSRect(x: 0, y: 0, width: 60, height: 24).fill()
                NSGraphicsContext.current?.imageInterpolation = .none
                image.draw(in: NSRect(x: 20, y: 2, width: 20, height: 20))
                out.unlockFocus()
                if let tiff = out.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: "\(dir)/icon-\(name).png"))
                }
            }
            log("menu test: icon written")
            return
        }
        func find(_ m: NSMenu) -> NSMenuItem? {
            for i in m.items {
                if i.title == title { return i }
                if let hit = i.submenu.flatMap(find) { return hit }
            }
            return nil
        }
        guard let hit = find(menu), let selector = hit.action else { return }
        NSApp.sendAction(selector, to: hit.target, from: hit)
    }
}
