// Pixel-art controls for Jeb's own windows (the Slack Whitelist): square corners, 2 px ink borders, hard 2 px shadows, monospaced
// type. Plain AppKit views that draw themselves with filled rects so edges stay crisp; each is an accessible element (button,
// checkbox, switch) and draws its own keyboard focus ring. They hold no state of their own beyond what is drawn: a control tells
// its owner it was pressed and the owner re-renders (a refused edit therefore simply shows the old value).

import AppKit

enum PixelStyle {
    static func hex(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    static let cream = hex(0xf5eedc)        // panel
    static let ink = hex(0x2b1a0e)          // outlines, body text
    static let woodDark = hex(0x734b28)     // secondary text
    static let green = hex(0x3c7832)        // tab, primary button, switch on
    static let shadow = hex(0x685a4c)       // hard button shadow
    static let fieldBg = hex(0xfbf8ef)      // wells, inputs
    static let picked = hex(0xf0e4c4)       // selected row tint
    static let divider = hex(0xd9c9a3)
    static let rowRule = hex(0xece2cc)      // hairline between list rows
    static let switchOff = hex(0xe6dcc4)
    static let muted = hex(0x8a6a48)        // placeholder, disabled
    static let focus = NSColor.keyboardFocusIndicatorColor

    static let border: CGFloat = 2
    static let shadowOffset: CGFloat = 2
    /// Room around a control's body for its focus ring.
    static let ring: CGFloat = 2

    static func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    /// A rectangle with a square `width` px border, drawn as two fills (no anti-aliasing).
    static func box(_ r: NSRect, fill: NSColor, border: NSColor, width: CGFloat = border) {
        border.setFill()
        r.fill()
        fill.setFill()
        r.insetBy(dx: width, dy: width).fill()
    }

    /// A text label in the pixel look.
    static func label(_ text: String = "", size: CGFloat = 11, bold: Bool = false, color: NSColor = ink) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = font(size, bold: bold)
        l.textColor = color
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    static func textWidth(_ s: String, _ font: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// Fills `rects` (in a `grid` of one-pixel cells, `scale` points each, y down) with `color`.
private func fillPixels(_ rects: [(x: Int, y: Int, w: Int, h: Int)], at origin: NSPoint, scale: CGFloat, color: NSColor) {
    color.setFill()
    for r in rects {
        NSRect(x: origin.x + CGFloat(r.x) * scale, y: origin.y + CGFloat(r.y) * scale, width: CGFloat(r.w) * scale, height: CGFloat(r.h) * scale).fill()
    }
}

// MARK: Base

/// A flipped control that tracks a press (mouse or Space), shows a focus ring when it is the first responder and says so through
/// `onPress`. Subclasses draw and name themselves for accessibility.
class PixelPressable: NSControl {
    var onPress: (() -> Void)?
    private(set) var isPressed = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
    var hasFocus: Bool { window?.firstResponder === self }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(nil)    // a click never leaves a stale ring on another control
        isPressed = true
        needsDisplay = true
        var inside = true
        while let e = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            inside = bounds.contains(convert(e.locationInWindow, from: nil))
            if isPressed != inside { isPressed = inside; needsDisplay = true }
            if e.type == .leftMouseUp { break }
        }
        isPressed = false
        needsDisplay = true
        if inside { onPress?() }
    }

    override func keyDown(with event: NSEvent) {
        if isEnabled, event.characters == " " { onPress?() } else { super.keyDown(with: event) }
    }

    /// The focus ring, a 2 px outline round `rect`.
    func drawFocusRing(around rect: NSRect) {
        guard hasFocus, isEnabled else { return }
        PixelStyle.focus.setFill()
        let t = PixelStyle.ring
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: t).fill()
        NSRect(x: rect.minX, y: rect.maxY - t, width: rect.width, height: t).fill()
        NSRect(x: rect.minX, y: rect.minY, width: t, height: rect.height).fill()
        NSRect(x: rect.maxX - t, y: rect.minY, width: t, height: rect.height).fill()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }
}

// MARK: Button

final class PixelButton: PixelPressable {
    enum Style { case plain, go }

    var style: Style = .plain { didSet { needsDisplay = true } }
    var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private let face = PixelStyle.font(12, bold: true)
    private let padX: CGFloat
    private let height: CGFloat = 26

