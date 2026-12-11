import AppKit

/// Drawing for the menu's vintage touches: backlit needle meters and lamps.
/// All drawing assumes a flipped coordinate system (y grows downward).
enum Vintage {
    static let lampGreen = NSColor(srgbRed: 0.35, green: 0.95, blue: 0.40, alpha: 1)
    static let lampRed = NSColor(srgbRed: 1.00, green: 0.22, blue: 0.16, alpha: 1)

    static func labelFont(_ size: CGFloat) -> NSFont {
        NSFont(name: "AvenirNextCondensed-DemiBold", size: size) ?? .systemFont(ofSize: size, weight: .semibold)
    }

    static func dialFont(_ size: CGFloat) -> NSFont {
        NSFont(name: "AvenirNextCondensed-Medium", size: size) ?? .systemFont(ofSize: size, weight: .medium)
    }

    // MARK: - Text

    static func drawText(_ text: String, font: NSFont, color: NSColor, in rect: NSRect,
                         alignment: NSTextAlignment = .left, kern: CGFloat = 0) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let string = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style, .kern: kern,
        ])
        let height = ceil(font.ascender - font.descender)
        string.draw(with: NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static func textWidth(_ text: String, font: NSFont, kern: CGFloat = 0) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: font, .kern: kern]).size().width)
    }

    // MARK: - Lamps

    static func drawLamp(at center: NSPoint, radius: CGFloat, color: NSColor, lit: Bool) {
        let bezel = NSBezierPath(ovalIn: NSRect(x: center.x - radius - 1.5, y: center.y - radius - 1.5,
                                                width: 2 * radius + 3, height: 2 * radius + 3))
        NSGradient(starting: NSColor(white: 0.35, alpha: 1), ending: NSColor(white: 0.9, alpha: 1))?.draw(in: bezel, angle: 90)
        let lens = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
        if lit {
            NSGraphicsContext.saveGraphicsState()
            let glow = NSShadow()
            glow.shadowColor = color
            glow.shadowBlurRadius = radius * 2.2
            glow.set()
            color.set()
            lens.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGradient(starting: NSColor.white.blended(withFraction: 0.35, of: color) ?? color, ending: color)?
                .draw(in: lens, relativeCenterPosition: NSPoint(x: -0.3, y: 0.3))
        } else {
            NSGradient(starting: color.blended(withFraction: 0.72, of: .black) ?? color,
                       ending: color.blended(withFraction: 0.88, of: .black) ?? color)?
                .draw(in: lens, relativeCenterPosition: NSPoint(x: -0.3, y: 0.3))
        }
    }

    // MARK: - Meter

    /// Point at `distance` from `center` in direction `angle` (radians clockwise from up, flipped coordinates).
    static func point(_ center: NSPoint, _ angle: CGFloat, _ distance: CGFloat) -> NSPoint {
        NSPoint(x: center.x + sin(angle) * distance, y: center.y - cos(angle) * distance)
    }

    /// Needle pivot (below the face), scale radius and half the scale's sweep (radians) of a meter drawn in `rect`.
    static func meterGeometry(_ rect: NSRect) -> (pivot: NSPoint, radius: CGFloat, sweep: CGFloat) {
        (NSPoint(x: rect.midX, y: rect.maxY + rect.height * 0.32), rect.height * 1.02, 46 * .pi / 180)
    }

    /// The reading (0...1) the needle of a meter drawn in `rect` shows when it points at `point`.
    static func meterValue(at point: NSPoint, in rect: NSRect) -> CGFloat {
        let (pivot, _, sweep) = meterGeometry(rect)
        let angle = atan2(point.x - pivot.x, pivot.y - point.y)
        return min(1, max(0, (angle + sweep) / (2 * sweep)))
    }

    /// A backlit needle meter reading 0...1 (nil: no reading, needle at rest).
    static func drawMeter(_ rect: NSRect, value: CGFloat, caption: String) {
        let face = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        // Warm backlight, brightest low in the middle where the lamp sits.
        NSGradient(colorsAndLocations:
            (NSColor(srgbRed: 1.00, green: 0.90, blue: 0.62, alpha: 1), 0),
            (NSColor(srgbRed: 0.96, green: 0.74, blue: 0.38, alpha: 1), 0.7),
            (NSColor(srgbRed: 0.88, green: 0.64, blue: 0.36, alpha: 1), 1))?
            .draw(in: face, relativeCenterPosition: NSPoint(x: 0, y: -0.6))

        NSGraphicsContext.saveGraphicsState()
        face.addClip()
        let (pivot, radius, sweep) = meterGeometry(rect)
        func angle(_ v: CGFloat) -> CGFloat { -sweep + 2 * sweep * v }

        // Scale arc, red zone at the top end.
        let ink = NSColor(srgbRed: 0.15, green: 0.1, blue: 0.08, alpha: 1)
        let arc = NSBezierPath()
        arc.appendArc(withCenter: pivot, radius: radius, startAngle: -90 - 46, endAngle: -90 + 46 * 0.6, clockwise: false)
        arc.lineWidth = 1
        ink.set()
        arc.stroke()
        let red = NSBezierPath()
        red.appendArc(withCenter: pivot, radius: radius + 1.2, startAngle: -90 + 46 * 0.6, endAngle: -90 + 46, clockwise: false)
        red.lineWidth = 3.5
        NSColor(srgbRed: 0.80, green: 0.12, blue: 0.08, alpha: 1).set()
        red.stroke()

        for step in 0...10 {
            let v = CGFloat(step) / 10
            let a = angle(v)
            let major = step % 2 == 0
            let tick = NSBezierPath()
            tick.move(to: point(pivot, a, radius))
            tick.line(to: point(pivot, a, radius - (major ? 6 : 3.5)))
            tick.lineWidth = major ? 1.1 : 0.7
            (v > 0.8 ? NSColor(srgbRed: 0.75, green: 0.1, blue: 0.06, alpha: 1) : ink).set()
            tick.stroke()
            if major {
                let label = point(pivot, a, radius + 7)
                drawText("\(step)", font: dialFont(8), color: v > 0.8 ? NSColor(srgbRed: 0.7, green: 0.08, blue: 0.05, alpha: 1) : ink,
                         in: NSRect(x: label.x - 8, y: label.y - 5, width: 16, height: 10), alignment: .center)
            }
        }
        drawText(caption, font: labelFont(8), color: ink.withAlphaComponent(0.85),
                 in: NSRect(x: rect.minX, y: rect.maxY - 17, width: rect.width, height: 10), alignment: .center, kern: 1.5)

        // Needle.
        let needle = NSBezierPath()
        needle.move(to: pivot)
        needle.line(to: point(pivot, angle(value), radius + 3))
        needle.lineWidth = 1.1
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = NSSize(width: 1.5, height: -1.5)
        shadow.set()
        NSColor(srgbRed: 0.1, green: 0.08, blue: 0.08, alpha: 1).set()
        needle.stroke()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()

        NSColor(white: 0, alpha: 0.3).set()
        face.lineWidth = 1
        face.stroke()
    }
}
