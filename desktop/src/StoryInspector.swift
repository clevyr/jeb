// StoryInspector.swift: the dev-only story inspector (docs/design/story-engine.md chunk 3.14). A panel from the Dev menu shows the
// clock skew, the outage count, world.db's size, today's slots and asks, the canon and the currents. Plants are spoilers: hidden unless
// the Spoilers box is ticked (not saved). The model is pure and tested by run-inspector-test.sh (D4); the panel only draws its lines.
// The whole file is wrapped in #if JEB_DEV_BUILD, which only dev/run sets (build.sh JEB_DEV_BUILD=1, native
// builds only), so it compiles to nothing in every other build and a release binary carries none of it
// (dev/release/devscan.sh checks that).
#if JEB_DEV_BUILD
import AppKit
import JebSim

/// One `story_ask` row as the inspector shows it.
struct InspectorAsk {
    let id: String
    let slot: String
    let state: String
    let tries: Int
    let madeAt: Date
}

/// One entity's drawn sprite as the inspector shows it.
struct InspectorSprite {
    let id: String
    let name: String
    let w: Int, h: Int, frames: Int
    let hidden: Bool
}

/// Everything the inspector shows, read once per refresh.
struct InspectorInput {
    let now: Date
    let skew: TimeInterval
    let canon: CanonInspection
    let currents: String
    let asks: [InspectorAsk]
    let outageDays: Int
    let outageFlag: Bool
    let dbBytes: Int64
    let walBytes: Int64
    let todaySlots: [(slot: String, at: Date)]
    let nextSlot: Date?
    var sprites: [InspectorSprite] = []
    /// The next easter egg visit (chunk 3.16); shown only with spoilers on.
    var visit: EggVisit?
    /// world.db is over the soft limit (the wal is not counted).
    var overLimit: Bool { dbBytes > Int64(Limits.softWarnBytes) }
}

struct StoryInspectorModel {
    var input: InspectorInput
    var spoilers = false

    /// The text lines, dates in `calendar`'s time zone. Plants are listed only with spoilers on.
    func lines(calendar: Calendar) -> [String] {
        let i = input
        func stamp(_ d: Date) -> String {
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: d)
            return String(format: "%04d-%02d-%02d %02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
        }
        func clock(_ d: Date) -> String { String(stamp(d).suffix(5)) }
        var out = ["now \(stamp(i.now))  clock +\(String(format: "%.1f", i.skew / 3600))h",
                   "outage \(i.outageDays) day(s), flag \(i.outageFlag ? "on" : "off")",
                   "world.db \(i.dbBytes) bytes, wal \(i.walBytes) bytes"]
        if i.overLimit { out.append("warning: world.db is over the \(Limits.softWarnBytes / 1_048_576) MB soft limit") }
        let byslot = Dictionary(i.asks.map { ($0.slot, $0.state) }, uniquingKeysWith: { _, last in last })
        out.append("slots today: " + (i.todaySlots.isEmpty ? "none" : i.todaySlots.map { "\($0.slot) \(clock($0.at)) (\(byslot[$0.slot] ?? "-"))" }.joined(separator: ", ")))
        out.append("next slot " + (i.nextSlot.map(stamp) ?? "none"))
        out.append("asks today (\(i.asks.count))")
        out += i.asks.map { "  \($0.id) \($0.slot) \($0.state) tries \($0.tries) made \(clock($0.madeAt))" }
        out.append("entities (\(i.canon.entities.count))")
        out += i.canon.entities.map { e in
            "  \(e.id) \(e.name) (\(e.kind), \(e.role.rawValue)) \(e.state.rawValue)\(e.anchor ? " anchor" : "") days \(e.daysSeen) seen \(stamp(e.seenAt))"
        }
        out.append("sprites (\(i.sprites.count))")
        out += i.sprites.map { s in "  \(s.id) \(s.name) \(s.w)x\(s.h), \(s.frames) frame(s), \(s.hidden ? "hidden" : "shown")" }
        out.append("interpretations (\(i.canon.interpretations.count))")
        out += i.canon.interpretations.map { g in
            "  \(g.id) \(g.currentID) \(g.entityID ?? "-") \"\(g.gist)\" by \(g.author.rawValue) until \(stamp(g.expiresAt))"
        }
        if !spoilers {
            out.append("plants: hidden (spoilers off)")
        } else if i.canon.plants.isEmpty {
            out.append("plants: none")
        } else {
            out.append("plants (\(i.canon.plants.count))")
            out += i.canon.plants.map { p in
                "  \(p.id) \(p.kind) \(p.state.rawValue) target \(p.targetEntity ?? "-") due \(stamp(p.dueFrom)) to \(stamp(p.dueTo)) by \(p.author.rawValue) \(p.payload)"
            }
        }
        if spoilers { out.append("next visitor " + (i.visit.map { "\($0.name) \(stamp($0.start)) to \(clock($0.end))" } ?? "none")) }
        out.append("currents")
        out += i.currents.split(separator: "\n").map { "  " + $0 }
        return out
    }
}

