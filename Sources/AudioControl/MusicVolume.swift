import AppKit
import os

/// Music's volume, matching Music's own volume slider: the selected AirPlay receivers' volume while Music plays to
/// AirPlay (which bypasses Core Audio), otherwise Music's player volume. Set over AppleScript; receivers that accept
/// Denon/Marantz network control are set directly (`ReceiverControl`) and get no AirPlay volume: they map AirPlay
/// volume to a much louder level, which would override the level set over the network.
/// Work runs off the main thread, latest value wins.
/// Nothing is sent while Music is not running, so it is never launched by this.
@MainActor
final class MusicVolume {
    nonisolated static let bundleID = "com.apple.Music"

    /// Last volume read from or set on Music.
    private(set) var cached: Int?
    /// Called with the volume Music reports after each change is sent.
    var onReport: (Int) -> Void = { _ in }

    private let log = Logger(subsystem: "com.morrishoresh.AudioControl", category: "music")
    private let queue = DispatchQueue(label: "com.morrishoresh.AudioControl.music-volume")
    /// Change not yet sent: a volume (nil: Music's current volume, read just before sending) plus a relative change
    /// in steps: 1% each, or one level each for receivers under network control.
    private var pending: (volume: Int?, delta: Int)?
    /// The last volume sent and what Music reported right after. Music rounds its volume to steps of about 3%, so
    /// adding 1% to the rounded value would never go up; while Music still reports `readBack`, relative changes
    /// start from `sent` instead.
    private var lastSent: (sent: Int, readBack: Int)?
    private var sending = false
    /// Percent one `adjust` step moves the volume: 1, or one level of a receiver under network control.
    private var stepPercent: Double = 1
    /// Volume expected once the changes made so far are sent, kept unrounded so steps of less than 1% add up.
    private var predicted: Double?
    /// Incremented on every `set`, so a read that started before a change is discarded instead of undoing it.
    private var setCount = 0
    /// A read is in progress; further refreshes are skipped until it finishes (the menu polls every second).
    private var refreshing = false
    private let receivers = ReceiverControl()

    static func handles(_ bundleID: String) -> Bool {
        bundleID == Self.bundleID
    }

