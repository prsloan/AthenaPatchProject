// AthenaPatchInterface -- Native macOS Navigraph Simlink v2 source client using the official MIT
// simlink-source-sdk Socket.IO v5 / Engine.IO v4 wire protocol (ws://127.0.0.1:5917/socket.io).
// Feeds MSFS 2024 ownship telemetry directly into native Apple Silicon Navigraph Simlink.app.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Pure-value Socket.IO v5 / Engine.IO v4 encoder and frame classifier for Navigraph Simlink v2.
public enum NavigraphSimlinkWire {
    public static let defaultPort: UInt16 = 5917
    public static let portProbeLimit: UInt16 = 10
    public static let namespace = "/v1/source"
    public static let defaultSourceID = "athena-msfs2024"
    public static let defaultDisplayName = "MSFS 2024 (Athena Patch)"
    public static let pongFrame = "3"

    public enum ServerFrame: Equatable, Sendable {
        case engineOpen
        case enginePing
        case namespaceConnected
        case namespaceError(String)
        case other
    }

    public static func webSocketURL(host: String = "127.0.0.1", port: UInt16 = defaultPort) -> URL? {
        URL(string: "ws://\(host):\(port)/socket.io/?EIO=4&transport=websocket")
    }

    /// Classifies an incoming Engine.IO / Socket.IO text frame from Simlink.
    public static func parseServerFrame(_ text: String) -> ServerFrame {
        if text.hasPrefix("0") {
            return .engineOpen
        }
        if text == "2" {
            return .enginePing
        }
        if text.hasPrefix("40\(namespace)") {
            return .namespaceConnected
        }
        if text.hasPrefix("44\(namespace)") {
            let detail = String(text.dropFirst("44\(namespace)".count)).trimmingCharacters(in: CharacterSet(charactersIn: ", "))
            return .namespaceError(detail.isEmpty ? "Simlink rejected the source handshake." : detail)
        }
        return .other
    }

