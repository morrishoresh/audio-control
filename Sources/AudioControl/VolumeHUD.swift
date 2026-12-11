import AppKit

/// On-screen volume indicator like the one macOS shows for the volume keys: a panel at the top right of the screen
/// with a title, a speaker icon and a level bar. Shown by `show`, fades out after a moment without changes.
@MainActor
final class VolumeHUD {
    private static let size = NSSize(width: 260, height: 62)
    private static let margin: CGFloat = 8
    private static let visibleFor: TimeInterval = 1.5
    private static let fadeDuration: TimeInterval = 0.3

    private var panel: NSPanel?
    private let titleField = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let bar = LevelBar()
    private var hideTimer: Timer?

    var isVisible: Bool { hideTimer != nil }

    /// Shows `percent` (nil: level not known yet, the bar keeps its last value) and restarts the fade-out delay.
    func show(title: String, percent: Int?) {
        let panel = self.panel ?? makePanel()
        titleField.stringValue = title
        if let percent { setLevel(percent) }
        position(panel)
        panel.animator().alphaValue = 1
        panel.orderFrontRegardless()
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: Self.visibleFor, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    /// Updates the level while the HUD is visible, without extending how long it stays.
    func update(percent: Int) {
        guard isVisible else { return }
        setLevel(percent)
    }

    private func setLevel(_ percent: Int) {
        let clamped = min(100, max(0, percent))
        bar.fraction = CGFloat(clamped) / 100
        let symbol = switch clamped {
        case 0: "speaker.slash.fill"
        case 1...33: "speaker.wave.1.fill"
        case 34...66: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Volume \(clamped)%")
        bar.setAccessibilityValue(clamped)
    }

    private func hide() {
        hideTimer = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                if !self.isVisible { panel.orderOut(nil) }
            }
        }
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(
            x: frame.maxX - Self.size.width - Self.margin,
            y: frame.maxY - Self.size.height - Self.margin
        ))
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0

        let content = NSView(frame: NSRect(origin: .zero, size: Self.size))
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        titleField.textColor = .labelColor
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        icon.contentTintColor = .labelColor
        icon.imageAlignment = .alignLeft
        bar.setAccessibilityRole(.levelIndicator)
        bar.setAccessibilityLabel("Volume")
        for view in [titleField, icon, bar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            titleField.topAnchor.constraint(equalTo: content.topAnchor, constant: 11),
            icon.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            bar.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            bar.heightAnchor.constraint(equalToConstant: 6),
        ])

        let cornerRadius: CGFloat = 18
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: content.frame)
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            panel.contentView = glass
        } else {
            let blur = NSVisualEffectView(frame: content.frame)
            blur.material = .hudWindow
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = cornerRadius
            blur.layer?.masksToBounds = true
            content.frame = blur.bounds
            content.autoresizingMask = [.width, .height]
            blur.addSubview(content)
            panel.contentView = blur
        }
        self.panel = panel
        return panel
    }
}

/// Capsule track filled to `fraction`.
private final class LevelBar: NSView {
    var fraction: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        guard fraction > 0 else { return }
        var filled = bounds
        filled.size.width = max(bounds.height, bounds.width * fraction)
        NSColor.labelColor.setFill()
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }
}
