import CoreAudio
import Foundation
import os

/// Undoes macOS making a device the default as it connects (e.g. AirPods' microphone), for the devices that block
/// it: the default goes back to the device that was the default before.
@MainActor
final class ConnectSwitchGuard {
    /// A default change this soon after its device appeared counts as macOS switching to it on connect.
    private static let window: TimeInterval = 3

    /// Whether macOS switching to the connecting device with this UID is undone for a direction.
    var blocks: (Direction, String) -> Bool = { _, _ in false }
    /// The device that may become the default as it connects: the target, or the device an app's Input setting
    /// asks for.
    var allowedUID: (Direction) -> String? = { _ in nil }

    private let log = Logger(subsystem: "com.morrishoresh.AudioControl", category: "connect")
    private var known: Set<AudioDeviceID> = []
    private var arrivedAt: [AudioDeviceID: Date] = [:]
    private var lastDefault: [Direction: AudioDeviceID] = [:]

    func start() {
        known = Self.connected()
        for direction in Direction.allCases {
            lastDefault[direction] = AudioDevices.defaultDeviceID(direction)
        }
    }

    /// Records a default chosen on purpose (from the menu), so it is not undone. Call before the change is reported.
    func accept(_ id: AudioDeviceID, _ direction: Direction) {
        lastDefault[direction] = id
    }

    /// Call on every device or default device change. Reads the current state, so the order in which the device
    /// and default changes are reported does not matter.
    func check() {
        let now = Date()
        let current = Self.connected()
        for id in current.subtracting(known) {
            arrivedAt[id] = now
        }
        known = current
        arrivedAt = arrivedAt.filter { now.timeIntervalSince($0.value) <= Self.window }

        for direction in Direction.allCases {
            guard let id = AudioDevices.defaultDeviceID(direction), id != lastDefault[direction] else { continue }
            if arrivedAt[id] != nil, revert(direction, from: id) { continue }
            lastDefault[direction] = id
        }
    }

    /// Sets the default back to the one before `id`, if it is still connected. Returns true on success.
    private func revert(_ direction: Direction, from id: AudioDeviceID) -> Bool {
        let devices = AudioDevices.devices(direction)
        guard let new = devices.first(where: { $0.id == id }), blocks(direction, new.uid), new.uid != allowedUID(direction),
              let previousID = lastDefault[direction],
              let previous = devices.first(where: { $0.id == previousID }) else { return false }
        guard AudioDevices.setDefault(previous.id, direction) else {
            log.error("Failed to set \(direction.label, privacy: .public) back to \(previous.name, privacy: .public)")
            return false
        }
        if direction == .output, AudioDevices.systemOutputDeviceID() == id {
            _ = AudioDevices.setSystemOutput(previous.id)
        }
        log.info("\(new.name, privacy: .public) connected: \(direction.label, privacy: .public) kept on \(previous.name, privacy: .public)")
        return true
    }

    private static func connected() -> Set<AudioDeviceID> {
        Set(Direction.allCases.flatMap { AudioDevices.devices($0).map(\.id) })
    }
}
