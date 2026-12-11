import Foundation
import Network

/// Volume of AirPlay receivers that also accept Denon/Marantz network control (TCP 23, "MV?" / "MVnn").
/// All calls block, so they run off the main thread.
final class ReceiverControl: @unchecked Sendable {
    private struct Receiver {
        let host: NWEndpoint.Host
    }

    /// Volume level and volume limit (MVMAX), in the receiver's own units.
    struct Level {
        let volume: Double
        let max: Double

        /// Volume as 0–100% of the volume limit.
        var percent: Int { Int((volume / max * 100).rounded()) }
    }

    private static let port: NWEndpoint.Port = 23
    private static let timeout: TimeInterval = 2
    /// How long a receiver found not to accept control is skipped before being probed again.
    private static let retryAfter: TimeInterval = 60

    private let queue = DispatchQueue(label: "com.morrishoresh.AudioControl.receiver")
    private let lock = NSLock()
    private var receivers: [String: Receiver] = [:]
    private var unsupported: [String: Date] = [:]

    /// The receiver's volume level, or nil if the receiver does not accept control.
    func level(airPlayName name: String) -> Level? {
        receiver(name).flatMap { query($0.host) }
    }

    /// Sets the receiver's volume to a whole `level`. Returns false if the receiver does not accept control.
    @discardableResult
    func setLevel(airPlayName name: String, _ level: Int) -> Bool {
        guard let receiver = receiver(name) else { return false }
        // The receiver confirms with its new level.
        return send(String(format: "MV%02d", max(level, 0)), to: receiver.host, wait: 0.2) { lines in
            lines.contains { Self.volume(in: $0) != nil }
        } != nil
    }

    // MARK: - Helpers

    /// Current level and volume limit, from the reply to "MV?" ("MV40", "MV405" for 40.5, "MVMAX 60").
    private func query(_ host: NWEndpoint.Host) -> Level? {
        let lines = send("MV?", to: host, wait: 0.4) { lines in
            lines.contains { Self.volume(in: $0) != nil } && lines.contains { Self.limit(in: $0) != nil }
        }
        guard let lines, let volume = lines.compactMap(Self.volume(in:)).last else { return nil }
        let limit = lines.compactMap(Self.limit(in:)).last ?? 98
        return limit > 0 ? Level(volume: volume, max: limit) : nil
    }

    /// The level in a line "MV40" or "MV405".
    private static func volume(in line: String) -> Double? {
        guard line.hasPrefix("MV"), !line.hasPrefix("MVMAX") else { return nil }
        return Double(line.dropFirst(2)).map(level)
    }

    /// The volume limit in a line "MVMAX 60".
    private static func limit(in line: String) -> Double? {
        guard line.hasPrefix("MVMAX") else { return nil }
        return Double(line.dropFirst(5).trimmingCharacters(in: .whitespaces)).map(level)
    }

    /// "405" means 40.5; two-digit values are whole levels.
    private static func level(_ raw: Double) -> Double {
        raw >= 100 ? raw / 10 : raw
    }

    private func receiver(_ name: String) -> Receiver? {
        lock.lock()
        if let receiver = receivers[name] {
            lock.unlock()
            return receiver
        }
        if let since = unsupported[name], Date().timeIntervalSince(since) < Self.retryAfter {
            lock.unlock()
            return nil
        }
        lock.unlock()

        let found = resolve(name).flatMap { host in query(host) != nil ? host : nil }
        lock.lock()
        defer { lock.unlock() }
        if let found {
            receivers[name] = Receiver(host: found)
            return receivers[name]
        }
        unsupported[name] = Date()
        return nil
    }

    /// Address of the AirPlay receiver advertised under `name`.
    private func resolve(_ name: String) -> NWEndpoint.Host? {
        let endpoint = NWEndpoint.service(name: name, type: "_airplay._tcp", domain: "local.", interface: nil)
        // Receivers' control port may listen on IPv4 only, so resolve to an IPv4 address.
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let connection = NWConnection(to: endpoint, using: parameters)
        let done = DispatchSemaphore(value: 0)
        var host: NWEndpoint.Host?
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if case let .hostPort(resolved, _)? = connection.currentPath?.remoteEndpoint {
                    host = resolved
                }
                done.signal()
            case .failed, .cancelled:
                done.signal()
            default:
                break
            }
        }
        connection.start(queue: queue)
        _ = done.wait(timeout: .now() + Self.timeout)
        connection.cancel()
        return host
    }

    /// Sends `command` and returns the complete reply lines received once `isComplete` accepts them, or when `wait`
    /// runs out. Nil if the connection failed.
    private func send(
        _ command: String, to host: NWEndpoint.Host, wait: TimeInterval, until isComplete: ([String]) -> Bool
    ) -> [String]? {
        let connection = NWConnection(host: host, port: Self.port, using: .tcp)
        let ready = DispatchSemaphore(value: 0)
        var isReady = false
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                isReady = true
                ready.signal()
            case .failed, .cancelled:
                ready.signal()
            default:
                break
            }
        }
        connection.start(queue: queue)
        defer { connection.cancel() }
        guard ready.wait(timeout: .now() + Self.timeout) == .success, isReady else { return nil }

        connection.send(content: Data((command + "\r").utf8), completion: .contentProcessed { _ in })
        var received = Data()
        var lines: [String] = []
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline {
            let chunk = DispatchSemaphore(value: 0)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                if let data { received.append(data) }
                chunk.signal()
            }
            if chunk.wait(timeout: .now() + deadline.timeIntervalSinceNow) == .timedOut { break }
            // Only lines ended by CR are complete; the rest may continue in the next chunk.
            let text = String(decoding: received, as: UTF8.self)
            lines = text.split(separator: "\r", omittingEmptySubsequences: false).dropLast()
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if isComplete(lines) { break }
        }
        return lines
    }
}
