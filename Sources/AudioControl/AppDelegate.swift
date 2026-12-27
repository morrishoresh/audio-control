import AppKit
import ServiceManagement
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let volumeChoices = stride(from: 10, through: 100, by: 10).map { $0 }
    /// Bluetooth devices often reconnect a few seconds after wake/login, so keep looking for a while.
    private static let retryInterval: TimeInterval = 1
    private static let maxAttempts = 20

    /// Bundle ID the app had before it was renamed; its settings are copied over once.
    private static let legacyDefaultsDomain = "com.morrishoresh.AudioAutoSwitch"
    private static let legacyKeys = [
        "targetDeviceUID", "targetDeviceName", "targetVolume", "targetInputUID", "targetInputName", "targetInputVolume",
    ]

    private let log = Logger(subsystem: "com.morrishoresh.AudioControl", category: "switch")
    private let defaults = UserDefaults.standard
    private var statusItem: NSStatusItem!
    private var retryTimer: Timer?
    private var attempts = 0
    private var pending: [Direction] = []
    private let router = AppAudioRouter()
    private let playerState = PlayerStateMonitor()
    private let musicVolume = MusicVolume()
    private let volumeKeys = VolumeKeys()
    private let volumeHUD = VolumeHUD()
    private let connectGuard = ConnectSwitchGuard()
    /// Open lists and apps in the menu, e.g. "target.Output", "app.<bundle ID>", "app.<bundle ID>.Input".
    private var expanded: Set<String> = []
    private var menuIsOpen = false
    /// The current-device rows of the open menu, kept across rebuilds so the needles do not swing up again.
    private var meterRows: [Direction: MeterRow] = [:]
    /// Headers of the Current Output and Current Input cards, whose icons show whether the device is the target.
    private var currentHeaders: [Direction: SectionRow] = [:]
    /// Music's slider in the open menu, re-read every second so changes made elsewhere (volume keys) show up.
    private weak var musicSlider: SliderControl?
    /// Refreshes the meters and Music's slider while the menu is open.
    private var pollTimer: Timer?

    private func volumeKey(_ direction: Direction) -> String {
        direction == .output ? "targetVolume" : "targetInputVolume"
    }

    /// Volume percentage (10–100) applied to the target device, or nil to leave volume and mute unchanged.
    /// Defaults to nil. Stored as 0 for nil.
    private func blockedKey(_ direction: Direction) -> String { "connectSwitchBlocked.\(direction.label)" }

    /// Devices, by UID with their names, that macOS may not switch to as they connect. Empty by default.
    private func connectSwitchBlocked(_ direction: Direction) -> [String: String] {
        defaults.dictionary(forKey: blockedKey(direction)) as? [String: String] ?? [:]
    }

    private func setConnectSwitchBlocked(_ direction: Direction, _ device: AudioDevice, _ blocked: Bool) {
        var all = connectSwitchBlocked(direction)
        all[device.uid] = blocked ? device.name : nil
        defaults.set(all, forKey: blockedKey(direction))
    }

    private func targetVolume(_ direction: Direction) -> Int? {
        let stored = defaults.integer(forKey: volumeKey(direction))
        return stored == 0 ? nil : stored
    }

    private func setTargetVolume(_ direction: Direction, _ percent: Int?) {
        defaults.set(percent ?? 0, forKey: volumeKey(direction))
    }

    private func targetVolumeLabel(_ direction: Direction) -> String {
        targetVolume(direction).map { "\($0)%" } ?? "Don't Change"
    }

    private func uidKey(_ direction: Direction) -> String {
        direction == .output ? "targetDeviceUID" : "targetInputUID"
    }

    private func nameKey(_ direction: Direction) -> String {
        direction == .output ? "targetDeviceName" : "targetInputName"
    }

    private func targetUID(_ direction: Direction) -> String? {
        defaults.string(forKey: uidKey(direction))
    }

    private func targetName(_ direction: Direction) -> String? {
        defaults.string(forKey: nameKey(direction))
    }

    /// A target that was blocked from switching on connect is unblocked: the target always switches.
    private func setTarget(_ direction: Direction, uid: String?, name: String?) {
        defaults.set(uid, forKey: uidKey(direction))
        defaults.set(name, forKey: nameKey(direction))
        if let uid, connectSwitchBlocked(direction)[uid] != nil {
            var blocked = connectSwitchBlocked(direction)
            blocked[uid] = nil
            defaults.set(blocked, forKey: blockedKey(direction))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        migrateLegacySettings()
        playerState.readInitialState()
        startVolumeKeys()
        router.globalInputTarget = { [weak self] in self?.targetUID(.input) }
        router.onInputChange = { [weak self] in self?.updateIcon() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        connectGuard.blocks = { [weak self] direction, uid in self?.connectSwitchBlocked(direction)[uid] != nil }
        connectGuard.allowedUID = { [weak self] in self?.expectedUID($0) }
        connectGuard.start()
        AudioDevices.observeChanges { [weak self] in
            MainActor.assumeIsolated {
                self?.connectGuard.check()
                self?.updateIcon()
                self?.updateMeters()
                self?.router.refresh()
            }
        }

        log.info("Launched")
        applyWithRetry()
        router.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        router.stopAll()
    }

    /// The volume keys change Music's volume instead of the system volume while Music is playing.
    private func startVolumeKeys() {
        volumeKeys.shouldHandle = { [weak self] in self?.playerState.isPlaying(MusicVolume.bundleID) ?? false }
        volumeKeys.onStep = { [weak self] delta in
            guard let self else { return }
            musicVolume.adjust(by: delta)
            // A receiver also connected over Bluetooth reports its new level to macOS, which shows its own indicator.
            if let receiver = musicVolume.networkReceiver, AudioDevices.isBluetoothOutputConnected(named: receiver) {
                return
            }
            volumeHUD.show(title: "Music", percent: musicVolume.cached)
        }
        musicVolume.onReport = { [weak self] percent in self?.volumeHUD.update(percent: percent) }
        // Dragging the indicator's slider after the keys works like Music's slider in the menu.
        volumeHUD.onChange = { [weak self] percent in self?.setMusicVolume(name: "Music", percent) }
        // The tap can stop receiving events without being reported as disabled; recreating it recovers.
        playerState.onStartPlaying = { [weak self] bundleID in
            guard MusicVolume.handles(bundleID) else { return }
            self?.volumeKeys.restart()
            // Known before the first key press, so the volume indicator opens at the right level.
            self?.musicVolume.refresh { _ in }
        }
        volumeKeys.start()
    }

    @objc private func didWake() {
        log.info("Woke from sleep")
        applyWithRetry()
        router.rebuild()
    }

    private func migrateLegacySettings() {
        let migratedKey = "migratedLegacySettings"
        guard !defaults.bool(forKey: migratedKey) else { return }
        if let legacy = UserDefaults(suiteName: Self.legacyDefaultsDomain) {
            for key in Self.legacyKeys where defaults.object(forKey: key) == nil {
                if let value = legacy.object(forKey: key) {
                    defaults.set(value, forKey: key)
                }
            }
        }
        defaults.set(true, forKey: migratedKey)
    }

    // MARK: - Switching

    private func applyWithRetry() {
        retryTimer?.invalidate()
        attempts = 0
        pending = Direction.allCases.filter { targetUID($0) != nil }
        if applyPending() { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: Self.retryInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                if self.applyPending() {
                    timer.invalidate()
                }
            }
        }
    }

    /// Applies each pending target that is connected. Returns true when nothing is left to retry.
    private func applyPending() -> Bool {
        attempts += 1
        pending = pending.filter { !apply($0) }
        guard !pending.isEmpty else { return true }
        guard attempts >= Self.maxAttempts else { return false }
        for direction in pending {
            let target = targetName(direction) ?? targetUID(direction) ?? "none"
            log.info("\(direction.label, privacy: .public) target \(target, privacy: .public) not connected, doing nothing")
        }
        pending = []
        return true
    }

    /// Returns true if the target device was found (whether or not every step succeeded).
    private func apply(_ direction: Direction) -> Bool {
        guard let uid = targetUID(direction) else { return true }
        if direction == .input, router.inputOverrideUID != nil {
            log.info("Input held by a per-app override, global target applied when it ends")
            return true
        }
        guard let device = AudioDevices.devices(direction).first(where: { $0.uid == uid }) else { return false }

        if AudioDevices.defaultDeviceID(direction) != device.id, !AudioDevices.setDefault(device.id, direction) {
            log.error("Failed to set default \(direction.label, privacy: .public) to \(device.name, privacy: .public)")
        }
        if direction == .output, AudioDevices.systemOutputDeviceID() != device.id, !AudioDevices.setSystemOutput(device.id) {
            log.error("Failed to set sound effects output to \(device.name, privacy: .public)")
        }
        guard let volume = targetVolume(direction) else {
            log.info("\(direction.label, privacy: .public) switched to \(device.name, privacy: .public), volume unchanged")
            return true
        }
        if !AudioDevices.setVolume(device.id, direction, Float32(volume) / 100) {
            log.error("\(device.name, privacy: .public) has no settable \(direction.label, privacy: .public) volume")
        }
        AudioDevices.unmute(device.id, direction)
        log.info("\(direction.label, privacy: .public) switched to \(device.name, privacy: .public) at \(volume)%")
        return true
    }

    // MARK: - Icon

    /// Normal speaker when every configured target is the current device, warning badge otherwise.
    private func updateIcon() {
        let lines = Direction.allCases.map { direction in
            let currentID = AudioDevices.defaultDeviceID(direction)
            let current = AudioDevices.devices(direction).first { $0.id == currentID }
            return "\(direction.label): \(current?.name ?? "unknown")"
        }
        let symbol = offTargetDirections().isEmpty ? "speaker.wave.3" : "speaker.badge.exclamationmark"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "AudioControl")
        statusItem.button?.toolTip = lines.joined(separator: "\n")
    }

    /// Directions whose current device is not the configured target (or a per-app input override).
    private func offTargetDirections() -> [Direction] {
        Direction.allCases.filter { direction in
            guard let expected = expectedUID(direction) else { return false }
            return AudioDevices.defaultDeviceUID(direction) != expected
        }
    }

    /// The device that should be current: the target, or for input the device an app's Input setting asks for.
    private func expectedUID(_ direction: Direction) -> String? {
        direction == .input ? router.inputOverrideUID ?? targetUID(.input) : targetUID(.output)
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        meterRows = [:]
        // Every opening starts with the apps and lists collapsed.
        expanded = []
        buildMenu(menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshMusicSlider()
                self?.updateMeters()
            }
        }
        // Common modes, so it also fires while the menu is tracking.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    /// Quitting while the menu is open can leave the auto-hidden Dock unable to slide in, so the menu closes first.
    @objc private func showShortcuts() {
        ShortcutsWindow.show(AppShortcuts.all)
    }

    @objc private func quitFromMenu() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        pollTimer?.invalidate()
        pollTimer = nil
        // Drops taps no longer needed, e.g. a slider dragged back to 100%.
        router.refresh()
    }

    /// Rebuilds the open menu after a control in it changed something. Deferred, so the clicked control
    /// finishes handling its event before it is removed.
    private func rebuildOpenMenu() {
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.menuIsOpen, let menu = self.statusItem.menu else { return }
                self.buildMenu(menu)
            }
        }
    }

    private func toggle(_ key: String) {
        if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
        rebuildOpenMenu()
    }

    private func buildMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        musicSlider = nil

        // A card per direction: the current device, then the target device and volume.
        // A card per direction for what is current now: the device, its volume, and whether it is the target.
        for direction in Direction.allCases {
            let meter = meterRows[direction] ?? makeMeterRow(direction)
            meterRows[direction] = meter
            meter.isOpen = expanded.contains(currentKey(direction))
            let symbol = direction == .output ? "speaker.wave.2.fill" : "mic.fill"
            let header = SectionRow("Current \(direction.label)", symbol: symbol)
            currentHeaders[direction] = header
            updateHeader(direction)
            var rows: [PanelRow] = [header, meter]
            addCurrentDeviceChoices(to: &rows, direction)
            addCard(rows, to: menu)
        }
        // Then a card per direction for its settings: a group per occasion, launch and wake, then a device connecting.
        for direction in Direction.allCases {
            var rows: [PanelRow] = [SectionRow("\(direction.label) Settings", symbol: "slider.horizontal.3")]
            rows.append(CaptionRow("Target · set at launch and wake", hairline: false))
            addTargetRows(to: &rows, direction)
            rows.append(CaptionRow("When a device connects"))
            addConnectSwitchRows(to: &rows, direction)
            addCard(rows, to: menu)
        }
        // Both targets at once, with their volumes, retrying for late Bluetooth devices as at launch and wake.
        let apply = PillButton("Apply Now")
        apply.isEnabled = Direction.allCases.contains { direction in
            AudioDevices.devices(direction).contains { $0.uid == targetUID(direction) }
        }
        apply.onClick = { [weak self] in self?.applyWithRetry() }
        menu.addItem(NoteRow("Apply both targets and their volumes now.", button: apply).menuItem())
        menu.addItem(SpacerRow().menuItem())
        
        let resetAll = PillButton("Reset All Apps")
        resetAll.isEnabled = !router.settings.all.isEmpty
        resetAll.onClick = { [weak self] in self?.resetAllApps() }
        var apps: [PanelRow] = [SectionRow("Apps", subtitle: "Volume and devices per app", button: resetAll)]
        addAppRows(to: &apps)
        addCard(apps, to: menu)
        
        let shortcuts = NSMenuItem(title: "Keyboard Shortcuts…", action: #selector(showShortcuts), keyEquivalent: "")
        shortcuts.target = self
        menu.addItem(shortcuts)
        menu.addItem(SpacerRow().menuItem())

        let login = SwitchRow("Launch at Login", isOn: SMAppService.mainApp.status == .enabled)
        login.onClick = { [weak self] in self?.toggleLaunchAtLogin() }
        let quit = PillButton("Quit")
        quit.onClick = { [weak self] in self?.quitFromMenu() }
        addCard([login, ButtonsRow([quit])], to: menu)

        // Not shown; keeps ⌘Q working while the menu is open.
        let quitKey = NSMenuItem(title: "Quit", action: #selector(quitFromMenu), keyEquivalent: "q")
        quitKey.target = self
        quitKey.isHidden = true
        quitKey.allowsKeyEquivalentWhenHidden = true
        menu.addItem(quitKey)
    }

    /// Adds `rows` as one card, followed by the space before the next card.
    private func addCard(_ rows: [PanelRow], to menu: NSMenu) {
        for row in rows { row.inCard = true }
        rows.first?.cardTop = true
        rows.last?.cardBottom = true
        for row in rows { menu.addItem(row.menuItem()) }
        menu.addItem(SpacerRow().menuItem())
    }

    // MARK: - Header

    /// Name, volume (nil without a volume control) and target state of the current device.
    private func currentDevice(_ direction: Direction) -> (name: String, level: CGFloat?, state: MeterRow.TargetState) {
        let id = AudioDevices.defaultDeviceID(direction)
        let device = AudioDevices.devices(direction).first { $0.id == id }
        let level = id.flatMap { id -> CGFloat? in
            guard let volume = AudioDevices.volume(id, direction) else { return nil }
            return AudioDevices.isMuted(id, direction) ? 0 : CGFloat(volume)
        }
        let state: MeterRow.TargetState = if expectedUID(direction) == nil {
            .none
        } else {
            offTargetDirections().contains(direction) ? .different : .matching
        }
        return (device?.name ?? "No device", level, state)
    }

    private func makeMeterRow(_ direction: Direction) -> MeterRow {
        let current = currentDevice(direction)
        let row = MeterRow(caption: direction.label.uppercased(), device: current.name, level: current.level, state: current.state)
        row.onDrag = { [weak self] level in self?.setCurrentVolume(direction, level) }
        row.hasTarget = targetUID(direction) != nil
        row.canUseTarget = canUseTarget(direction)
        row.onUseTarget = { [weak self] in
            guard let self else { return }
            self.connectGuard.hold(direction.other)
            _ = self.apply(direction)
            self.updateIcon()
            self.updateMeters()
        }
        row.onClick = { [weak self] in
            guard let self else { return }
            self.toggle(self.currentKey(direction))
        }
        return row
    }

    private func currentKey(_ direction: Direction) -> String { "current.\(direction.label)" }

    /// The devices to switch to, under the current device's row while its list is open.
    private func addCurrentDeviceChoices(to rows: inout [PanelRow], _ direction: Direction) {
        let key = currentKey(direction)
        guard expanded.contains(key) else { return }
        let currentID = AudioDevices.defaultDeviceID(direction)
        for device in AudioDevices.devices(direction) {
            let row = ChoiceRow(device.name, selected: device.id == currentID, indent: 1)
            row.onClick = { [weak self] in
                guard let self else { return }
                self.setCurrentDevice(device, direction)
                self.expanded.remove(key)
                self.updateIcon()
                self.updateMeters()
                self.rebuildOpenMenu()
            }
            rows.append(row)
        }
    }

    /// Makes `device` the default device; for output, also the sound effects output, as applying a target does.
    /// A target or an app's Input setting can switch it again later (on wake, or when a capture starts or ends).
    private func setCurrentDevice(_ device: AudioDevice, _ direction: Direction) {
        // A device that has just connected stays when chosen here; the other direction stays as it is.
        connectGuard.accept(device.id, direction)
        connectGuard.hold(direction.other)
        if AudioDevices.defaultDeviceID(direction) != device.id, !AudioDevices.setDefault(device.id, direction) {
            log.error("Failed to set default \(direction.label, privacy: .public) to \(device.name, privacy: .public)")
        }
        if direction == .output, AudioDevices.systemOutputDeviceID() != device.id, !AudioDevices.setSystemOutput(device.id) {
            log.error("Failed to set sound effects output to \(device.name, privacy: .public)")
        }
        log.info("\(direction.label, privacy: .public) switched to \(device.name, privacy: .public) from the menu")
    }

    /// Sets the current device's volume from its dragged meter, unmuting it.
    private func setCurrentVolume(_ direction: Direction, _ level: CGFloat) {
        guard let id = AudioDevices.defaultDeviceID(direction) else { return }
        if AudioDevices.isMuted(id, direction) { AudioDevices.setMuted(id, direction, false) }
        if !AudioDevices.setVolume(id, direction, Float32(level)) {
            log.error("Current \(direction.label, privacy: .public) device has no settable volume")
        }
    }

    private func updateMeters() {
        for (direction, row) in meterRows {
            let current = currentDevice(direction)
            row.update(device: current.name, level: current.level, state: current.state)
            row.hasTarget = targetUID(direction) != nil
            row.canUseTarget = canUseTarget(direction)
        }
        Direction.allCases.forEach(updateHeader)
    }

    /// Green when the current device is the target, yellow when it is not, plain with no target.
    private func updateHeader(_ direction: Direction) {
        guard let header = currentHeaders[direction] else { return }
        switch currentDevice(direction).state {
        case .none:
            header.symbolColor = .secondaryLabelColor
            header.toolTip = "No target device set"
        case .matching:
            header.symbolColor = .systemGreen
            header.toolTip = "The current device is the target"
        case .different:
            header.symbolColor = .systemYellow
            header.toolTip = "The current device is not the target"
        }
    }

    /// Whether Use Target would switch: the target is connected and not current, and for input no app's Input
    /// setting holds the default input.
    private func canUseTarget(_ direction: Direction) -> Bool {
        guard let uid = targetUID(direction), AudioDevices.defaultDeviceUID(direction) != uid,
              AudioDevices.devices(direction).contains(where: { $0.uid == uid }) else { return false }
        return direction == .output || router.inputOverrideUID == nil
    }

    /// Auto-switch devices, with a switch per device when open: the connected devices, then blocked ones that are not
    /// connected.
    private func addConnectSwitchRows(to rows: inout [PanelRow], _ direction: Direction) {
        let blocked = connectSwitchBlocked(direction)
        let key = "connect.\(direction.label)"
        let open = expanded.contains(key)
        // Names no device: a check when every device switches, a raised hand when some do not.
        let symbol = blocked.isEmpty
            ? Panel.symbol("checkmark.circle.fill", size: 12, color: .white, background: .systemGreen)
            : Panel.symbol("hand.raised.circle.fill", size: 12, color: .white, background: .systemOrange)
        let header = ValueRow("Auto-switch devices", value: blocked.isEmpty ? "All devices" : "Not all devices",
                              symbol: symbol, open: open)
        header.onClick = { [weak self] in self?.toggle(key) }
        rows.append(header)
        guard open else { return }
        let connected = AudioDevices.devices(direction)
        let disconnected = blocked
            .filter { uid, _ in !connected.contains { $0.uid == uid } }
            .map { AudioDevice(id: 0, uid: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let target = targetUID(direction)
        for device in connected + disconnected {
            // The target device always switches: it cannot be blocked.
            guard device.uid != target else {
                let row = SwitchRow(device.name, subtitle: "Target device, always switches", isOn: true, indent: 1)
                row.isEnabled = false
                rows.append(row)
                continue
            }
            let isBlocked = blocked[device.uid] != nil
            let isConnected = device.id != 0
            let row = SwitchRow(device.name, subtitle: isConnected ? nil : "Not connected", isOn: !isBlocked, indent: 1)
            row.onClick = { [weak self] in
                self?.setConnectSwitchBlocked(direction, device, !isBlocked)
                self?.rebuildOpenMenu()
            }
            rows.append(row)
        }
    }

    // MARK: - Target devices

    /// Device (with its choices when open) and Set Volume for one direction.
    private func addTargetRows(to rows: inout [PanelRow], _ direction: Direction) {
        let devices = AudioDevices.devices(direction)
        let uid = targetUID(direction)
        let connected = devices.contains { $0.uid == uid }
        let key = "target.\(direction.label)"
        let open = expanded.contains(key)
        let value = targetName(direction).map { connected ? $0 : "\($0) (not connected)" } ?? "None"
        let device = ValueRow("Device", value: value, warning: uid != nil && !connected, open: open)
        device.onClick = { [weak self] in self?.toggle(key) }
        rows.append(device)
        if open {
            let choices = devices.map { (uid: Optional($0.uid), name: $0.name) } + [(uid: nil, name: "None")]
            for choice in choices {
                let row = ChoiceRow(choice.name, selected: choice.uid == uid, indent: 1)
                row.onClick = { [weak self] in
                    guard let self else { return }
                    self.setTarget(direction, uid: choice.uid, name: choice.uid == nil ? nil : choice.name)
                    self.expanded.remove(key)
                    self.updateIcon()
                    self.updateMeters()
                    self.applyWithRetry()
                    self.rebuildOpenMenu()
                }
                rows.append(row)
            }
        }

        let volume = targetVolume(direction)
        let setVolume = SwitchRow("Set volume",
                                  subtitle: volume == nil ? "Off: the volume is left as it is" : nil, isOn: volume != nil)
        setVolume.onClick = { [weak self] in
            self?.setTargetVolume(direction, volume == nil ? 50 : nil)
            self?.applyWithRetry()
            self?.rebuildOpenMenu()
        }
        rows.append(setVolume)
        if let volume {
            let slider = SliderControl(percent: volume, range: 10...100, step: 10, label: "\(direction.label) volume")
            slider.onCommit = { [weak self] percent in
                self?.setTargetVolume(direction, percent)
                self?.applyWithRetry()
            }
            rows.append(SliderRow("Volume", slider: slider, indent: 1))
        }
    }

    // MARK: - Apps

    private func addAppRows(to rows: inout [PanelRow]) {
        let running = AudioProcesses.apps()
        let runningIDs = Set(running.map(\.bundleID))
        var entries: [(bundleID: String, name: String, icon: NSImage?, running: Bool, playing: Bool,
                       showOutput: Bool, showInput: Bool)] = []
        for app in running {
            let settings = router.settings[app.bundleID]
            let playing = app.isRunningOutput || playerState.isPlaying(app.bundleID)
            let showOutput = playing || settings?.hasOutputChange == true
            let showInput = app.isRunningInput || settings?.inputUID != nil
            // Apps not using audio are hidden, unless they have settings to show.
            guard showOutput || showInput else { continue }
            entries.append((app.bundleID, app.name, app.icon, true, playing, showOutput, showInput))
        }
        for (bundleID, settings) in router.settings.all where !runningIDs.contains(bundleID) {
            let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            entries.append((bundleID, settings.name, icon, false, false,
                            settings.hasOutputChange, settings.inputUID != nil))
        }
        // Apps playing audio first; each group by name.
        entries.sort {
            if $0.playing != $1.playing { return $0.playing }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        if entries.isEmpty {
            let none = SectionRow("No apps using audio")
            rows.append(none)
        }

        let outputs = AudioDevices.devices(.output)
        let inputs = AudioDevices.devices(.input)
        for entry in entries {
            let settings = router.settings[entry.bundleID]
            let key = "app.\(entry.bundleID)"
            let open = expanded.contains(key)
            let summary = [entry.running ? nil : "Not running", settings?.summary].compactMap { $0 }
            let row = AppRow(icon: entry.icon, name: entry.name, playing: entry.playing,
                             summary: summary.isEmpty ? nil : summary.joined(separator: " · "), open: open)
            row.onClick = { [weak self] in self?.toggle(key) }
            rows.append(row)
            if open {
                addAppSettings(to: &rows, entry.bundleID, entry.name, settings, outputs: outputs, inputs: inputs,
                               showOutput: entry.showOutput, showInput: entry.showInput)
            }
        }
    }

    /// An open app: Volume slider and Output choices if it plays, Input choices if it captures, Reset.
    private func addAppSettings(
        to rows: inout [PanelRow],
        _ bundleID: String,
        _ name: String,
        _ settings: AppAudioSettings?,
        outputs: [AudioDevice],
        inputs: [AudioDevice],
        showOutput: Bool,
        showInput: Bool
    ) {
        if showOutput {
            addAppVolume(to: &rows, bundleID, name, settings)
        }
        for direction in Direction.allCases where direction == .output ? showOutput : showInput {
            addAppDevice(to: &rows, bundleID, name, settings, direction, devices: direction == .output ? outputs : inputs)
        }

        let reset = PillButton("Reset")
        reset.isEnabled = settings != nil
        reset.onClick = { [weak self] in
            self?.resetApp(bundleID)
            self?.rebuildOpenMenu()
        }
        rows.append(ButtonsRow([reset], indent: 1))
    }

    private func addAppVolume(to rows: inout [PanelRow], _ bundleID: String, _ name: String, _ settings: AppAudioSettings?) {
        let slider: SliderControl
        if MusicVolume.handles(bundleID) {
            slider = SliderControl(percent: musicVolume.cached ?? settings?.volume ?? 100, label: "\(name) volume")
            slider.onChange = { [weak self] percent in self?.setMusicVolume(name: name, percent) }
            musicSlider = slider
            refreshMusicSlider()
        } else {
            slider = SliderControl(percent: settings?.volume ?? 100, label: "\(name) volume")
            slider.onChange = { [weak self] percent in self?.router.setVolume(bundleID, name: name, percent) }
        }
        // The app's summary is redrawn once the drag ends.
        slider.onCommit = { [weak self] _ in self?.rebuildOpenMenu() }
        rows.append(SliderRow("Volume", slider: slider, indent: 1))
    }

    private func addAppDevice(
        to rows: inout [PanelRow],
        _ bundleID: String,
        _ name: String,
        _ settings: AppAudioSettings?,
        _ direction: Direction,
        devices: [AudioDevice]
    ) {
        let uid = direction == .output ? settings?.outputUID : settings?.inputUID
        let savedName = direction == .output ? settings?.outputName : settings?.inputName
        let connected = uid.map { uid in devices.contains { $0.uid == uid } } ?? true
        let key = "app.\(bundleID).\(direction.label)"
        let open = expanded.contains(key)
        let value = (savedName ?? "System Default") + (connected ? "" : " (not connected)")
        let row = ValueRow(direction.label, value: value, warning: !connected, open: open, indent: 1)
        row.onClick = { [weak self] in self?.toggle(key) }
        rows.append(row)
        guard open else { return }
        let choices = [(uid: String?.none, name: "System Default")] + devices.map { (uid: Optional($0.uid), name: $0.name) }
        for choice in choices {
            let choiceRow = ChoiceRow(choice.name, selected: choice.uid == uid, indent: 2)
            choiceRow.onClick = { [weak self] in
                self?.selectAppDevice(bundleID, appName: name, direction, uid: choice.uid,
                                      deviceName: choice.uid == nil ? nil : choice.name)
                self?.expanded.remove(key)
                self?.rebuildOpenMenu()
            }
            rows.append(choiceRow)
        }
    }

    private func selectAppDevice(_ bundleID: String, appName: String, _ direction: Direction, uid: String?, deviceName: String?) {
        router.settings.update(bundleID, name: appName) { settings in
            switch direction {
            case .output:
                settings.outputUID = uid
                settings.outputName = deviceName
            case .input:
                settings.inputUID = uid
                settings.inputName = deviceName
            }
        }
        router.refresh()
    }

    private func resetApp(_ bundleID: String) {
        restoreMusicVolume(router.settings[bundleID], bundleID)
        router.settings.reset(bundleID)
        router.refresh()
    }

    private func refreshMusicSlider() {
        guard musicSlider != nil else { return }
        musicVolume.refresh { [weak self] volume in
            self?.musicSlider?.setPercent(volume)
            self?.syncMusicVolumeSetting(volume)
        }
    }

    private func setMusicVolume(name: String, _ percent: Int) {
        let before = musicVolume.cached
        musicVolume.set(percent)
        router.settings.update(MusicVolume.bundleID, name: name) { settings in
            if settings.originalVolume == nil {
                settings.originalVolume = before ?? 100
            }
            settings.volume = percent
        }
    }

    /// Keeps the stored volume in step with Music's actual volume, which can also be changed in Music itself.
    private func syncMusicVolumeSetting(_ volume: Int) {
        guard let settings = router.settings[MusicVolume.bundleID], settings.originalVolume != nil else { return }
        router.settings.update(MusicVolume.bundleID, name: settings.name) { $0.volume = volume }
    }

    private func restoreMusicVolume(_ settings: AppAudioSettings?, _ bundleID: String) {
        guard MusicVolume.handles(bundleID), let original = settings?.originalVolume else { return }
        musicVolume.set(original)
    }

    /// Every app back to System Default input/output and its original volume.
    private func resetAllApps() {
        restoreMusicVolume(router.settings[MusicVolume.bundleID], MusicVolume.bundleID)
        router.settings.resetAll()
        router.refresh()
        rebuildOpenMenu()
    }

    private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            rebuildOpenMenu()
        } catch {
            statusItem.menu?.cancelTracking()
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Could not change Launch at Login"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }
}
