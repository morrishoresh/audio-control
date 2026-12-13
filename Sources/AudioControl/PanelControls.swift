import AppKit

// Menu item views: plain labelled rows with familiar controls (lists, switches, sliders), amber accents, and the
// meter panel at the top. Clicking a control does not close the menu.

enum Panel {
    static let width: CGFloat = 380
    /// Horizontal margin of rows inside the menu.
    static let inset: CGFloat = 6
    static let padding: CGFloat = 10
    /// Indentation per nesting level.
    static let indent: CGFloat = 18
    static let accent = NSColor(srgbRed: 0.93, green: 0.58, blue: 0.16, alpha: 1)

    static func fill(_ alpha: CGFloat) -> NSColor { NSColor.labelColor.withAlphaComponent(alpha) }

    static func draw(_ text: String, font: NSFont, color: NSColor, in rect: NSRect, alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let height = ceil(font.ascender - font.descender)
        string.draw(with: NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
    }

    /// `color` for the symbol; with `background`, the symbol's inner mark (e.g. the check in checkmark.circle.fill)
    /// is drawn in `color` and its filled shape in `background`.
    static func symbol(_ name: String, size: CGFloat, color: NSColor, background: NSColor? = nil) -> NSImage? {
        let colors = background.map { [color, $0] } ?? [color]
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: colors))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    static func drawCentered(_ image: NSImage, in rect: NSRect) {
        let size = image.size
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    static let cardRadius: CGFloat = 10
    static var cardFill: NSColor { fill(0.07) }

    /// Rect with rounded corners only at the top and/or bottom.
    static func roundedPath(_ rect: NSRect, radius: CGFloat, top: Bool, bottom: Bool) -> NSBezierPath {
        let path = NSBezierPath()
        let topRadius = top ? radius : 0, bottomRadius = bottom ? radius : 0
        path.move(to: NSPoint(x: rect.minX + topRadius, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX - topRadius, y: rect.minY))
        if top {
            path.appendArc(withCenter: NSPoint(x: rect.maxX - radius, y: rect.minY + radius), radius: radius,
                           startAngle: 270, endAngle: 0)
        }
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - bottomRadius))
        if bottom {
            path.appendArc(withCenter: NSPoint(x: rect.maxX - radius, y: rect.maxY - radius), radius: radius,
                           startAngle: 0, endAngle: 90)
        }
        path.line(to: NSPoint(x: rect.minX + bottomRadius, y: rect.maxY))
        if bottom {
            path.appendArc(withCenter: NSPoint(x: rect.minX + radius, y: rect.maxY - radius), radius: radius,
                           startAngle: 90, endAngle: 180)
        }
        path.line(to: NSPoint(x: rect.minX, y: rect.minY + topRadius))
        if top {
            path.appendArc(withCenter: NSPoint(x: rect.minX + radius, y: rect.minY + radius), radius: radius,
                           startAngle: 180, endAngle: 270)
        }
        path.close()
        return path
    }

    static let titleFont = NSFont.systemFont(ofSize: 13)
    static let valueFont = NSFont.systemFont(ofSize: 12)

    static let popupHeight: CGFloat = 20
    /// Every pop-up button in a list row has this width, whatever its value; longer values are cut short.
    static let popupWidth: CGFloat = 160

    /// A pop-up button, shaped like `PillButton`: `symbol` and/or `text`, then a chevron (up when `open`), in a
    /// capsule filled with `fill`'s alpha.
    /// With `prominent`, outlined in the accent colour, with an accent ⌃⌄ for a chevron: for the main control of a card.
    static func drawPopup(text: String?, symbol: NSImage?, color: NSColor, open: Bool, fill alpha: CGFloat, in rect: NSRect,
                          prominent: Bool = false) {
        fill(alpha).set()
        let capsule = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: rect.height / 2 - 0.5,
                                   yRadius: rect.height / 2 - 0.5)
        capsule.fill()
        if prominent {
            accent.setStroke()
            capsule.lineWidth = 1
            capsule.stroke()
        }
        let font = valueFont
        var x = rect.minX + 10
        if let symbol {
            drawCentered(symbol, in: NSRect(x: x, y: rect.minY, width: 16, height: rect.height))
            x += text == nil ? 16 : 20
        }
        if let text {
            draw(text, font: font, color: color, in: NSRect(x: x, y: rect.minY, width: rect.maxX - 28 - x, height: rect.height))
        }
        let chevronName = prominent ? "chevron.up.chevron.down" : open ? "chevron.up" : "chevron.down"
        if let chevron = Panel.symbol(chevronName, size: 8, color: prominent ? accent : .secondaryLabelColor) {
            drawCentered(chevron, in: NSRect(x: rect.maxX - 18, y: rect.minY, width: 10, height: rect.height))
        }
    }
}

