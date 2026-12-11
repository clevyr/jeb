// The Slack Whitelist window (docs/design/connectors.md, 3.17 and 3.18): a plain titled window with the pixel look inside, drawn like the
// approved mock: Jeb and the switches on top, two tabs (Channels, People) with their counts and "picked of 50" badges, a status strip with
// the three-square loader and its Refresh / Try again / Turn on button, one search box per tab (Channels filters at once; People searches
// Slack after 600 ms of rest, which the controller times), and a list of sections, rows, notes, loaders and the "Search all of Slack" link.
// It holds no logic: `render` draws a SlackPickerSnapshot (SlackPickerModel.swift) and every click, keystroke or window change goes out
// through a callback. The window never calls Slack itself. A re-render keeps each list's scroll position and the search fields' focus and
// text, so a reload while filtering moves nothing.

import AppKit

private enum PickerColor {
    static let amberDot = PixelStyle.hex(0xa06e3c)
    static let red = PixelStyle.hex(0xa83a2a)
    static let amberFull = PixelStyle.hex(0xd9a030)
    static let stripBg = PixelStyle.hex(0xf0e4c4)
}

// MARK: Loader

/// The three squares that take turns lighting up (0.3 s a step) while Claude Code works. Runs its timer only while it is on screen.
final class PixelLoader: NSView {
    private var step = 0
    private var timer: Timer?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 21, height: 5) }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 21, height: 5))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 21).isActive = true
        heightAnchor.constraint(equalToConstant: 5).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self, !self.isHiddenOrHasHiddenAncestor else { return }
            self.step = (self.step + 1) % 3
            self.needsDisplay = true
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    deinit { timer?.invalidate() }

    override func draw(_ dirtyRect: NSRect) {
        for i in 0..<3 {
            (i == step ? PixelStyle.green : PixelStyle.green.withAlphaComponent(0.25)).setFill()
            NSRect(x: CGFloat(i) * 8, y: 0, width: 5, height: 5).fill()
        }
    }

    override func isAccessibilityElement() -> Bool { false }
}

// MARK: List

private final class PickerTable: NSTableView {
    var onSpace: ((Int) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        refreshSelection()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        refreshSelection()
        return super.resignFirstResponder()
    }

    private func refreshSelection() {
        for i in selectedRowIndexes { rowView(atRow: i, makeIfNecessary: false)?.needsDisplay = true }
    }

    override func keyDown(with event: NSEvent) {
        if event.characters == " ", selectedRow >= 0 { onSpace?(selectedRow) } else { super.keyDown(with: event) }
    }
}

/// Draws only the keyboard selection (a green 2 px outline while the list has focus); the cell paints the row.
private final class PickerRowView: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {
        guard let table = superview, window?.firstResponder === table else { return }
        PixelStyle.green.setFill()
        let t = PixelStyle.border
        NSRect(x: 0, y: 0, width: bounds.width, height: t).fill()
        NSRect(x: 0, y: bounds.height - t, width: bounds.width, height: t).fill()
        NSRect(x: 0, y: 0, width: t, height: bounds.height).fill()
        NSRect(x: bounds.width - t, y: 0, width: t, height: bounds.height).fill()
    }
}

