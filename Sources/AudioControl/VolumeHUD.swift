import AppKit
import os

/// On-screen volume indicator like the one macOS shows for the volume keys: a panel at the top right of the screen
/// with a title, a speaker icon and the menu's slider. Shown by `show`, fades out after a moment without changes,
/// but not while the pointer is over it: its slider can be dragged to go on changing the volume.
@MainActor
final class VolumeHUD {
    private static let size = NSSize(width: 260, height: 66)
    private static let margin: CGFloat = 8
    private static let visibleFor: TimeInterval = 1.5
    private static let fadeDuration: TimeInterval = 0.3

    private var panel: NSPanel?
    private let titleField = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let slider = SliderControl(percent: 0, label: "Volume")
    private var hideTimer: Timer?

    var isVisible: Bool { hideTimer != nil }
    /// Called with the new level while the slider is dragged or scrolled.
    var onChange: ((Int) -> Void)?
    /// Title of a `show` that had no level yet, and when it was asked for; shown by the next `update`.
    private var waiting: (title: String, since: Date)?

    /// Shows `percent` and restarts the fade-out delay. With nil (level not known yet), waits for `update`
    /// instead of showing a wrong level; while visible, keeps the current level.
    func show(title: String, percent: Int?) {
        Logger(subsystem: "com.morrishoresh.AudioControl", category: "hud").notice("DBG show \(String(describing: percent), privacy: .public) visible \(self.isVisible)")
        guard percent != nil || isVisible else {
            waiting = (title, Date())
            return
        }
        waiting = nil
        // A panel left on another Space despite canJoinAllSpaces is replaced, so it opens on the current one.
        if let stale = self.panel, !stale.isOnActiveSpace {
            stale.orderOut(nil)
            self.panel = nil
        }
        let panel = self.panel ?? makePanel()
        titleField.stringValue = title
        if let percent { setLevel(percent) }
        position(panel)
        panel.animator().alphaValue = 1
        panel.orderFrontRegardless()
        restartHideTimer()
    }

    private func restartHideTimer() {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: Self.visibleFor, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideUnlessInUse() }
        }
    }

    /// Stays while the slider is dragged or the pointer is over the panel, and looks again after the same delay.
    private func hideUnlessInUse() {
        if let panel, slider.isDragging || NSMouseInRect(NSEvent.mouseLocation, panel.frame, false) {
            restartHideTimer()
        } else {
            hide()
        }
    }

    /// Updates the level while the HUD is visible, or shows it if a `show` is waiting for the level.
    func update(percent: Int) {
        Logger(subsystem: "com.morrishoresh.AudioControl", category: "hud").notice("DBG update \(percent) waiting \(String(describing: self.waiting), privacy: .public) visible \(self.isVisible)")
        if let waiting, Date().timeIntervalSince(waiting.since) < Self.visibleFor {
            show(title: waiting.title, percent: percent)
        } else if isVisible {
            setLevel(percent)
        }
        waiting = nil
    }

    private func setLevel(_ percent: Int) {
        let clamped = min(100, max(0, percent))
        slider.setPercent(clamped)
        let symbol = switch clamped {
        case 0: "speaker.slash.fill"
        case 1...33: "speaker.wave.1.fill"
        case 34...66: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
        icon.image = Panel.symbol(symbol, size: 12, color: .secondaryLabelColor)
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
        // Non-activating: dragging the slider leaves the frontmost app frontmost.
        panel.ignoresMouseEvents = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0

        let content = NSView(frame: NSRect(origin: .zero, size: Self.size))
        titleField.font = Panel.titleFont
        titleField.textColor = .labelColor
        icon.imageAlignment = .alignLeft
        slider.onChange = { [weak self] percent in
            guard let self else { return }
            self.setLevel(percent)
            self.onChange?(percent)
            self.restartHideTimer()
        }
        for view in [titleField, icon, slider] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Panel.padding + 4),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -Panel.padding - 4),
            titleField.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            icon.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Panel.padding + 4),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 2),
            slider.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Panel.padding - 4),
            slider.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            slider.heightAnchor.constraint(equalToConstant: 28),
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
