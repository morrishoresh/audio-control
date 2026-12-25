import CoreAudio

struct AudioDevice {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum Direction: CaseIterable {
    case output
    case input

    var other: Direction { self == .output ? .input : .output }

    var label: String {
        switch self {
        case .output: "Output"
        case .input: "Input"
        }
    }

    fileprivate var scope: AudioObjectPropertyScope {
        switch self {
        case .output: kAudioDevicePropertyScopeOutput
        case .input: kAudioDevicePropertyScopeInput
        }
    }

    fileprivate var defaultDeviceSelector: AudioObjectPropertySelector {
        switch self {
        case .output: kAudioHardwarePropertyDefaultOutputDevice
        case .input: kAudioHardwarePropertyDefaultInputDevice
        }
    }
}

enum AudioDevices {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    /// UID prefix of the private aggregate devices this app creates for per-app routing; hidden from device lists.
    static let privateUIDPrefix = "com.morrishoresh.AudioControl."

    static func devices(_ direction: Direction) -> [AudioDevice] {
        var address = globalAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }

        return ids.filter { channelCount($0, direction) > 0 }.compactMap { id in
            guard let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(privateUIDPrefix),
                  let name = stringProperty(id, kAudioObjectPropertyName) else { return nil }
            return AudioDevice(id: id, uid: uid, name: name)
        }
    }

    static func defaultDeviceID(_ direction: Direction) -> AudioDeviceID? {
        deviceID(direction.defaultDeviceSelector)
    }

    static func defaultDeviceUID(_ direction: Direction) -> String? {
        defaultDeviceID(direction).flatMap { stringProperty($0, kAudioDevicePropertyDeviceUID) }
    }

    /// Device used for alerts and sound effects (System Settings > Sound > Play sound effects through).
    static func systemOutputDeviceID() -> AudioDeviceID? {
        deviceID(kAudioHardwarePropertyDefaultSystemOutputDevice)
    }

    /// Calls `handler` on the main queue whenever the default output or input device changes, devices are added or
    /// removed, or the set of processes using audio changes.
    static func observeChanges(_ handler: @escaping @Sendable () -> Void) {
        let selectors = Direction.allCases.map(\.defaultDeviceSelector)
            + [kAudioHardwarePropertyDevices, kAudioHardwarePropertyProcessObjectList]
        for selector in selectors {
            var address = globalAddress(selector)
            AudioObjectAddPropertyListenerBlock(system, &address, .main) { _, _ in handler() }
        }
    }

    static func setDefault(_ id: AudioDeviceID, _ direction: Direction) -> Bool {
        setDeviceID(direction.defaultDeviceSelector, id)
    }

    static func setSystemOutput(_ id: AudioDeviceID) -> Bool {
        setDeviceID(kAudioHardwarePropertyDefaultSystemOutputDevice, id)
    }

    /// Sets volume on the main element, or on each channel if the device has no main volume control.
    /// Returns false if the device exposes no settable volume (e.g. most HDMI/DisplayPort outputs).
    static func setVolume(_ id: AudioDeviceID, _ direction: Direction, _ volume: Float32) -> Bool {
        if setProperty(id, direction, kAudioDevicePropertyVolumeScalar, element: kAudioObjectPropertyElementMain, value: volume) {
            return true
        }
        let channels = channelCount(id, direction)
        guard channels > 0 else { return false }
        var any = false
        for channel in 1...channels {
            if setProperty(id, direction, kAudioDevicePropertyVolumeScalar, element: UInt32(channel), value: volume) {
                any = true
            }
        }
        return any
    }

    /// Volume (0–1) of the main element, or the average of the channels; nil if the device has no volume control.
    static func volume(_ id: AudioDeviceID, _ direction: Direction) -> Float32? {
        if let main: Float32 = property(id, direction, kAudioDevicePropertyVolumeScalar, element: kAudioObjectPropertyElementMain) {
            return main
        }
        let channels = channelCount(id, direction)
        guard channels > 0 else { return nil }
        let values = (1...channels).compactMap { channel -> Float32? in
            property(id, direction, kAudioDevicePropertyVolumeScalar, element: UInt32(channel))
        }
        return values.isEmpty ? nil : values.reduce(0, +) / Float32(values.count)
    }

    static func isMuted(_ id: AudioDeviceID, _ direction: Direction) -> Bool {
        let muted: UInt32? = property(id, direction, kAudioDevicePropertyMute, element: kAudioObjectPropertyElementMain)
        return muted == 1
    }

    @discardableResult
    static func setMuted(_ id: AudioDeviceID, _ direction: Direction, _ muted: Bool) -> Bool {
        setProperty(id, direction, kAudioDevicePropertyMute, element: kAudioObjectPropertyElementMain, value: UInt32(muted ? 1 : 0))
    }

    private static func property<T: BitwiseCopyable>(
        _ id: AudioDeviceID,
        _ direction: Direction,
        _ selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement
    ) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: direction.scope, mElement: element)
        guard AudioObjectHasProperty(id, &address) else { return nil }
        let value = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { value.deallocate() }
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, value) == noErr else { return nil }
        return value.pointee
    }

    /// Whether an output device named `name` is connected over Bluetooth.
    static func isBluetoothOutputConnected(named name: String) -> Bool {
        devices(.output).contains { $0.name == name && transportType($0.id) == kAudioDeviceTransportTypeBluetooth }
    }

    private static func transportType(_ id: AudioDeviceID) -> UInt32? {
        var address = globalAddress(kAudioDevicePropertyTransportType)
        var type: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &type) == noErr else { return nil }
        return type
    }

    static func unmute(_ id: AudioDeviceID, _ direction: Direction) {
        _ = setProperty(id, direction, kAudioDevicePropertyMute, element: kAudioObjectPropertyElementMain, value: UInt32(0))
    }

    /// Number of streams the device has in `direction`.
    static func streamCount(_ id: AudioDeviceID, _ direction: Direction) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: direction.scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    // MARK: - Helpers

    static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func deviceID(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = globalAddress(selector)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &id) == noErr else { return nil }
        return id
    }

    private static func setDeviceID(_ selector: AudioObjectPropertySelector, _ id: AudioDeviceID) -> Bool {
        var address = globalAddress(selector)
        var deviceID = id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectSetPropertyData(system, &address, 0, nil, size, &deviceID) == noErr
    }

    private static func channelCount(_ id: AudioDeviceID, _ direction: Direction) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: direction.scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = globalAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func setProperty<T: BitwiseCopyable>(
        _ id: AudioDeviceID,
        _ direction: Direction,
        _ selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement,
        value: T
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: direction.scope,
            mElement: element
        )
        guard AudioObjectHasProperty(id, &address) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue else { return false }
        var data = value
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), &data) == noErr
    }
}