/// A view that tracks hover and press and calls `onClick` on a release inside.
class PressableView: NSView {
    var onClick: (() -> Void)?
    var isEnabled = true { didSet { alphaValue = isEnabled ? 1 : 0.45; needsDisplay = true } }
    private(set) var isPressed = false

    /// Fill alpha of a control drawn in the view: darker under the pointer and when pressed, as `PillButton`.
    var controlFill: CGFloat { isPressed ? 0.2 : isHovered && isEnabled ? 0.14 : 0.08 }

    /// Whether the pointer is over the view, checked at drawing time: menus can send a mouse-entered without
    /// a matching exited while rows are laid out, which left rows highlighted.
    var isHovered: Bool {
        guard let window else { return false }
        return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isPressed = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, onClick != nil else { return super.mouseDown(with: event) }
        isPressed = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let fire = isPressed && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        needsDisplay = true
        if fire { onClick?() }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { onClick == nil ? .group : .button }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let onClick else { return false }
        onClick()
        return true
    }
}

/// A full-width menu row. Clickable rows highlight under the pointer, unless they draw a control that does.
class PanelRow: PressableView {
    var indent = 0
    /// Part of a card: rows of a section share one rounded background; the first rounds its top corners and
    /// the last its bottom corners.
    var inCard = false
    var cardTop = false
    var cardBottom = false