    init(title: String, style: Style = .plain, padX: CGFloat = 14) {
        self.title = title
        self.style = style
        self.padX = padX
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var margin: CGFloat { PixelStyle.ring }
    override var intrinsicContentSize: NSSize {
        NSSize(width: PixelStyle.textWidth(title, face) + 2 * padX + 2 * margin + PixelStyle.shadowOffset,
               height: height + 2 * margin + PixelStyle.shadowOffset)
    }

    override func draw(_ dirtyRect: NSRect) {
        let m = margin, s = PixelStyle.shadowOffset
        drawFocusRing(around: bounds)
        var body = NSRect(x: m, y: m, width: bounds.width - 2 * m - s, height: bounds.height - 2 * m - s)
        let enabled = isEnabled
        if isPressed && enabled {
            body = body.offsetBy(dx: s, dy: s)
        } else {
            PixelStyle.shadow.setFill()
            body.offsetBy(dx: s, dy: s).fill()
        }
        let edge = enabled ? PixelStyle.ink : PixelStyle.muted
        let fill = style == .go && enabled ? PixelStyle.green : PixelStyle.cream
        PixelStyle.box(body, fill: fill, border: edge)
        let ink = !enabled ? PixelStyle.muted : (style == .go ? PixelStyle.cream : PixelStyle.ink)
        let attrs: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: ink]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: body.midX - size.width / 2, y: body.midY - size.height / 2), withAttributes: attrs)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { title }
}

// MARK: Checkbox

/// The square pick box for a list row: 14 px, ink border, green with a cream tick when on.
final class PixelCheckbox: PixelPressable {
    var isOn = false { didSet { if isOn != oldValue { needsDisplay = true } } }
    var label = ""
    static let box: CGFloat = 14

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize {
        let side = PixelCheckbox.box + 2 * PixelStyle.ring
        return NSSize(width: side, height: side)
    }

    override func draw(_ dirtyRect: NSRect) {
        drawFocusRing(around: bounds)
        let r = NSRect(x: PixelStyle.ring, y: PixelStyle.ring, width: PixelCheckbox.box, height: PixelCheckbox.box)
        PixelStyle.box(r, fill: isOn ? PixelStyle.green : PixelStyle.fieldBg, border: isEnabled || isOn ? PixelStyle.ink : PixelStyle.muted)
        guard isOn else { return }
        // The tick: a 4 x 4 pixel pattern at 2 pt a pixel, 8 pt square, centred in the box.
        let tick: [(x: Int, y: Int, w: Int, h: Int)] = [(3, 0, 1, 1), (2, 1, 1, 1), (0, 1, 1, 1), (1, 2, 1, 1)]
        fillPixels(tick, at: NSPoint(x: r.minX + 3, y: r.minY + 3), scale: 2, color: PixelStyle.cream)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilityLabel() -> String? { label }
    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
}

// MARK: Switch

/// A 36 x 18 track with a 10 x 10 knob and its text, one control: pressing the text or the track presses it.
final class PixelSwitch: PixelPressable {
    var isOn = false { didSet { if isOn != oldValue { needsDisplay = true } } }
    var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private let face = PixelStyle.font(12, bold: true)
    private static let track = NSSize(width: 36, height: 18)
    private static let gap: CGFloat = 8

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 2 * PixelStyle.ring + PixelSwitch.track.width + PixelSwitch.gap + PixelStyle.textWidth(title, face),
               height: 2 * PixelStyle.ring + PixelSwitch.track.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        drawFocusRing(around: bounds)
        let enabled = isEnabled
        let edge = enabled ? PixelStyle.ink : PixelStyle.muted
        let t = NSRect(x: PixelStyle.ring, y: PixelStyle.ring, width: PixelSwitch.track.width, height: PixelSwitch.track.height)
        PixelStyle.box(t, fill: isOn && enabled ? PixelStyle.green : PixelStyle.switchOff, border: edge)
        // The knob sits 2 px in from the track's inner edge, on the right when on.
        let inner = t.insetBy(dx: PixelStyle.border, dy: PixelStyle.border)
        let knobX = isOn && enabled ? inner.maxX - 2 - 10 : inner.minX + 2
        PixelStyle.box(NSRect(x: knobX, y: inner.minY + 2, width: 10, height: 10), fill: PixelStyle.cream, border: edge, width: 1)
        let attrs: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: enabled ? PixelStyle.ink : PixelStyle.muted]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: t.maxX + PixelSwitch.gap, y: bounds.midY - size.height / 2), withAttributes: attrs)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .switch }
    override func accessibilityLabel() -> String? { title }
    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
}

// MARK: Tip

/// A 14 x 14 "?" that explains the option beside it: its text is the hover tooltip and, on a click, shows in a small popover.
/// Not in the key loop (the option's own control carries the same text for keyboard and VoiceOver users through its label).
final class PixelTip: PixelPressable {
    private let tipText: String
    private let option: String
    private var popover: NSPopover?
    private let face = PixelStyle.font(11, bold: true)

    init(option: String, text: String) {
        self.option = option
        self.tipText = text
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = text
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        onPress = { [weak self] in self?.toggle() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: 14, height: 14) }

