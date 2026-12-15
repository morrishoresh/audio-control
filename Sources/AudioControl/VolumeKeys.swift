import AppKit
import os

/// Takes the volume keys while `shouldHandle` says so (Music is playing): they are blocked, so the system volume
/// does not change, and reported to `onStep` instead. Uses an event tap, which needs the Accessibility permission.
@MainActor
final class VolumeKeys {
    /// Steps per key press: 1% each, or one level each for receivers under network control.
    static let step = 1

    /// NX_SYSDEFINED: media keys arrive as system-defined events.
    private static let systemDefined = CGEventType(rawValue: 14)!
    /// Subtype of media key events (NX_SUBTYPE_AUX_CONTROL_BUTTONS).
    private static let auxControlButtons: Int16 = 8
    /// NX_KEYTYPE_SOUND_UP, NX_KEYTYPE_SOUND_DOWN.
    private static let soundUp = 0
    private static let soundDown = 1
    /// Key state in data1 for a press (NX_KEYDOWN); a release is NX_KEYUP.
    private static let keyDown = 0x0A

    /// Checked on every volume key press.
    var shouldHandle: () -> Bool = { false }
    /// Called with +step or -step for every press (including key repeats) that is handled.
    var onStep: (Int) -> Void = { _ in }

    private let log = Logger(subsystem: "com.morrishoresh.AudioControl", category: "volume-keys")
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Retries creating the tap until the Accessibility permission is granted.
    private var retryTimer: Timer?
    private var prompted = false

    init() {
        // The tap can stop receiving events after sleep or a session switch without being reported as disabled.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restart() }
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        }
    }

    /// Creates the tap, asking for the Accessibility permission the first time it is missing.
    func start() {
        guard tap == nil else { return }
        if !AXIsProcessTrusted() {
            if !prompted {
                prompted = true
                log.info("Asking for the Accessibility permission")
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
            }
            scheduleRetry()
            return
        }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let keys = Unmanaged<VolumeKeys>.fromOpaque(refcon).takeUnretainedValue()
            let consumed = MainActor.assumeIsolated { keys.handle(type, event) }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << Self.systemDefined.rawValue,
            callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            log.error("Could not create the volume key event tap")
            scheduleRetry()
            return
        }
        retryTimer?.invalidate()
        retryTimer = nil
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.tap = tap
        self.source = source
        log.info("Volume key event tap started")
    }

    /// Recreates the tap.
    func restart() {
        stop()
        start()
    }

    private func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted() else { return }
                self.retryTimer?.invalidate()
                self.retryTimer = nil
                self.start()
            }
        }
    }

    /// Returns true to block the event.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type == Self.systemDefined, let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == Self.auxControlButtons else { return false }
        let key = (nsEvent.data1 & 0xFFFF_0000) >> 16
        guard key == Self.soundUp || key == Self.soundDown else { return false }
        let handled = shouldHandle()
        log.notice("DBG key \(key) data1 \(String(nsEvent.data1, radix: 16), privacy: .public) handled \(handled)")
        guard handled else { return false }
        if (nsEvent.data1 & 0xFF00) >> 8 == Self.keyDown {
            onStep(key == Self.soundUp ? Self.step : -Self.step)
        }
        return true
    }
}
