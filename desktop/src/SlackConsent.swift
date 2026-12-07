// The "Load Slack names?" question (docs/design/connectors.md, 3.18), asked once: a borderless panel drawn like the banner card (cream panel,
// ink outline, bevel, hard shadow, Jeb and the green JEB tab from the banner's art). Not now (Esc) or Load names (Return); `onChoice`
// runs once with the answer and the panel goes away. It only asks, before Jeb's plugin reads the Slack channel list through Claude Code's
// Slack connector (read-only). The copy is SlackPickerModel's (the approved mock's strings).

import AppKit

private final class ConsentPanel: NSPanel {
    var onKey: ((Bool) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onKey?(true)       // Return, keypad Enter
        case 53: onKey?(false)          // Esc
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onKey?(false) }
}

/// The card: ink outline, 4 px bevel (light top and left, dark bottom and right), an inner ink line and a hard shadow.
private final class ConsentCard: NSView {
    static let width: CGFloat = 420
    static let outline: CGFloat = 2, bevel: CGFloat = 4, shadow: CGFloat = 4
    private static let light = PixelStyle.hex(0xa06e3c)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let o = ConsentCard.outline, b = ConsentCard.bevel, s = ConsentCard.shadow
        let card = NSRect(x: o, y: o, width: bounds.width - 2 * o - s, height: bounds.height - 2 * o - s)
        PixelStyle.shadow.setFill()
        card.offsetBy(dx: s, dy: s).insetBy(dx: -o, dy: -o).fill()
        PixelStyle.ink.setFill()
        card.insetBy(dx: -o, dy: -o).fill()
        PixelStyle.woodDark.setFill()
        card.fill()
        // The light bevel on the top and left, as two bars; the dark one shows everywhere else.
        ConsentCard.light.setFill()
        NSRect(x: card.minX, y: card.minY, width: card.width, height: b).fill()
        NSRect(x: card.minX, y: card.minY, width: b, height: card.height).fill()
        // Inner panel with its own ink line.
        let inner = card.insetBy(dx: b, dy: b)
        PixelStyle.box(inner, fill: PixelStyle.cream, border: PixelStyle.ink)
    }

    override func isAccessibilityElement() -> Bool { false }
}

final class SlackConsent: NSObject, NSWindowDelegate {
    static let title = SlackPickerModel.consentTitle

    private let panel: ConsentPanel
    private var answered = false
    /// Runs once: true for Load names, false for Not now, Esc or closing.
    var onChoice: ((Bool) -> Void)?

    var isVisible: Bool { panel.isVisible }

    init(art: Art?) {
        let o = ConsentCard.outline, s = ConsentCard.shadow, b = ConsentCard.bevel
        let textWidth = ConsentCard.width - 2 * b - 64 - 16
        let card = ConsentCard()
        card.translatesAutoresizingMaskIntoConstraints = false

        let sprite = PixelImageView(size: PixelHeaderArt.spriteSize)
        sprite.image = art.flatMap(PixelHeaderArt.sprite(art:))
        let tab = PixelImageView(size: PixelHeaderArt.tabSize)
        tab.image = art.map(PixelHeaderArt.tab(art:))
        let heading = PixelStyle.label(SlackConsent.title, size: 13, bold: true, color: PixelStyle.woodDark)
        let titleRow = NSStackView(views: [tab, heading])
        titleRow.orientation = .horizontal
        titleRow.spacing = 6
        titleRow.alignment = .centerY

        func paragraph(_ text: String) -> NSTextField {
            let l = PixelStyle.label(text, size: 11)
            l.maximumNumberOfLines = 0
            l.lineBreakMode = .byWordWrapping
            l.preferredMaxLayoutWidth = textWidth
            return l
        }
        func bullet(_ text: String) -> NSTextField {
            let l = paragraph("•  " + text)
            return l
        }
        let cancel = PixelButton(title: SlackPickerModel.consentButtons.no)
        let start = PixelButton(title: SlackPickerModel.consentButtons.yes, style: .go)
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, start])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.alignment = .centerY

        let outro = paragraph(SlackPickerModel.consentOutro)
        outro.textColor = PixelStyle.woodDark
        let column = NSStackView(views: [titleRow, paragraph(SlackPickerModel.consentIntro)] + SlackPickerModel.consentBullets.map(bullet) + [outro, buttons])
        column.orientation = .vertical
        column.spacing = 8
        column.alignment = .leading
        column.setCustomSpacing(12, after: outro)
        column.translatesAutoresizingMaskIntoConstraints = false
        buttons.widthAnchor.constraint(equalToConstant: textWidth).isActive = true
        card.addSubview(sprite)
        card.addSubview(column)
        NSLayoutConstraint.activate([
            sprite.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: o + b + 10),
            sprite.topAnchor.constraint(equalTo: card.topAnchor, constant: o + b + 14),
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: o + b + 64),
            column.topAnchor.constraint(equalTo: card.topAnchor, constant: o + b + 14),
            column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -(o + b + 16 + s)),
            card.widthAnchor.constraint(equalToConstant: ConsentCard.width + 2 * o + s),
            card.heightAnchor.constraint(greaterThanOrEqualToConstant: PixelHeaderArt.spriteSize.height + 2 * (o + b + 14) + s),
        ])
        card.layoutSubtreeIfNeeded()

        panel = ConsentPanel(contentRect: NSRect(origin: .zero, size: card.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        panel.contentView = card
        panel.setContentSize(card.fittingSize)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false             // the card draws its own hard pixel shadow
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.delegate = self
        panel.onKey = { [weak self] yes in self?.choose(yes) }
        panel.setAccessibilityLabel(SlackConsent.title)
        panel.setAccessibilitySubrole(.dialog)
        cancel.onPress = { [weak self] in self?.choose(false) }
        start.onPress = { [weak self] in self?.choose(true) }
        cancel.nextKeyView = start
        start.nextKeyView = cancel
    }

    /// Centres the panel on the active screen, floats it and makes it key.
    func show() {
        answered = false
        let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded()))
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        answered = true
        panel.orderOut(nil)
    }

    private func choose(_ yes: Bool) {
        guard !answered else { return }
        answered = true
        panel.orderOut(nil)
        onChoice?(yes)
    }

    func windowWillClose(_ notification: Notification) { choose(false) }
}