/// One line of a list, whatever its kind: a section head, a pick row, a note, a loader, a message block or the search link.
private final class PickerItemCell: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("slack-picker-item")
    static let rowHeight: CGFloat = 28
    private static let small = PixelStyle.font(11)
    private static let smallBold = PixelStyle.font(12, bold: true)

    private let box = PixelCheckbox()
    private let name = PixelStyle.label(size: 12)
    private let tagLabel = PixelStyle.label(size: 11, color: PixelStyle.muted)
    private let idLabel = PixelStyle.label(size: 11, color: PixelStyle.woodDark)
    private let text = PixelStyle.label(size: 11)
    private let sub = PixelStyle.label(size: 11, color: PixelStyle.woodDark)
    private let loader = PixelLoader()
    private var item: SlackItem = .note("")
    var onToggle: (() -> Void)?
    var onLink: (() -> Void)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = PickerItemCell.identifier
        for v in [box, name, tagLabel, idLabel, text, sub, loader] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = true; addSubview(v) }
        for l in [name, tagLabel, idLabel] { l.lineBreakMode = .byClipping }
        name.lineBreakMode = .byTruncatingTail
        for l in [text, sub] { l.maximumNumberOfLines = 0; l.lineBreakMode = .byWordWrapping }
        box.onPress = { [weak self] in self?.onToggle?() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Height

    private static func wrapped(_ s: String, _ font: NSFont, width: CGFloat) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let r = (s as NSString).boundingRect(with: NSSize(width: max(40, width), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], attributes: [.font: font])
        return max(15, ceil(r.height))
    }

    static func height(of item: SlackItem, width: CGFloat) -> CGFloat {
        switch item {
        case .head: return 24
        case .row: return rowHeight
        case .note(let t): return wrapped(t, small, width: width - 20) + 20
        case .load(let a, let b): return wrapped(a, small, width: width - 53) + wrapped(b, small, width: width - 53) + 24
        case .message(let a, let b): return wrapped(a, smallBold, width: width - 24) + (b.isEmpty ? 0 : wrapped(b, small, width: width - 24) + 6) + 24
        case .link(let t): return wrapped(t, smallBold, width: width - 20) + 20
        }
    }

    // MARK: Configure

    func configure(_ item: SlackItem) {
        self.item = item
        for v in [box, name, tagLabel, idLabel, text, sub, loader] as [NSView] { v.isHidden = true }
        switch item {
        case .head(let t):
            set(text, t, font: PixelStyle.font(11, bold: true), color: PixelStyle.woodDark)
        case .row(let r):
            box.isHidden = false; name.isHidden = false; idLabel.isHidden = false; tagLabel.isHidden = r.tag.isEmpty
            box.isOn = r.picked
            box.isEnabled = r.enabled
            box.label = "Pick " + (r.named ? r.label : r.id)
            name.stringValue = r.label
            name.textColor = !r.named || !r.enabled ? PixelStyle.woodDark : PixelStyle.ink
            tagLabel.stringValue = r.tag
            idLabel.stringValue = r.id
        case .note(let t):
            set(text, t, font: PickerItemCell.small, color: PixelStyle.woodDark)
        case .load(let a, let b):
            loader.isHidden = false
            set(text, a, font: PickerItemCell.small, color: PixelStyle.ink)
            set(sub, b, font: PickerItemCell.small, color: PixelStyle.woodDark)
        case .message(let a, let b):
            set(text, a, font: PickerItemCell.smallBold, color: PixelStyle.ink)
            set(sub, b, font: PickerItemCell.small, color: PixelStyle.woodDark)
            sub.isHidden = b.isEmpty
        case .link(let t):
            set(text, t, font: PickerItemCell.smallBold, color: PixelStyle.green)
        }
        needsLayout = true
        needsDisplay = true
    }

    private func set(_ l: NSTextField, _ s: String, font: NSFont, color: NSColor) {
        l.isHidden = false
        l.stringValue = s
        l.font = font
        l.textColor = color
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        switch item {
        case .head:
            text.frame = NSRect(x: 10, y: (h - 15) / 2 + 1, width: w - 20, height: 15)
        case .row:
            let boxSize = box.intrinsicContentSize
            box.frame = NSRect(x: 10 - PixelStyle.ring, y: (h - boxSize.height) / 2, width: boxSize.width, height: boxSize.height)
            let lh = ceil(name.intrinsicContentSize.height)
            let idW = ceil(idLabel.intrinsicContentSize.width) + 2
            idLabel.frame = NSRect(x: w - 10 - idW, y: (h - lh) / 2, width: idW, height: lh)
            var right = idLabel.frame.minX - 10
            if !tagLabel.isHidden {
                let tw = ceil(tagLabel.intrinsicContentSize.width) + 2
                tagLabel.frame = NSRect(x: right - tw, y: (h - lh) / 2, width: tw, height: lh)
                right = tagLabel.frame.minX - 10
            }
            let nameX: CGFloat = 10 + PixelCheckbox.box + 10
            name.frame = NSRect(x: nameX, y: (h - lh) / 2, width: max(0, right - nameX), height: lh)
        case .note(let t):
            text.frame = NSRect(x: 10, y: 10, width: w - 20, height: PickerItemCell.wrapped(t, PickerItemCell.small, width: w - 20))
        case .load(let a, let b):
            loader.frame = NSRect(x: 10, y: 15, width: 21, height: 5)
            let tw = w - 53
            let ah = PickerItemCell.wrapped(a, PickerItemCell.small, width: tw)
            text.frame = NSRect(x: 43, y: 12, width: tw, height: ah)
            sub.frame = NSRect(x: 43, y: 12 + ah, width: tw, height: PickerItemCell.wrapped(b, PickerItemCell.small, width: tw))
        case .message(let a, let b):
            let tw = w - 24
            let ah = PickerItemCell.wrapped(a, PickerItemCell.smallBold, width: tw)
            text.frame = NSRect(x: 12, y: 12, width: tw, height: ah)
            sub.frame = NSRect(x: 12, y: 18 + ah, width: tw, height: b.isEmpty ? 0 : PickerItemCell.wrapped(b, PickerItemCell.small, width: tw))
        case .link(let t):
            text.frame = NSRect(x: 10, y: 10, width: w - 20, height: PickerItemCell.wrapped(t, PickerItemCell.smallBold, width: w - 20))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        switch item {
        case .row(let r):
            (r.picked ? PixelStyle.picked : PixelStyle.fieldBg).setFill()
            bounds.fill()
            PixelStyle.rowRule.setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        case .head:
            PixelStyle.cream.setFill()
            bounds.fill()
            PixelStyle.rowRule.setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        case .load:
            PixelStyle.hex(0xf7f0dc).setFill()
            bounds.fill()
            PixelStyle.rowRule.setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        case .message, .note, .link:
            PixelStyle.fieldBg.setFill()
            bounds.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        switch item {
        case .row: onToggle?()      // a refused pick (past 50) shows the cap message
        case .link: onLink?()
        default: super.mouseDown(with: event)
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool {
        if case .link = item { return true }
        return false
    }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { text.stringValue }
    override func accessibilityPerformPress() -> Bool {
        if case .link = item { onLink?(); return true }
        return false
    }
}

/// One tab's list: a table of items in a scroll view. Keeps its scroll position and keyboard selection across a reload.
private final class ItemList: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = PickerTable()
    private let scroll = NSScrollView()
    private var items: [SlackItem] = []
    var onToggle: ((String) -> Void)?
    var onLink: (() -> Void)?

    var tableView: NSView { table }

    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.intercellSpacing = .zero
        table.backgroundColor = PixelStyle.fieldBg
        table.gridStyleMask = []
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.onSpace = { [weak self] row in
            guard let self, self.items.indices.contains(row), case .row(let r) = self.items[row] else { return }
            self.onToggle?(r.id)
        }
        table.setAccessibilityLabel(title)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = PixelStyle.fieldBg
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func key(_ item: SlackItem) -> String {
        switch item {
        case .row(let r): return "row:" + r.id
        case .head(let t): return "head:" + t
        default: return "other:\(item)"
        }
    }

    func render(_ next: [SlackItem]) {
        guard next != items else { return }
        let keep = table.selectedRow >= 0 && items.indices.contains(table.selectedRow) ? key(items[table.selectedRow]) : nil
        items = next
        let clip = scroll.contentView
        let y = clip.bounds.origin.y
        table.reloadData()
        if let keep, let at = next.firstIndex(where: { key($0) == keep }) { table.selectRowIndexes([at], byExtendingSelection: false) }
        let limit = max(0, table.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: min(y, limit)))
        scroll.reflectScrolledClipView(clip)
    }

    private var width: CGFloat { scroll.contentSize.width > 100 ? scroll.contentSize.width : 700 }
    private var laidWidth: CGFloat = 0

    /// The window resizes: a wrapped note's height depends on the width, so the rows are measured again when it changes.
    override func layout() {
        super.layout()
        let w = scroll.contentSize.width
        guard abs(w - laidWidth) > 0.5 else { return }
        laidWidth = w
        if !items.isEmpty { table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count)) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        items.indices.contains(row) ? PickerItemCell.height(of: items[row], width: width) : PickerItemCell.rowHeight
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let cell = (tableView.makeView(withIdentifier: PickerItemCell.identifier, owner: nil) as? PickerItemCell)
            ?? PickerItemCell(frame: NSRect(x: 0, y: 0, width: tableView.bounds.width, height: PickerItemCell.rowHeight))
        let item = items[row]
        cell.configure(item)
        cell.onToggle = { [weak self] in if case .row(let r) = item { self?.onToggle?(r.id) } }
        cell.onLink = { [weak self] in self?.onLink?() }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PickerRowView() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if items.indices.contains(row), case .row = items[row] { return true }
        return false
    }
}