    /// Encodes the Socket.IO `/v1/source` namespace connect packet carrying the `SourceDescriptor`.
    public static func encodeConnectFrame(
        sourceID: String = defaultSourceID,
        displayName: String = defaultDisplayName
    ) -> String {
        struct Capabilities: Encodable {
            let events: [String]
            let commands: [String]
        }
        struct Descriptor: Encodable {
            let id: String
            let displayName: String
            let capabilities: Capabilities
        }
        let descriptor = Descriptor(
            id: sourceID,
            displayName: displayName,
            capabilities: Capabilities(events: ["telemetry.ownship"], commands: [])
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = (try? encoder.encode(descriptor)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "40\(namespace),\(json)"
    }

    /// Encodes a `telemetry.ownship` Socket.IO event frame matching Simlink's `source-schema.json`.
    public static func encodeOwnshipEventFrame(_ telemetry: SimConnectOwnshipTelemetry) -> String {
        struct Coordinates: Encodable {
            let latitude: Double
            let longitude: Double
        }
        struct Altitude: Encodable {
            let `true`: Double
            let agl: Double
            let indicated: Double
        }
        struct Speed: Encodable {
            let gs: Double
            let ias: Double
            let tas: Double
        }
        struct Heading: Encodable {
            let `true`: Double
            let magnetic: Double
        }
        struct Track: Encodable {
            let `true`: Double
        }
        struct Attitude: Encodable {
            let bank: Double
            let pitch: Double
        }
        struct Aircraft: Encodable {
            let position: Coordinates
            let altitude: Altitude
            let speed: Speed
            let vertical_speed: Double
            let heading: Heading
            let track: Track
            let attitude: Attitude
            let turn_rate: Double
            let gforce: Double
        }
        struct Simulation: Encodable {
            let paused: Bool
            let slew: Bool
        }
        struct OwnshipPayload: Encodable {
            let type: String
            let aircraft: Aircraft
            let simulation: Simulation
        }

        let payload = OwnshipPayload(
            type: "standard",
            aircraft: Aircraft(
                position: Coordinates(latitude: telemetry.latitudeDeg, longitude: telemetry.longitudeDeg),
                altitude: Altitude(
                    true: telemetry.altitudeTrueFeet,
                    agl: telemetry.altitudeAGLFeet,
                    indicated: telemetry.altitudeIndicatedFeet
                ),
                speed: Speed(
                    gs: telemetry.groundSpeedKnots,
                    ias: telemetry.indicatedAirspeedKnots,
                    tas: telemetry.trueAirspeedKnots
                ),
                vertical_speed: telemetry.verticalSpeedFPM,
                heading: Heading(
                    true: SimConnectOwnshipTelemetry.normalizeDegrees(telemetry.headingTrueDeg),
                    magnetic: SimConnectOwnshipTelemetry.normalizeDegrees(telemetry.headingMagneticDeg)
                ),
                track: Track(true: SimConnectOwnshipTelemetry.normalizeDegrees(telemetry.trackTrueDeg)),
                attitude: Attitude(bank: telemetry.bankDeg, pitch: telemetry.pitchDeg),
                turn_rate: telemetry.turnRateDegPerSec,
                gforce: telemetry.gForce
            ),
            simulation: Simulation(paused: telemetry.isPaused, slew: telemetry.isSlew)
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payloadJSON = (try? encoder.encode(payload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "42\(namespace),[\"telemetry.ownship\",\(payloadJSON)]"
    }
}

/// Manages a live WebSocket connection to native macOS `Navigraph Simlink.app` v2 on loopback ports `5917..5926`.
public final class NavigraphSimlinkClient: @unchecked Sendable {
    public static let standardAppPath = "/Applications/Navigraph Simlink.app"

    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var connected = false
    private var lastSentAt: Date = .distantPast
    private let minIntervalSeconds: TimeInterval
    private let session: URLSession

    public init(maxRateHz: Double = 8.0) {
        self.minIntervalSeconds = maxRateHz > 0 ? (1.0 / maxRateHz) : 0.125
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public static func isSimlinkAppInstalled(fs: FileSystemReading = LocalFileSystem()) -> Bool {
        fs.directoryExists(at: URL(fileURLWithPath: standardAppPath, isDirectory: true))
    }

    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connected
    }

    public func disconnect() {
        closeCurrentTask()
    }

    /// Cancels any active WebSocket task and invalidates the underlying ephemeral `URLSession`.
    public func close() {
        closeCurrentTask()
        session.invalidateAndCancel()
    }

    /// Probes loopback ports `5917..5926` for a running Simlink instance and maintains the connection
    /// until the calling task is cancelled or `isEnabled()` returns `false`.
    public func runLoop(
        isEnabled: @escaping @Sendable () -> Bool = { true },
        onStatusChange: @escaping @Sendable (Bool, String?) -> Void
    ) async {
        var backoffSeconds: UInt64 = 1
        while !Task.isCancelled && isEnabled() {
            guard let port = findListeningPort() else {
                setConnected(false)
                onStatusChange(false, nil)
                try? await Task.sleep(nanoseconds: backoffSeconds * 1_000_000_000)
                backoffSeconds = min(backoffSeconds * 2, 5)
                continue
            }

            let outcome = await runSingleSession(port: port, onConnected: {
                onStatusChange(true, nil)
            })
            if outcome.didConnect {
                backoffSeconds = 1
            }
            setConnected(false)
            onStatusChange(false, isEnabled() ? outcome.error : nil)

            if !Task.isCancelled && isEnabled() {
                try? await Task.sleep(nanoseconds: backoffSeconds * 1_000_000_000)
                backoffSeconds = min(backoffSeconds * 2, 5)
            }
        }
        closeCurrentTask()
    }

    /// Emits an ownship telemetry update if connected to Simlink and within the rate cap.
    /// Returns `true` if a frame was queued for transmission.
    @discardableResult
    public func sendOwnship(_ telemetry: SimConnectOwnshipTelemetry) -> Bool {
        let now = Date()
        lock.lock()
        guard connected, let ws = task, now.timeIntervalSince(lastSentAt) >= minIntervalSeconds else {
            lock.unlock()
            return false
        }
        lastSentAt = now
        lock.unlock()

        let frame = NavigraphSimlinkWire.encodeOwnshipEventFrame(telemetry)
        ws.send(.string(frame)) { _ in }
        return true
    }

    private func findListeningPort() -> UInt16? {
        for offset in 0..<NavigraphSimlinkWire.portProbeLimit {
            let port = NavigraphSimlinkWire.defaultPort + offset
            if SimConnectManager.probeListening(host: "127.0.0.1", port: port, timeoutMs: 80) {
                return port
            }
        }
        return nil
    }

    private func runSingleSession(port: UInt16, onConnected: @escaping @Sendable () -> Void) async -> (didConnect: Bool, error: String?) {
        guard let url = NavigraphSimlinkWire.webSocketURL(port: port) else {
            return (false, "Invalid Simlink WebSocket URL.")
        }
        let ws = session.webSocketTask(with: url)
        setCurrentTask(ws)
        var didConnect = false

        ws.resume()
        defer {
            ws.cancel(with: .normalClosure, reason: nil)
            closeCurrentTask()
        }

        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await withTaskCancellationHandler {
                    try await ws.receive()
                } onCancel: {
                    ws.cancel(with: .normalClosure, reason: nil)
                }
            } catch {
                return (didConnect, Task.isCancelled ? nil : error.localizedDescription)
            }

            let text: String
            switch message {
            case .string(let str):
                text = str
            case .data(let data):
                text = String(decoding: data, as: UTF8.self)
            @unknown default:
                continue
            }

            switch NavigraphSimlinkWire.parseServerFrame(text) {
            case .engineOpen:
                let connect = NavigraphSimlinkWire.encodeConnectFrame()
                try? await ws.send(.string(connect))
            case .enginePing:
                try? await ws.send(.string(NavigraphSimlinkWire.pongFrame))
            case .namespaceConnected:
                didConnect = true
                setConnected(true)
                onConnected()
            case .namespaceError(let detail):
                return (didConnect, detail)
            case .other:
                break
            }
        }
        return (didConnect, nil)
    }

    private func setCurrentTask(_ ws: URLSessionWebSocketTask) {
        lock.lock()
        task = ws
        connected = false
        lock.unlock()
    }

    private func setConnected(_ value: Bool) {
        lock.lock()
        connected = value
        lock.unlock()
    }

    private func closeCurrentTask() {
        lock.lock()
        let current = task
        task = nil
        connected = false
        lock.unlock()
        current?.cancel(with: .normalClosure, reason: nil)
    }
}