    init(height: CGFloat, indent: Int = 0) {
        self.indent = indent
        super.init(frame: NSRect(x: 0, y: 0, width: Panel.width, height: height))
        autoresizingMask = [.width]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Where the row's contents go, after indentation.
    var content: NSRect {
        let left = Panel.inset + Panel.padding + CGFloat(indent) * Panel.indent
        return NSRect(x: left, y: 0, width: bounds.width - left - Panel.inset - Panel.padding, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        if inCard {
            Panel.cardFill.set()
            Panel.roundedPath(bounds.insetBy(dx: Panel.inset, dy: 0), radius: Panel.cardRadius,
                              top: cardTop, bottom: cardBottom).fill()
        }
        if highlightsRow, onClick != nil, isEnabled, isHovered || isPressed {
            Panel.fill(isPressed ? 0.12 : 0.07).set()
            NSBezierPath(roundedRect: bounds.insetBy(dx: Panel.inset + 4, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        drawContent()
    }

    /// False for rows that draw a pop-up or disclosure button, which shows hover and press itself.
    var highlightsRow: Bool { true }

    func drawContent() {}

    func menuItem() -> NSMenuItem {
        let item = NSMenuItem()
        item.view = self
        return item
    }

    /// Disclosure button at the right edge: a round button with a chevron, down when open.
    func drawChevron(open: Bool) {
        let circle = NSRect(x: content.maxX - 20, y: bounds.midY - 10, width: 20, height: 20)
        Panel.fill(controlFill).set()
        NSBezierPath(ovalIn: circle).fill()
        guard let glyph = Panel.symbol(open ? "chevron.down" : "chevron.right", size: 9, color: .secondaryLabelColor) else { return }
        Panel.drawCentered(glyph, in: circle)
    }
}

// MARK: - Current device

/// The current device of one direction: a meter showing its volume, its name, and whether it is the target.
/// Dragging the needle sets the volume; clicking elsewhere on the row opens the list of devices to switch to.
final class MeterRow: PanelRow {
    enum TargetState: Equatable {
        /// No target device configured.
        case none
        case matching
        /// The current device is not the target (or the device an app's Input setting asks for).
        case different
    }

    private var caption: String
    private var device: String
    /// 0...1; nil when the device has no volume control.
    private var level: CGFloat?
    private var state: TargetState
    /// Needle position as drawn; it swings toward the level.
    private var needle: CGFloat = 0
    private var velocity: CGFloat = 0
    private var animation: Timer?
    /// Called with the new level (0...1) while the needle is dragged.
    var onDrag: ((CGFloat) -> Void)?
    private var dragging = false
    /// Switches this direction to its target; shown while `hasTarget`, enabled while `canUseTarget`.
    private let useTarget = PillButton("Use Target")
    var onUseTarget: (() -> Void)? {
        didSet { useTarget.onClick = onUseTarget }
    }
    /// Whether a target device is set.
    var hasTarget = false {
        didSet {
            useTarget.isHidden = !hasTarget
            needsDisplay = true
        }
    }
    /// Whether the target is connected and not the current device.
    var canUseTarget = false {
        didSet { useTarget.isEnabled = canUseTarget }
    }
    /// Whether the list of devices below is open; shown by the chevron.
    var isOpen = false {
        didSet {
            setAccessibilityExpanded(isOpen)
            needsDisplay = true
        }
    }

    init(caption: String, device: String, level: CGFloat?, state: TargetState) {
        self.caption = caption
        self.device = device
        self.level = level
        self.state = state
        super.init(height: 78)
        useTarget.isHidden = true
        addSubview(useTarget)
        updateAccessibility()
    }

    override func layout() {
        super.layout()
        let width = PillButton.width
        useTarget.frame = NSRect(x: content.maxX - width, y: columnTop + Panel.popupHeight + 8, width: width, height: 22)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { onClick == nil ? .group : .button }

    func update(device: String, level: CGFloat?, state: TargetState) {
        self.device = device
        // While dragging, the dragged level stands; the device catches up after the release.
        if !dragging { self.level = level }
        self.state = state
        updateAccessibility()
        animate()
        needsDisplay = true
    }

    private var stateText: String {
        switch state {
        case .none: "No target device set"
        case .matching: "This is the target device"
        case .different: "Not the target device"
        }
    }

    private func updateAccessibility() {
        let volume = level.map { ", volume \(Int($0 * 100))%" } ?? ""
        setAccessibilityLabel("Current \(caption.lowercased()) device: \(device)\(volume). \(stateText)")
        toolTip = stateText
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { animate() } else { animation?.invalidate(); animation = nil }
    }

    private func animate() {
        guard animation == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        animation = timer
    }

    /// Damped spring, so the needle swings up when the menu opens.
    private func step() {
        let target = level ?? 0
        velocity += (target - needle) * 0.12
        velocity *= 0.82
        needle += velocity
        needsDisplay = true
        if abs(target - needle) < 0.001, abs(velocity) < 0.001 {
            animation?.invalidate()
            animation = nil
        }
    }

    private var face: NSRect { NSRect(x: content.minX, y: (bounds.height - 54) / 2, width: 116, height: 54) }
    /// Top of the pop-up and Use Target beside the meter, centered on it as one column.
    private var columnTop: CGFloat { face.midY - (Panel.popupHeight + 8 + 22) / 2 }

    override var highlightsRow: Bool { onClick == nil }

    override func mouseDown(with event: NSEvent) {
        guard level != nil, onDrag != nil, face.contains(convert(event.locationInWindow, from: nil)) else {
            return super.mouseDown(with: event)
        }
        dragging = true
        follow(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return super.mouseDragged(with: event) }
        follow(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return super.mouseUp(with: event) }
        dragging = false
    }

    /// Puts the needle where the pointer is, without the swing, and reports the level.
    private func follow(_ event: NSEvent) {
        let value = Vintage.meterValue(at: convert(event.locationInWindow, from: nil), in: face)
        level = value
        needle = value
        velocity = 0
        updateAccessibility()
        needsDisplay = true
        onDrag?(value)
    }

    override func drawContent() {
        let face = self.face
        // Slightly see-through, so the meter sits in the card instead of on top of it.
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setAlpha(0.4)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            Vintage.drawMeter(face, value: needle, caption: caption)
            context.endTransparencyLayer()
            context.restoreGState()
        }

        // Beside the meter: the device's name (with `onClick`, a prominent pop-up button that opens the list of
        // devices), and Use Target below it. Whether the device is the target is shown by the card's header icon.
        let x = face.maxX + 12
        let nameRect = NSRect(x: x, y: columnTop, width: content.maxX - x, height: Panel.popupHeight)
        let color: NSColor = level == nil && device == "No device" ? .tertiaryLabelColor : .labelColor
        if onClick != nil {
            Panel.drawPopup(text: device, symbol: nil, color: color, open: isOpen, fill: controlFill, in: nameRect,
                            prominent: true)
        } else {
            Panel.draw(device, font: Panel.valueFont, color: color, in: nameRect.insetBy(dx: 10, dy: 0))
        }

    }
}

/// A small heading inside a card, under a hairline unless it comes first, naming the group of rows below it.
final class CaptionRow: PanelRow {
    private let title: String
    private let hairline: Bool

    init(_ title: String, hairline: Bool = true) {
        self.title = title
        self.hairline = hairline
        super.init(height: hairline ? 30 : 22)
        setAccessibilityLabel(title)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func drawContent() {
        if hairline {
            Panel.fill(0.12).set()
            NSRect(x: content.minX, y: 6, width: content.width, height: 0.5).fill()
        }
        Panel.draw(title.uppercased(), font: .systemFont(ofSize: 10, weight: .semibold), color: .secondaryLabelColor,
                   in: NSRect(x: content.minX, y: bounds.height - 17, width: content.width, height: 14))
    }
}

/// A short explanation with an optional button on the right; outside the cards.
final class NoteRow: PanelRow {
    private let text: String
    private let button: PillButton?

    init(_ text: String, button: PillButton? = nil) {
        self.text = text
        self.button = button
        super.init(height: 30)
        if let button { addSubview(button) }
        setAccessibilityLabel(text)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func layout() {
        super.layout()
        guard let button else { return }
        button.frame = NSRect(x: content.maxX - PillButton.width, y: 4, width: PillButton.width, height: 22)
    }

    override func drawContent() {
        let right = button == nil ? content.maxX : content.maxX - PillButton.width - 8
        Panel.draw(text, font: .systemFont(ofSize: 11), color: .secondaryLabelColor,
                   in: NSRect(x: content.minX, y: 0, width: right - content.minX, height: bounds.height))
    }
}

// MARK: - Rows

/// A section title with an optional explanation, and an optional button on the right.
final class SectionRow: PanelRow {
    private let title: String
    private let subtitle: String?
    private let button: PillButton?
    /// SF Symbol drawn before the title.
    private let symbol: String?
    var symbolColor: NSColor = Panel.accent {
        didSet { needsDisplay = true }
    }

    init(_ title: String, subtitle: String? = nil, symbol: String? = nil, button: PillButton? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.button = button
        super.init(height: subtitle == nil ? 28 : 40)
        if let button { addSubview(button) }
        setAccessibilityLabel([title, subtitle].compactMap { $0 }.joined(separator: ". "))
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func layout() {
        super.layout()
        guard let button else { return }
        button.frame = NSRect(x: content.maxX - PillButton.width, y: 10, width: PillButton.width, height: 22)
    }

    override func drawContent() {
        let right = button == nil ? content.maxX : content.maxX - PillButton.width - 8
        var left = content.minX
        if let symbol, let glyph = Panel.symbol(symbol, size: 11, color: symbolColor) {
            Panel.drawCentered(glyph, in: NSRect(x: left, y: 8, width: 16, height: 16))
            left += 22
        }
        Panel.draw(title, font: .systemFont(ofSize: 13, weight: .bold), color: .labelColor,
                   in: NSRect(x: left, y: 8, width: right - left, height: 16))
        if let subtitle {
            Panel.draw(subtitle, font: .systemFont(ofSize: 11), color: .secondaryLabelColor,
                       in: NSRect(x: left, y: 23, width: right - left, height: 14))
        }
    }
}

/// A setting with its current value on the right; clicking shows or hides the choices below it.
final class ValueRow: PanelRow {
    private let title: String
    private let value: String
    /// Shown in place of `value` when set; `value` is then only the accessibility value.
    private let symbol: NSImage?
    private let warning: Bool
    private let open: Bool

    init(_ title: String, value: String, symbol: NSImage? = nil, warning: Bool = false, open: Bool, indent: Int = 0) {
        self.title = title
        self.value = value
        self.symbol = symbol
        self.warning = warning
        self.open = open
        super.init(height: 28, indent: indent)
        setAccessibilityLabel("\(title): \(value)")
        setAccessibilityExpanded(open)
        if symbol != nil { toolTip = value }
    }

    override var highlightsRow: Bool { false }

    /// The title, and the value as a pop-up button on the right.
    override func drawContent() {
        let popup = NSRect(x: content.maxX - Panel.popupWidth, y: bounds.midY - Panel.popupHeight / 2,
                           width: Panel.popupWidth, height: Panel.popupHeight)
        Panel.draw(title, font: Panel.titleFont, color: .labelColor,
                   in: NSRect(x: content.minX, y: 0, width: popup.minX - 10 - content.minX, height: bounds.height))
        let text = symbol == nil ? value : nil
        Panel.drawPopup(text: text, symbol: symbol, color: warning ? .systemRed : .labelColor, open: open,
                        fill: controlFill, in: popup)
    }
}

/// One choice in an open list: a radio dot, filled when chosen.
final class ChoiceRow: PanelRow {
    private let title: String
    private let selected: Bool

    init(_ title: String, selected: Bool, indent: Int) {
        self.title = title
        self.selected = selected
        super.init(height: 24, indent: indent)
        setAccessibilityLabel(title)
        setAccessibilitySelected(selected)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }

    override func drawContent() {
        let dot = NSRect(x: content.minX + 2, y: bounds.midY - 6, width: 12, height: 12)
        if selected {
            Panel.accent.set()
            NSBezierPath(ovalIn: dot).fill()
            NSColor.white.set()
            NSBezierPath(ovalIn: dot.insetBy(dx: 4, dy: 4)).fill()
        } else {
            Panel.fill(0.35).set()
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.stroke()
        }
        Panel.draw(title, font: Panel.valueFont, color: .labelColor,
                   in: NSRect(x: dot.maxX + 8, y: 0, width: content.maxX - dot.maxX - 8, height: bounds.height))
    }
}

/// A setting that is on or off, with a switch on the right; clicking anywhere on the row flips it.
final class SwitchRow: PanelRow {
    private let title: String
    private let subtitle: String?
    private let isOn: Bool

    init(_ title: String, subtitle: String? = nil, isOn: Bool, indent: Int = 0) {
        self.title = title
        self.subtitle = subtitle
        self.isOn = isOn
        super.init(height: subtitle == nil ? 28 : 38, indent: indent)
        setAccessibilityLabel(title)
        setAccessibilityValue(isOn ? "on" : "off")
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }

    override func drawContent() {
        let track = NSRect(x: content.maxX - 30, y: bounds.midY - 9, width: 30, height: 18)
        (isOn ? Panel.accent : Panel.fill(0.18)).set()
        NSBezierPath(roundedRect: track, xRadius: 9, yRadius: 9).fill()
        let knob = NSRect(x: isOn ? track.maxX - 16 : track.minX + 2, y: track.minY + 2, width: 14, height: 14)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.3)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.set()
        NSColor.white.set()
        NSBezierPath(ovalIn: knob).fill()
        NSGraphicsContext.restoreGraphicsState()

        let width = track.minX - 10 - content.minX
        if let subtitle {
            Panel.draw(title, font: Panel.titleFont, color: .labelColor, in: NSRect(x: content.minX, y: 4, width: width, height: 16))
            Panel.draw(subtitle, font: .systemFont(ofSize: 11), color: .secondaryLabelColor,
                       in: NSRect(x: content.minX, y: 20, width: width, height: 14))
        } else {
            Panel.draw(title, font: Panel.titleFont, color: .labelColor,
                       in: NSRect(x: content.minX, y: 0, width: width, height: bounds.height))
        }
    }
}

/// A labelled volume slider with its percentage on the right.
final class SliderRow: PanelRow {
    let slider: SliderControl
    private let title: String

    init(_ title: String, slider: SliderControl, indent: Int = 0) {
        self.title = title
        self.slider = slider
        super.init(height: 28, indent: indent)
        addSubview(slider)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func layout() {
        super.layout()
        slider.frame = NSRect(x: content.minX + 64, y: 0, width: content.width - 64, height: bounds.height)
    }

    override func drawContent() {
        Panel.draw(title, font: Panel.valueFont, color: .labelColor,
                   in: NSRect(x: content.minX, y: 0, width: 60, height: bounds.height))
    }
}

/// An app: icon, name, a green dot while it plays, and its changed settings on the right.
final class AppRow: PanelRow {
    private let icon: NSImage?
    private let name: String
    private let playing: Bool
    private let summary: String?
    private let open: Bool

    init(icon: NSImage?, name: String, playing: Bool, summary: String?, open: Bool) {
        self.icon = icon
        self.name = name
        self.playing = playing
        self.summary = summary
        self.open = open
        super.init(height: 28)
        toolTip = summary
        setAccessibilityLabel([name, playing ? "playing" : nil, summary].compactMap { $0 }.joined(separator: ", "))
        setAccessibilityExpanded(open)
    }

    override var highlightsRow: Bool { false }

    override func drawContent() {
        icon?.draw(in: NSRect(x: content.minX, y: bounds.midY - 9, width: 18, height: 18),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let nameX = content.minX + 26
        let nameWidth = min(Panel.textWidth(name, font: Panel.titleFont) + 2, content.width * 0.5)
        Panel.draw(name, font: Panel.titleFont, color: .labelColor,
                   in: NSRect(x: nameX, y: 0, width: nameWidth, height: bounds.height))
        if playing {
            Vintage.drawLamp(at: NSPoint(x: nameX + nameWidth + 9, y: bounds.midY), radius: 2.5, color: Vintage.lampGreen, lit: true)
        }
        if let summary {
            let x = nameX + nameWidth + 20
            Panel.draw(summary, font: .systemFont(ofSize: 11), color: Panel.accent,
                       in: NSRect(x: x, y: 0, width: content.maxX - 28 - x, height: bounds.height), alignment: .right)
        }
        drawChevron(open: open)
    }
}

/// A row of buttons, aligned right.
final class ButtonsRow: PanelRow {
    private let buttons: [PillButton]

    init(_ buttons: [PillButton], indent: Int = 0) {
        self.buttons = buttons
        super.init(height: 34, indent: indent)
        buttons.forEach(addSubview)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func layout() {
        super.layout()
        var x = content.maxX
        for button in buttons.reversed() {
            x -= PillButton.width
            button.frame = NSRect(x: x, y: 6, width: PillButton.width, height: 22)
            x -= 8
        }
    }
}

/// Space between cards.
final class SpacerRow: PanelRow {
    init() { super.init(height: 8) }

    override func isAccessibilityElement() -> Bool { false }
}

// MARK: - Controls

/// A capsule button.
final class PillButton: PressableView {
    private let title: String
    private static let font = NSFont.systemFont(ofSize: 11, weight: .medium)

    init(_ title: String) {
        self.title = title
        super.init(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Every pill button has this width, whatever its title; longer titles are cut short.
    static let width: CGFloat = 104

    override func draw(_ dirtyRect: NSRect) {
        Panel.fill(isPressed ? 0.2 : isHovered && isEnabled ? 0.14 : 0.08).set()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        Panel.draw(title, font: Self.font, color: .labelColor, in: bounds.insetBy(dx: 8, dy: 0), alignment: .center)
    }
}

/// A horizontal slider with its value on the right. Reports every change while dragging; `step` snaps the value.
final class SliderControl: PressableView {
    private(set) var percent: Int
    private let range: ClosedRange<Int>
    private let step: Int
    var onChange: ((Int) -> Void)?
    var onCommit: ((Int) -> Void)?
    private var dragging = false
    var isDragging: Bool { dragging }

    init(percent: Int, range: ClosedRange<Int> = 0...100, step: Int = 1, label: String) {
        self.percent = percent
        self.range = range
        self.step = step
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        setAccessibilityLabel(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityValue() -> Any? { "\(percent)%" }
    override func accessibilityPerformIncrement() -> Bool { set(percent + max(step, 5), commit: true); return true }
    override func accessibilityPerformDecrement() -> Bool { set(percent - max(step, 5), commit: true); return true }

    private var track: NSRect { NSRect(x: 7, y: bounds.midY - 2, width: bounds.width - 58, height: 4) }

    /// Updates the displayed value without reporting a change (ignored while dragging).
    func setPercent(_ value: Int) {
        guard !dragging else { return }
        percent = value
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = self.track
        let fraction = CGFloat(percent - range.lowerBound) / CGFloat(max(1, range.upperBound - range.lowerBound))
        Panel.fill(0.15).set()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        Panel.accent.set()
        NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: track.width * fraction, height: track.height),
                     xRadius: 2, yRadius: 2).fill()
        let knob = NSRect(x: track.minX + track.width * fraction - 7, y: bounds.midY - 7, width: 14, height: 14)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.set()
        NSColor(white: dragging ? 0.9 : 1, alpha: 1).set()
        NSBezierPath(ovalIn: knob).fill()
        NSGraphicsContext.restoreGraphicsState()
        Panel.draw("\(percent)%", font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor,
                   in: NSRect(x: bounds.maxX - 40, y: 0, width: 40, height: bounds.height), alignment: .right)
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        follow(event)
    }

    override func mouseDragged(with event: NSEvent) { follow(event) }

    override func mouseUp(with event: NSEvent) {
        dragging = false
        needsDisplay = true
        onCommit?(percent)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.5 else { return }
        set(percent + (delta > 0 ? 1 : -1) * max(step, 2), commit: true)
    }

    private func follow(_ event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        let fraction = (x - track.minX) / track.width
        set(range.lowerBound + Int((fraction * CGFloat(range.upperBound - range.lowerBound)).rounded()), commit: false)
    }

    private func set(_ value: Int, commit: Bool) {
        let snapped = Int((Double(value) / Double(step)).rounded()) * step
        let clamped = min(range.upperBound, max(range.lowerBound, snapped))
        if clamped != percent {
            percent = clamped
            needsDisplay = true
            onChange?(percent)
        }
        if commit { onCommit?(percent) }
    }
}