// MARK: Tabs and strip

/// A tab: its title, the count in grey and the "picked of 50" badge. The selected tab is the panel's colour and open at the bottom.
private final class PickerTab: PixelPressable, NSViewToolTipOwner {
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String { SlackPickerModel.tipBadge }
    var title = "" { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var count = "" { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var badge = "0/50" { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var picked = false { didSet { needsDisplay = true } }
    var full = false { didSet { needsDisplay = true } }
    var selected = false { didSet { needsDisplay = true } }
    private let bold = PixelStyle.font(12, bold: true)
    private let plain = PixelStyle.font(12)
    private let small = PixelStyle.font(11, bold: true)

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 14 + PixelStyle.textWidth(title, bold) + (count.isEmpty ? 0 : 6 + PixelStyle.textWidth(count, plain)) + 8 + PixelStyle.textWidth(badge, small) + 10 + 14 + 2 * PixelStyle.ring,
               height: 32 + PixelStyle.ring)
    }

    /// Where the badge is drawn (the tooltip's area too).
    private func badgeFrame() -> NSRect {
        let r = NSRect(x: PixelStyle.ring, y: PixelStyle.ring, width: bounds.width - 2 * PixelStyle.ring, height: bounds.height - PixelStyle.ring)
        var x = r.minX + 14 + PixelStyle.textWidth(title, bold)
        if !count.isEmpty { x += 6 + PixelStyle.textWidth(count, plain) }
        x += 8
        let mid = r.minY + (r.height - 2) / 2
        return NSRect(x: x, y: mid - 8, width: PixelStyle.textWidth(badge, small) + 10, height: 16)
    }

    override func layout() {
        super.layout()
        removeAllToolTips()
        addToolTip(badgeFrame(), owner: self, userData: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = NSRect(x: PixelStyle.ring, y: PixelStyle.ring, width: bounds.width - 2 * PixelStyle.ring, height: bounds.height - PixelStyle.ring)
        drawFocusRing(around: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 2))
        PixelStyle.box(r, fill: selected ? PixelStyle.fieldBg : PixelStyle.switchOff, border: PixelStyle.ink)
        if selected {   // opens into the panel: no line along the bottom
            PixelStyle.fieldBg.setFill()
            NSRect(x: r.minX + PixelStyle.border, y: r.maxY - PixelStyle.border, width: r.width - 2 * PixelStyle.border, height: PixelStyle.border).fill()
        }
        var x = r.minX + 14
        let mid = r.minY + (r.height - 2) / 2
        func draw(_ s: String, _ font: NSFont, _ color: NSColor) {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (s as NSString).size(withAttributes: attrs)
            (s as NSString).draw(at: NSPoint(x: x, y: mid - size.height / 2), withAttributes: attrs)
            x += size.width
        }
        draw(title, bold, PixelStyle.ink)
        if !count.isEmpty { x += 6; draw(count, plain, PixelStyle.woodDark) }
        x += 8
        let bw = PixelStyle.textWidth(badge, small) + 10
        let badgeRect = NSRect(x: x, y: mid - 8, width: bw, height: 16)
        PixelStyle.box(badgeRect, fill: full ? PickerColor.amberFull : (picked ? PixelStyle.green : PixelStyle.fieldBg), border: PixelStyle.ink)
        let ink = full ? PixelStyle.ink : (picked ? PixelStyle.cream : PixelStyle.woodDark)
        let attrs: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: ink]
        let size = (badge as NSString).size(withAttributes: attrs)
        (badge as NSString).draw(at: NSPoint(x: badgeRect.midX - size.width / 2, y: badgeRect.midY - size.height / 2), withAttributes: attrs)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityHelp() -> String? { SlackPickerModel.tipBadge }
    override func accessibilityLabel() -> String? { title + (count.isEmpty ? "" : " " + count) + ", " + badge.replacingOccurrences(of: "/", with: " of ") + " picked" }
    override func accessibilityValue() -> Any? { selected ? 1 : 0 }
}

/// The status strip: loader or dot, bold title, detail, and the button at the right.
private final class PickerStrip: NSView {
    private let dot = PixelSwatch(color: PixelStyle.green, size: 8)
    private let loader = PixelLoader()
    private let title = PixelStyle.label(size: 11, bold: true)
    private let detail = PixelStyle.label(size: 11, color: PixelStyle.woodDark)
    private let button = PixelButton(title: "Refresh", padX: 10)
    var onButton: ((SlackStrip.Button) -> Void)?
    private var current: SlackStrip.Button?