    override func draw(_ dirtyRect: NSRect) {
        PixelStyle.box(bounds, fill: PixelStyle.cream, border: isPressed ? PixelStyle.ink : PixelStyle.muted)
        let attrs: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: PixelStyle.muted]
        let size = ("?" as NSString).size(withAttributes: attrs)
        ("?" as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attrs)
    }

    private func toggle() {
        if let p = popover, p.isShown { p.close(); return }
        let label = PixelStyle.label(tipText, size: 11)
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = 260
        let content = PickerTipContent()
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10), label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: content.topAnchor, constant: 8), label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 260),
        ])
        let vc = NSViewController()
        vc.view = content
        let p = NSPopover()
        p.contentViewController = vc
        p.behavior = .transient
        p.appearance = NSAppearance(named: .aqua)
        p.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        popover = p
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "Tip: " + option }
    override func accessibilityHelp() -> String? { tipText }
}

private final class PickerTipContent: NSView {
    override func draw(_ dirtyRect: NSRect) { PixelStyle.cream.setFill(); bounds.fill() }
}

// MARK: Frame, rule, glyph

/// A well, list or input: field background and a 2 px ink border. Content goes in `embed`.
final class PixelFrame: NSView {
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        PixelStyle.box(bounds, fill: PixelStyle.fieldBg, border: PixelStyle.ink)
    }

    /// Pins `view` inside the border, with optional extra padding.
    func embed(_ view: NSView, padX: CGFloat = 0, padY: CGFloat = 0) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        let b = PixelStyle.border
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: b + padX),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(b + padX)),
            view.topAnchor.constraint(equalTo: topAnchor, constant: b + padY),
            view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -(b + padY)),
        ])
    }
}

/// A solid 2 px (or `thickness`) line in `color`, for a divider.
final class PixelRule: NSView {
    private let color: NSColor
    init(color: NSColor = PixelStyle.divider, thickness: CGFloat = 2) {
        self.color = color
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: thickness).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
}

/// A flat square of colour (the status dot).
final class PixelSwatch: NSView {
    var color: NSColor { didSet { needsDisplay = true } }
    init(color: NSColor, size: CGFloat) {
        self.color = color
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
    override func isAccessibilityElement() -> Bool { false }
}

/// The search field's pixel magnifier: 6 x 6 art pixels at 2 pt.
final class PixelMagnifier: NSView {
    override var isFlipped: Bool { true }
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 12).isActive = true
        heightAnchor.constraint(equalToConstant: 12).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func draw(_ dirtyRect: NSRect) {
        let glass: [(x: Int, y: Int, w: Int, h: Int)] = [(1, 0, 2, 1), (0, 1, 1, 2), (3, 1, 1, 2), (1, 3, 2, 1), (4, 4, 1, 1), (5, 5, 1, 1)]
        fillPixels(glass, at: .zero, scale: 2, color: PixelStyle.woodDark)
    }
    override func isAccessibilityElement() -> Bool { false }
}

// MARK: Header art

/// Draws a CGImage with no smoothing, so art pixels stay square at any scale.
final class PixelImageView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    private let size: NSSize

    init(size: NSSize) {
        self.size = size
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size.width).isActive = true
        heightAnchor.constraint(equalToConstant: size.height).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize { size }
    override func draw(_ dirtyRect: NSRect) {
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .none
        // The picture at 2 pt an art pixel, standing on the view's bottom edge, centred.
        let w = CGFloat(image.width) * 2, h = CGFloat(image.height) * 2
        ctx.draw(image, in: CGRect(x: (bounds.width - w) / 2, y: 0, width: w, height: h))
    }
    override func isAccessibilityElement() -> Bool { false }
}

/// Jeb and the green "JEB" tab, from the same art the banner uses (BannerArt.sprite, Art.text).
enum PixelHeaderArt {
    static let spriteSize = NSSize(width: 40, height: 60)
    static let tabSize = NSSize(width: 30, height: 18)

    /// Jeb's still idle frame cropped as the banner crops it, one image pixel per art pixel (drawn at 2 pt each: 40 x 60 for the
    /// art's 20 x 30). Nil when the art lacks him.
    static func sprite(art: Art) -> CGImage? {
        BannerArt.sprite("jeb-idle", art: art, still: true).frames.first
    }

    /// The tab, 15 x 9 art pixels (drawn at 2 pt): green with "JEB" in cream, laid out as the banner's own tab.
    static func tab(art: Art) -> CGImage {
        var p = Pix(w: 15, h: 9)
        let green = word(0x3c, 0x78, 0x32), cream = word(0xf5, 0xee, 0xdc)
        p.rect(0, 0, 15, 9, green)
        art.text("JEB", into: &p, x: 2, y: 2, colour: cream)
        return p.image()
    }

    static func spriteView(art: Art?) -> PixelImageView {
        let v = PixelImageView(size: spriteSize)
        v.image = art.flatMap(sprite(art:))
        return v
    }

    static func tabView(art: Art?) -> PixelImageView {
        let v = PixelImageView(size: tabSize)
        v.image = art.map(tab(art:))
        return v
    }
}