    private var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    /// Reads Music's volume and calls `completion` on the main thread if it succeeded and no `set` happened meanwhile.
    func refresh(_ completion: @escaping (Int) -> Void) {
        guard isRunning, !refreshing else { return }
        refreshing = true
        let startCount = setCount
        queue.async { [log, receivers] in
            let volume = Self.read(names: Self.remoteNames(log: log), receivers: receivers, log: log)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.refreshing = false
                    guard let volume, self.setCount == startCount else { return }
                    self.cached = volume
                    self.predicted = Double(volume)
                    completion(volume)
                }
            }
        }
    }

    func set(_ volume: Int) {
        setCount += 1
        cached = volume
        predicted = Double(volume)
        guard isRunning else { return }
        pending = (volume, 0)
        sendNext()
    }

    /// Changes the volume by `delta` from Music's current volume; changes made before it is sent are combined.
    func adjust(by delta: Int) {
        setCount += 1
        log.notice("DBG adjust \(delta) running \(self.isRunning) sending \(self.sending) cached \(String(describing: self.cached), privacy: .public)")
        guard isRunning else { return }
        // The slider moves at once; the volume Music reports replaces this once nothing more is waiting to be sent.
        if let base = predicted ?? cached.map(Double.init) {
            let next = min(100, max(0, base + Double(delta) * stepPercent))
            predicted = next
            cached = Int(next.rounded())
        }
        pending = (pending?.volume, (pending?.delta ?? 0) + delta)
        sendNext()
    }

    private func sendNext() {
        guard !sending, let change = pending else { return }
        pending = nil
        sending = true
        let lastSent = self.lastSent
        queue.async { [log, receivers] in
            let t0 = Date()
            let names = Self.remoteNames(log: log)
            log.notice("DBG send \(String(describing: change), privacy: .public) names \(names, privacy: .public) in \(Date().timeIntervalSince(t0))")
            // Receivers under network control step in their own levels: 1% of the volume limit is less than a
            // level, so most 1% steps would round to the level they started from.
            var networkNames: [String] = []
            var reported: Int?
            var step: Double = 1
            for name in names {
                guard let level = receivers.level(airPlayName: name) else { continue }
                let wanted = change.volume.map { level.max * Double($0) / 100 } ?? level.volume + Double(change.delta)
                let target = Int(min(level.max, max(0, wanted)).rounded())
                guard receivers.setLevel(airPlayName: name, target) else { continue }
                networkNames.append(name)
                let percent = ReceiverControl.Level(volume: Double(target), max: level.max).percent
                if reported == nil {
                    reported = percent
                    step = 100 / level.max
                }
                log.info("\(name, privacy: .public) volume set to level \(target) (\(percent)%) over network control")
            }

            // Music's player volume, or AirPlay volume for the other receivers.
            var sent: (sent: Int, readBack: Int)?
            if names.isEmpty || networkNames.count < names.count {
                let base = change.volume ?? Self.run(Self.getScript(excluding: networkNames), log: log).map { result in
                    let current = Int(result.int32Value)
                    return current == lastSent?.readBack ? lastSent!.sent : current
                }
                if let base {
                    let target = min(100, max(0, base + change.delta))
                    _ = Self.run(Self.setScript(target, excluding: networkNames), log: log)
                    sent = Self.run(Self.getScript(excluding: networkNames), log: log).map { (target, Int($0.int32Value)) }
                    reported = reported ?? sent?.readBack
                }
            }
            log.notice("DBG sent network \(networkNames, privacy: .public) reported \(String(describing: reported), privacy: .public) sent \(String(describing: sent), privacy: .public) total \(Date().timeIntervalSince(t0))")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.lastSent = sent
                    self.stepPercent = step
                    // With more changes waiting, `cached` already holds the volume expected after them.
                    if let reported, self.pending == nil {
                        self.cached = reported
                        self.predicted = Double(reported)
                        self.onReport(reported)
                    }
                    self.sending = false
                    self.sendNext()
                }
            }
        }
    }

    /// The first selected receiver's volume over network control, otherwise Music's volume over AppleScript.
    private nonisolated static func read(names: [String], receivers: ReceiverControl, log: Logger) -> Int? {
        names.first.flatMap { receivers.level(airPlayName: $0)?.percent }
            ?? run(getScript(excluding: []), log: log).map { Int($0.int32Value) }
    }

    /// Selected AirPlay receivers other than this Mac.
    private nonisolated static let remoteDevices =
        "set remote to (every AirPlay device whose selected is true and kind is not computer)"

    private nonisolated static let namesScript = """
        tell application id "\(bundleID)"
            \(remoteDevices)
            set deviceNames to ""
            repeat with device in remote
                set deviceNames to deviceNames & (name of device) & linefeed
            end repeat
            return deviceNames
        end tell
        """

    private nonisolated static func remoteNames(log: Logger) -> [String] {
        let names = run(namesScript, log: log)?.stringValue ?? ""
        return names.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// AppleScript list of `names`.
    private nonisolated static func list(_ names: [String]) -> String {
        "{" + names.map { name in
            "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }.joined(separator: ", ") + "}"
    }

    /// Music's player volume, or with receivers selected, the AirPlay volume of the first not in `excluded`.
    private nonisolated static func getScript(excluding excluded: [String]) -> String {
        """
        tell application id "\(bundleID)"
            \(remoteDevices)
            if remote is {} then return sound volume
            repeat with device in remote
                if {name of device} is not in \(list(excluded)) then return sound volume of device
            end repeat
        end tell
        """
    }

    /// Sets Music's player volume, or with receivers selected, the AirPlay volume of those not in `excluded`.
    private nonisolated static func setScript(_ volume: Int, excluding excluded: [String]) -> String {
        """
        tell application id "\(bundleID)"
            \(remoteDevices)
            if remote is {} then
                set sound volume to \(volume)
            else
                repeat with device in remote
                    if {name of device} is not in \(list(excluded)) then set sound volume of device to \(volume)
                end repeat
            end if
        end tell
        """
    }

    private nonisolated static func run(_ source: String, log: Logger) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            // -1743: the user has not allowed AudioControl to control Music (Privacy & Security > Automation).
            log.error("Music AppleScript failed: \(error, privacy: .public)")
            return nil
        }
        return result
    }
}