    var buttonView: NSView { button }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        detail.lineBreakMode = .byTruncatingTail
        title.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        title.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(250), for: .horizontal)
        let gap = NSView()
        gap.translatesAutoresizingMaskIntoConstraints = false
        gap.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let row = NSStackView(views: [dot, loader, title, detail, gap, button])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 38),
        ])
        button.onPress = { [weak self] in if let b = self?.current { self?.onButton?(b) } }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func render(_ s: SlackStrip) {
        dot.isHidden = s.loader
        loader.isHidden = !s.loader
        switch s.dot {
        case .green: dot.color = PixelStyle.green
        case .amber: dot.color = PickerColor.amberDot
        case .red: dot.color = PickerColor.red
        case .muted: dot.color = PixelStyle.muted
        }
        title.stringValue = s.title
        detail.stringValue = s.detail
        detail.isHidden = s.detail.isEmpty
        current = s.button
        button.isHidden = s.button == nil
        switch s.button {
        case .refresh(let enabled)?: button.title = "Refresh"; button.style = .plain; button.isEnabled = enabled
        case .tryAgain?: button.title = "Try again"; button.style = .plain; button.isEnabled = true
        case .turnOn?: button.title = "Turn on"; button.style = .go; button.isEnabled = true
        case nil: break
        }
        // A tooltip on the button itself (a "?" would crowd the strip); only Refresh has one.
        if case .refresh? = s.button { button.toolTip = SlackPickerModel.tipRefresh } else { button.toolTip = nil }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        PickerColor.stripBg.setFill()
        bounds.fill()
        PixelStyle.divider.setFill()
        NSRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2).fill()
    }
}