/// The inspector window: monospaced text, a Spoilers box (memory only), Refresh, a sprite picker with its Hidden switch, and a 2-second
/// refresh while open.
final class StoryInspectorPanel: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private let text = NSTextView()
    private let spoilerBox: NSButton
    private let read: (Bool) -> InspectorInput?
    private let hide: (String, Bool) -> Void
    private let spritePicker = NSPopUpButton()
    private let hiddenBox = NSButton(checkboxWithTitle: "Hidden", target: nil, action: nil)
    private var sprites: [InspectorSprite] = []
    private var timer: Timer?

    /// `read(spoilers)` gathers the input (nil when the story driver has not started); `hide` sets one entity's sprite hidden or shown.
    init(read: @escaping (Bool) -> InspectorInput?, hide: @escaping (String, Bool) -> Void) {
        self.read = read
        self.hide = hide
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                        backing: .buffered, defer: false)
        spoilerBox = NSButton(checkboxWithTitle: "Spoilers", target: nil, action: nil)
        super.init()
        panel.title = "Story Inspector"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        spoilerBox.target = self; spoilerBox.action = #selector(refresh)
        let refreshButton = NSButton(title: "Refresh", target: self, action: #selector(refresh))
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        text.autoresizingMask = [.width]
        spritePicker.target = self; spritePicker.action = #selector(refresh)
        hiddenBox.target = self; hiddenBox.action = #selector(toggleSprite)
        let bar = NSStackView(views: [spoilerBox, refreshButton, spritePicker, hiddenBox])
        let stack = NSStackView(views: [bar, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = stack
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16)])
    }

    func show() {
        refresh()
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    @objc private func refresh() {
        let spoilers = spoilerBox.state == .on
        guard let input = read(spoilers) else { text.string = "The story driver has not started (no world yet)."; return }
        text.string = StoryInspectorModel(input: input, spoilers: spoilers).lines(calendar: .current).joined(separator: "\n")
        showSprites(input.sprites)
    }

    /// The picker keeps its choice across refreshes; with no sprites both controls are off.
    private func showSprites(_ now: [InspectorSprite]) {
        let chosen = spritePicker.selectedItem?.representedObject as? String
        if now.map(\.id) != sprites.map(\.id) {
            spritePicker.removeAllItems()
            for s in now {
                let item = NSMenuItem(title: "\(s.name) (\(s.id))", action: nil, keyEquivalent: "")
                item.representedObject = s.id
                spritePicker.menu?.addItem(item)
            }
            if let at = now.firstIndex(where: { $0.id == chosen }) { spritePicker.selectItem(at: at) }
        }
        sprites = now
        let selected = now.first { $0.id == spritePicker.selectedItem?.representedObject as? String }
        spritePicker.isEnabled = selected != nil
        hiddenBox.isEnabled = selected != nil
        hiddenBox.state = selected?.hidden == true ? .on : .off
    }

    @objc private func toggleSprite() {
        guard let id = spritePicker.selectedItem?.representedObject as? String else { return }
        hide(id, hiddenBox.state == .on)
        refresh()
    }

    func windowWillClose(_ notification: Notification) { timer?.invalidate(); timer = nil }
}
#endif