// MARK: Window

final class SlackPickerWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow

    var onClose: (() -> Void)?
    var onTab: ((SlackTab) -> Void)?
    var onFilter: ((String) -> Void)?
    var onPeopleQuery: ((String) -> Void)?
    var onSearchOther: (() -> Void)?
    var onSearchPeople: (() -> Void)?
    var onToggle: ((String) -> Void)?
    var onCountOnly: ((Bool) -> Void)?
    var onDMs: ((Bool) -> Void)?
    var onLoadNames: ((Bool) -> Void)?
    var onAdd: ((String) -> Void)?
    var onButton: ((SlackStrip.Button) -> Void)?

    /// The art Jeb's sprite and the tab are drawn from; set it (or pass it in) before or after the window shows.
    var art: Art? { didSet { sprite.image = art.flatMap(PixelHeaderArt.sprite(art:)); tab.image = art.map(PixelHeaderArt.tab(art:)) } }

    private let sprite = PixelImageView(size: PixelHeaderArt.spriteSize)
    private let tab = PixelImageView(size: PixelHeaderArt.tabSize)
    private let channelsTab = PickerTab()
    private let peopleTab = PickerTab()
    private let strip = PickerStrip()
    private let filter = NSTextField()
    private let filterCount = PixelStyle.label(size: 11, color: PixelStyle.woodDark)
    private let channelsBar = NSStackView()
    private let peopleSearch = NSTextField()
    private let peopleHint = PixelStyle.label(size: 11, color: PixelStyle.woodDark)
    private let peopleBar = NSStackView()
    private let countOnly = PixelSwitch(title: SlackPickerModel.switchCountOnly)
    private let dms = PixelSwitch(title: SlackPickerModel.switchDMs)
    private let loadNames = PixelSwitch(title: SlackPickerModel.switchLoadNames)
    private let channels = ItemList(title: "Channels")
    private let people = ItemList(title: "People")
    private let addField = NSTextField()
    private let addButton = PixelButton(title: "Add", padX: 12)
    private let footer = PixelStyle.label(SlackPickerModel.footer, size: 11, color: PixelStyle.woodDark)
    private var transient: String?
    private var last: SlackPickerSnapshot?

    init(art: Art? = nil) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Slack Whitelist"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.appearance = NSAppearance(named: .aqua)    // stays cream in dark mode
        window.delegate = self
        window.contentView = build()
        window.setContentSize(NSSize(width: 760, height: 600))
        window.contentMinSize = NSSize(width: 640, height: 520)   // resizable; below this the header switches and the footer would collide
        window.initialFirstResponder = filter
        wireKeyLoop()
        window.center()
        self.art = art
        sprite.image = art.flatMap(PixelHeaderArt.sprite(art:))
        tab.image = art.map(PixelHeaderArt.tab(art:))
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Draws `snapshot`. Fields the user may be typing in are only touched when their text differs.
    func render(_ snapshot: SlackPickerSnapshot) {
        guard snapshot != last else { return }
        last = snapshot
        let s = snapshot
        strip.render(s.strip)
        channelsTab.selected = s.tab == .channels
        peopleTab.selected = s.tab == .people
        channelsTab.count = s.channelsTotal
        peopleTab.count = s.peopleFound
        channelsTab.badge = s.channelsBadge
        peopleTab.badge = s.peopleBadge
        channelsTab.picked = s.channelsBadge != "0/50"
        peopleTab.picked = s.peopleBadge != "0/50"
        channelsTab.full = s.channelsFull
        peopleTab.full = s.peopleFull
        channelsBar.isHidden = s.tab != .channels
        peopleBar.isHidden = s.tab != .people
        channels.isHidden = s.tab != .channels
        people.isHidden = s.tab != .people
        filterCount.stringValue = s.filterCount
        peopleHint.stringValue = s.peopleHint
        peopleSearch.isEnabled = s.peopleSearchEnabled
        countOnly.isOn = s.switchOn
        countOnly.isEnabled = s.switchEnabled
        dms.isOn = s.dms
        loadNames.isOn = s.loadNames
        channels.render(s.channelItems)
        people.render(s.peopleItems)
        paintFooter()
    }

    /// Shows a one-off line (an Add refusal, the 50 cap) in place of the footer hint until the Add field is edited; nil or empty restores it.
    func showMessage(_ text: String?) {
        transient = (text?.isEmpty == false) ? text : nil
        paintFooter()
    }

    private func paintFooter() {
        footer.stringValue = transient ?? last?.footer ?? SlackPickerModel.footer
        let loud = transient != nil || last?.footer == SlackPickerModel.capNote || last?.footer == SlackPickerModel.nothingPickedNote
        footer.textColor = loud ? PixelStyle.ink : PixelStyle.woodDark
        footer.font = PixelStyle.font(11, bold: loud)
    }

    func clearAddField() {
        addField.stringValue = ""
        showMessage(nil)
    }

    /// Puts the key focus in the active tab's search box.
    func focusSearch(_ tab: SlackTab) {
        window.makeFirstResponder(tab == .channels ? filter : peopleSearch)
    }

    // MARK: Build

    private func field(_ f: NSTextField, placeholder: String) -> PixelFrame {
        let magnifier = PixelMagnifier()
        f.translatesAutoresizingMaskIntoConstraints = false
        f.isBordered = false
        f.drawsBackground = false
        f.font = PixelStyle.font(12)
        f.textColor = PixelStyle.ink
        f.cell?.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: PixelStyle.font(12), .foregroundColor: PixelStyle.muted])
        f.setAccessibilityLabel(placeholder)
        f.delegate = self
        f.focusRingType = .none   // the pixel frame is the box; the system's blue ring would draw a second one inside it
        let inner = NSStackView(views: [magnifier, f])
        inner.orientation = .horizontal
        inner.spacing = 8
        inner.alignment = .centerY
        let frame = PixelFrame()
        frame.embed(inner, padX: 8)
        frame.heightAnchor.constraint(equalToConstant: 28).isActive = true
        frame.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        return frame
    }

    private func build() -> NSView {
        let root = PickerRoot()

        // Header: sprite, tab + title at the left; the three switches at the right.
        let tabRow = NSStackView(views: [tab, PixelStyle.label("Slack Whitelist", size: 13, bold: true, color: PixelStyle.woodDark)])
        tabRow.orientation = .horizontal
        tabRow.spacing = 6
        tabRow.alignment = .centerY
        let headerGap = NSView()
        headerGap.translatesAutoresizingMaskIntoConstraints = false
        headerGap.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        countOnly.onPress = { [weak self] in
            guard let self else { return }
            self.onCountOnly?(!(self.last?.switchOn ?? false))
        }
        dms.onPress = { [weak self] in
            guard let self else { return }
            self.onDMs?(!(self.last?.dms ?? true))
        }
        loadNames.onPress = { [weak self] in
            guard let self else { return }
            self.onLoadNames?(!(self.last?.loadNames ?? false))
        }
        func withTip(_ sw: PixelSwitch, _ text: String) -> NSView {
            let row = NSStackView(views: [sw, PixelTip(option: sw.title, text: text)])
            row.orientation = .horizontal
            row.spacing = 2
            row.alignment = .centerY
            return row
        }
        let switches = NSStackView(views: [withTip(loadNames, SlackPickerModel.tipLoadNames), withTip(countOnly, SlackPickerModel.tipCountOnly), withTip(dms, SlackPickerModel.tipDMs)])
        switches.orientation = .vertical
        switches.spacing = 6
        switches.alignment = .leading
        let title = NSStackView(views: [tabRow])
        title.alignment = .leading
        let headerRow = NSStackView(views: [sprite, title, headerGap, switches])
        headerRow.orientation = .horizontal
        headerRow.spacing = 12
        headerRow.alignment = .bottom
        let header = NSStackView(views: [headerRow, PixelRule()])
        header.orientation = .vertical
        header.spacing = 10
        header.alignment = .width

        // Tabs.
        channelsTab.title = "Channels"
        peopleTab.title = "People"
        channelsTab.onPress = { [weak self] in self?.onTab?(.channels) }
        peopleTab.onPress = { [weak self] in self?.onTab?(.people) }
        let tabs = NSStackView(views: [channelsTab, peopleTab])
        tabs.orientation = .horizontal
        tabs.spacing = 4
        tabs.alignment = .bottom
        tabs.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)
        let tabsGap = NSView()
        tabsGap.translatesAutoresizingMaskIntoConstraints = false
        tabsGap.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let tabsRow = NSStackView(views: [tabs, tabsGap])
        tabsRow.orientation = .horizontal
        tabsRow.alignment = .bottom

        // The panel: strip, the active tab's search, then its list.
        strip.onButton = { [weak self] b in self?.onButton?(b) }
        let filterFrame = field(filter, placeholder: "Filter your channels")
        filterCount.setContentHuggingPriority(.required, for: .horizontal)
        channelsBar.addArrangedSubview(filterFrame)
        channelsBar.addArrangedSubview(filterCount)
        channelsBar.orientation = .horizontal
        channelsBar.spacing = 10
        channelsBar.alignment = .centerY
        let peopleFrame = field(peopleSearch, placeholder: "Search Slack for people")
        peopleHint.lineBreakMode = .byTruncatingTail
        peopleBar.addArrangedSubview(peopleFrame)
        peopleBar.addArrangedSubview(peopleHint)
        peopleBar.orientation = .vertical
        peopleBar.spacing = 6
        peopleBar.alignment = .width
        let bars = NSView()
        bars.translatesAutoresizingMaskIntoConstraints = false
        for b in [channelsBar, peopleBar] {
            b.translatesAutoresizingMaskIntoConstraints = false
            bars.addSubview(b)
            NSLayoutConstraint.activate([
                b.leadingAnchor.constraint(equalTo: bars.leadingAnchor, constant: 10), b.trailingAnchor.constraint(equalTo: bars.trailingAnchor, constant: -10),
                b.topAnchor.constraint(equalTo: bars.topAnchor, constant: 10), b.bottomAnchor.constraint(equalTo: bars.bottomAnchor, constant: -10),
            ])
        }
        let barsRule = PixelRule()
        bars.addSubview(barsRule)
        NSLayoutConstraint.activate([
            barsRule.leadingAnchor.constraint(equalTo: bars.leadingAnchor), barsRule.trailingAnchor.constraint(equalTo: bars.trailingAnchor), barsRule.bottomAnchor.constraint(equalTo: bars.bottomAnchor),
        ])
        channels.onToggle = { [weak self] id in self?.onToggle?(id) }
        people.onToggle = { [weak self] id in self?.onToggle?(id) }
        channels.onLink = { [weak self] in self?.onSearchOther?() }
        people.onLink = { [weak self] in self?.onSearchPeople?() }
        let lists = NSView()
        lists.translatesAutoresizingMaskIntoConstraints = false
        for l in [channels, people] {
            lists.addSubview(l)
            NSLayoutConstraint.activate([
                l.leadingAnchor.constraint(equalTo: lists.leadingAnchor), l.trailingAnchor.constraint(equalTo: lists.trailingAnchor),
                l.topAnchor.constraint(equalTo: lists.topAnchor), l.bottomAnchor.constraint(equalTo: lists.bottomAnchor),
            ])
        }
        lists.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        let panelColumn = NSStackView(views: [strip, bars, lists])
        panelColumn.orientation = .vertical
        panelColumn.spacing = 0
        panelColumn.alignment = .width
        panelColumn.translatesAutoresizingMaskIntoConstraints = false
        let panel = PixelFrame()
        panel.embed(panelColumn)
        panel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        let tabbed = NSStackView(views: [tabsRow, panel])
        tabbed.orientation = .vertical
        tabbed.spacing = 0
        tabbed.alignment = .width
        tabbed.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)

        // Footer: Add ID, input, Add; the hint or message at the right.
        let addLabel = PixelStyle.label("Add ID", size: 12, bold: true)
        addField.translatesAutoresizingMaskIntoConstraints = false
        addField.isBordered = false
        addField.drawsBackground = false
        addField.focusRingType = .none
        addField.font = PixelStyle.font(12)
        addField.textColor = PixelStyle.ink
        addField.cell?.usesSingleLineMode = true
        addField.cell?.isScrollable = true
        addField.placeholderAttributedString = NSAttributedString(string: "C… or U…", attributes: [.font: PixelStyle.font(12), .foregroundColor: PixelStyle.muted])
        addField.setAccessibilityLabel("Add ID")
        addField.delegate = self
        addField.target = self
        addField.action = #selector(addPressed)
        let addFrame = PixelFrame()
        let addInner = NSStackView(views: [addField])
        addInner.orientation = .horizontal
        addInner.alignment = .centerY
        addFrame.embed(addInner, padX: 6)
        NSLayoutConstraint.activate([addFrame.widthAnchor.constraint(equalToConstant: 150), addFrame.heightAnchor.constraint(equalToConstant: 26)])
        addButton.onPress = { [weak self] in self?.addPressed() }
        footer.alignment = .right
        footer.maximumNumberOfLines = 2
        footer.lineBreakMode = .byWordWrapping
        footer.preferredMaxLayoutWidth = 440
        footer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        footer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let addLabelRow = NSStackView(views: [addLabel, PixelTip(option: "Add ID", text: SlackPickerModel.tipAddID)])
        addLabelRow.orientation = .horizontal
        addLabelRow.spacing = 4
        addLabelRow.alignment = .centerY
        let footRow = NSStackView(views: [addLabelRow, addFrame, addButton, footer])
        footRow.orientation = .horizontal
        footRow.spacing = 8
        footRow.alignment = .centerY
        let foot = NSStackView(views: [PixelRule(), footRow])
        foot.orientation = .vertical
        foot.spacing = 10
        foot.alignment = .width

        let page = NSStackView(views: [header, tabbed, foot])
        page.orientation = .vertical
        page.spacing = 12
        page.alignment = .width
        page.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(page)
        // Every band spans the page's full width (a stack's .width alignment alone lets a band shrink to its content): the header, so its
        // divider starts at the left edge, not after the sprite; the tabs and the panel under them, so the panel lines up with the tabs;
        // and the footer.
        for (band, inside) in [(header, page), (headerRow, header), (tabbed, page), (tabsRow, tabbed), (panel, tabbed), (strip, panelColumn), (bars, panelColumn), (lists, panelColumn), (foot, page), (footRow, foot)] as [(NSView, NSView)] {
            band.leadingAnchor.constraint(equalTo: inside.leadingAnchor).isActive = true
            band.trailingAnchor.constraint(equalTo: inside.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            page.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            page.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            page.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        return root
    }

    /// Tab order: the tabs, the search boxes, the switches, the lists, the strip's button, the Add field and button, round again. A box or
    /// list on the tab that is not showing is hidden, and AppKit skips a hidden view.
    private func wireKeyLoop() {
        let loop: [NSView] = [channelsTab, peopleTab, filter, peopleSearch, loadNames, countOnly, dms, strip.buttonView, channels.tableView, people.tableView, addField, addButton]
        for (i, v) in loop.enumerated() { v.nextKeyView = loop[(i + 1) % loop.count] }
    }

    @objc private func addPressed() { onAdd?(addField.stringValue) }

    // MARK: Delegates

    func controlTextDidChange(_ obj: Notification) {
        let f = obj.object as? NSTextField
        if f === filter { onFilter?(filter.stringValue) }
        else if f === peopleSearch { onPeopleQuery?(peopleSearch.stringValue) }
        else if f === addField { showMessage(nil) }
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}

private final class PickerRoot: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { PixelStyle.cream.setFill(); bounds.fill() }
}
