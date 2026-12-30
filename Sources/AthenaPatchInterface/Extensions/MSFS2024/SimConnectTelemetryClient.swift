// AthenaPatchInterface -- Pure-Swift TCP client for MSFS 2024's SimConnect wire protocol (127.0.0.1:50500).
// Streams ownship position, altitude, airspeed, heading, track, and attitude directly from the simulator
// with zero Wine or Node.js dependencies, feeding both native macOS Navigraph Simlink and LAN EFB apps.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Network

/// Live ownship telemetry snapshot decoded from MSFS 2024 via SimConnect.
public struct SimConnectOwnshipTelemetry: Equatable, Sendable {
    public let latitudeDeg: Double
    public let longitudeDeg: Double
    public let altitudeTrueFeet: Double
    public let altitudeAGLFeet: Double
    public let altitudeIndicatedFeet: Double
    public let groundSpeedKnots: Double
    public let indicatedAirspeedKnots: Double
    public let trueAirspeedKnots: Double
    public let verticalSpeedFPM: Double
    public let headingTrueDeg: Double
    public let headingMagneticDeg: Double
    public let trackTrueDeg: Double
    /// Right-wing-down positive (degrees), normalized from MSFS's inverted sign convention.
    public let bankDeg: Double
    /// Nose-up positive (degrees), normalized from MSFS's inverted sign convention.
    public let pitchDeg: Double
    public let turnRateDegPerSec: Double
    public let gForce: Double
    public let isPaused: Bool
    public let isSlew: Bool
    public let timestamp: Date

    public init(
        latitudeDeg: Double,
        longitudeDeg: Double,
        altitudeTrueFeet: Double,
        altitudeAGLFeet: Double,
        altitudeIndicatedFeet: Double,
        groundSpeedKnots: Double,
        indicatedAirspeedKnots: Double,
        trueAirspeedKnots: Double,
        verticalSpeedFPM: Double,
        headingTrueDeg: Double,
        headingMagneticDeg: Double,
        trackTrueDeg: Double,
        bankDeg: Double,
        pitchDeg: Double,
        turnRateDegPerSec: Double,
        gForce: Double,
        isPaused: Bool = false,
        isSlew: Bool = false,
        timestamp: Date = Date()
    ) {
        self.latitudeDeg = latitudeDeg
        self.longitudeDeg = longitudeDeg
        self.altitudeTrueFeet = altitudeTrueFeet
        self.altitudeAGLFeet = altitudeAGLFeet
        self.altitudeIndicatedFeet = altitudeIndicatedFeet
        self.groundSpeedKnots = groundSpeedKnots
        self.indicatedAirspeedKnots = indicatedAirspeedKnots
        self.trueAirspeedKnots = trueAirspeedKnots
        self.verticalSpeedFPM = verticalSpeedFPM
        self.headingTrueDeg = headingTrueDeg
        self.headingMagneticDeg = headingMagneticDeg
        self.trackTrueDeg = trackTrueDeg
        self.bankDeg = bankDeg
        self.pitchDeg = pitchDeg
        self.turnRateDegPerSec = turnRateDegPerSec
        self.gForce = gForce
        self.isPaused = isPaused
        self.isSlew = isSlew
        self.timestamp = timestamp
    }

    /// Compact one-line status readout for CLI and SwiftUI display.
    public var summaryText: String {
        String(
            format: "%.4f, %.4f · %.0f ft · HDG %03.0f° · %.0f kt",
            latitudeDeg,
            longitudeDeg,
            altitudeIndicatedFeet,
            Self.normalizeDegrees(headingTrueDeg),
            groundSpeedKnots
        )
    }

    public static func normalizeDegrees(_ degrees: Double) -> Double {
        let remainder = degrees.truncatingRemainder(dividingBy: 360.0)
        return remainder < 0 ? remainder + 360.0 : remainder
    }
}

/// Decoded `SIMCONNECT_RECV_OPEN` header returned by MSFS 2024.
public struct SimConnectOpenInfo: Equatable, Sendable {
    public let applicationName: String
    public let applicationVersionMajor: UInt32
    public let applicationVersionMinor: UInt32
    public let simConnectVersionMajor: UInt32
    public let simConnectVersionMinor: UInt32
}

/// Incoming SimConnect TCP messages handled by the telemetry bridge.
public enum SimConnectMessage: Equatable, Sendable {
    case open(SimConnectOpenInfo)
    case quit
    case exception(code: UInt32, sendID: UInt32, index: UInt32)
    case simObjectData(requestID: UInt32, objectID: UInt32, defineID: UInt32, payload: Data)
    case ignored(recvID: UInt32)
}

/// Pure-value SimConnect TCP binary wire encoder and stream frame decoder.
public enum SimConnectWire {
    /// MSFS 2024 ("SunRise") SimConnect protocol identifier.
    public static let protocolSunRise: UInt32 = 6
    public static let ownshipDefinitionID: UInt32 = 1
    public static let ownshipRequestID: UInt32 = 1
    public static let objectIDUser: UInt32 = 0
    public static let dataTypeFloat64: UInt32 = 4
    public static let periodSimFrame: UInt32 = 3
    public static let unusedDatumID: UInt32 = 0xFFFF_FFFF

    private static let packetFlag: UInt32 = 0xF000_0000
    private static let opcodeOpen: UInt32 = 0x01
    private static let opcodeAddToDataDefinition: UInt32 = 0x0C
    private static let opcodeRequestDataOnSimObject: UInt32 = 0x0E

    private static let recvIDException: UInt32 = 1
    private static let recvIDOpen: UInt32 = 2
    private static let recvIDQuit: UInt32 = 3
    private static let recvIDSimObjectData: UInt32 = 8

    /// Ordered SimVars registered under `ownshipDefinitionID` (all `FLOAT64`).
    public static let ownshipSimVars: [(name: String, unit: String)] = [
        ("PLANE LATITUDE", "degrees"),
        ("PLANE LONGITUDE", "degrees"),
        ("PLANE ALTITUDE", "feet"),
        ("PLANE ALT ABOVE GROUND", "feet"),
        ("INDICATED ALTITUDE", "feet"),
        ("GROUND VELOCITY", "knots"),
        ("AIRSPEED INDICATED", "knots"),
        ("AIRSPEED TRUE", "knots"),
        ("VERTICAL SPEED", "feet per minute"),
        ("PLANE HEADING DEGREES TRUE", "degrees"),
        ("PLANE HEADING DEGREES MAGNETIC", "degrees"),
        ("GPS GROUND TRUE TRACK", "degrees"),
        ("PLANE BANK DEGREES", "degrees"),
        ("PLANE PITCH DEGREES", "degrees"),
        ("DELTA HEADING RATE", "degrees per second"),
        ("G FORCE", "GForce"),
    ]

    /// Encodes a SimConnect `Open` handshake packet targeting MSFS 2024 (`SunRise`).
    public static func encodeOpen(appName: String, sendID: UInt32) -> Data {
        var body = Data()
        appendFixedString(appName, length: 256, to: &body)
        appendUInt32(0, to: &body)
        body.append(0x00)
        appendFixedString("RS", length: 3, to: &body)
        appendUInt32(12, to: &body)      // major
        appendUInt32(2, to: &body)       // minor
        appendUInt32(282174, to: &body)  // build major
        appendUInt32(999, to: &body)     // build minor
        return wrapPacket(opcode: opcodeOpen, sendID: sendID, body: body)
    }

    /// Encodes an `AddToDataDefinition` packet for a single `FLOAT64` SimVar.
    public static func encodeAddToDataDefinition(
        defineID: UInt32,
        datumName: String,
        unitsName: String,
        dataType: UInt32 = dataTypeFloat64,
        epsilon: Float = 0,
        datumID: UInt32 = unusedDatumID,
        sendID: UInt32
    ) -> Data {
        var body = Data()
        appendUInt32(defineID, to: &body)
        appendFixedString(datumName, length: 256, to: &body)
        appendFixedString(unitsName, length: 256, to: &body)
        appendUInt32(dataType, to: &body)
        appendFloat32(epsilon, to: &body)
        appendUInt32(datumID, to: &body)
        return wrapPacket(opcode: opcodeAddToDataDefinition, sendID: sendID, body: body)
    }

    /// Encodes a `RequestDataOnSimObject` packet for periodic telemetry delivery.
    public static func encodeRequestDataOnSimObject(
        requestID: UInt32,
        defineID: UInt32,
        objectID: UInt32 = objectIDUser,
        period: UInt32 = periodSimFrame,
        flags: UInt32 = 0,
        origin: UInt32 = 0,
        interval: UInt32 = 6,
        limit: UInt32 = 0,
        sendID: UInt32
    ) -> Data {
        var body = Data()
        appendUInt32(requestID, to: &body)
        appendUInt32(defineID, to: &body)
        appendUInt32(objectID, to: &body)
        appendUInt32(period, to: &body)
        appendUInt32(flags, to: &body)
        appendUInt32(origin, to: &body)
        appendUInt32(interval, to: &body)
        appendUInt32(limit, to: &body)
        return wrapPacket(opcode: opcodeRequestDataOnSimObject, sendID: sendID, body: body)
    }

    /// Consumes as many complete SimConnect frames as are available in `buffer`, leaving trailing
    /// partial bytes intact for the next TCP read.
    public static func drainMessages(from buffer: inout Data) -> [SimConnectMessage] {
        drainMessagesCheckingFraming(from: &buffer).messages
    }

    internal static func drainMessagesCheckingFraming(
        from buffer: inout Data
    ) -> (messages: [SimConnectMessage], desynchronized: Bool) {
        var messages: [SimConnectMessage] = []
        let maxReasonablePacket = 4 * 1024 * 1024
        var desynchronized = false

        while buffer.count >= 12 {
            guard let totalSize = readUInt32(from: buffer, at: 0) else { break }
            let packetLength = Int(totalSize)
            if packetLength < 12 || packetLength > maxReasonablePacket {
                // Framing desynchronized; drop the corrupted buffer so the caller can reconnect cleanly.
                buffer.removeAll(keepingCapacity: false)
                desynchronized = true
                break
            }
            guard buffer.count >= packetLength else { break }

            let frame = Data(buffer.prefix(packetLength))
            buffer.removeFirst(packetLength)

            let recvID = readUInt32(from: frame, at: 8) ?? 0
            let body = Data(frame.dropFirst(12))
            messages.append(decodeBody(recvID: recvID, body: body))
        }

        return (messages, desynchronized)
    }

    /// Decodes the 16 packed `FLOAT64` values registered by `ownshipSimVars` into a normalized snapshot.
    public static func decodeOwnshipPayload(_ payload: Data, timestamp: Date = Date()) -> SimConnectOwnshipTelemetry? {
        let expectedBytes = ownshipSimVars.count * 8
        guard payload.count >= expectedBytes else { return nil }

        func f64(_ index: Int) -> Double {
            readFloat64(from: payload, at: index * 8) ?? 0
        }
        func finite(_ value: Double, fallback: Double = 0) -> Double {
            value.isFinite ? value : fallback
        }

        let lat = f64(0)
        let lon = f64(1)
        let altTrue = f64(2)
        guard lat.isFinite, lon.isFinite, altTrue.isFinite else { return nil }

        let altAGL = finite(f64(3))
        let altIndicated = finite(f64(4), fallback: altTrue)
        let gsKnots = finite(f64(5))
        let iasKnots = finite(f64(6))
        let tasKnots = finite(f64(7))
        let vsFPM = finite(f64(8))
        let hdgTrue = SimConnectOwnshipTelemetry.normalizeDegrees(finite(f64(9)))
        let hdgMag = SimConnectOwnshipTelemetry.normalizeDegrees(finite(f64(10)))
        let trackTrue = SimConnectOwnshipTelemetry.normalizeDegrees(finite(f64(11)))
        // MSFS reports negative pitch for nose-up and negative bank for right-wing-down.
        let bankDeg = -finite(f64(12))
        let pitchDeg = -finite(f64(13))
        let turnRate = finite(f64(14))
        let rawGForce = finite(f64(15), fallback: 1.0)

        return SimConnectOwnshipTelemetry(
            latitudeDeg: lat,
            longitudeDeg: lon,
            altitudeTrueFeet: altTrue,
            altitudeAGLFeet: altAGL,
            altitudeIndicatedFeet: altIndicated,
            groundSpeedKnots: max(0, gsKnots),
            indicatedAirspeedKnots: max(0, iasKnots),
            trueAirspeedKnots: max(0, tasKnots),
            verticalSpeedFPM: vsFPM,
            headingTrueDeg: hdgTrue,
            headingMagneticDeg: hdgMag,
            trackTrueDeg: trackTrue,
            bankDeg: bankDeg,
            pitchDeg: pitchDeg,
            turnRateDegPerSec: turnRate,
            gForce: rawGForce == 0 ? 1.0 : rawGForce,
            timestamp: timestamp
        )
    }

    // MARK: - Private wire helpers

    private static func wrapPacket(opcode: UInt32, sendID: UInt32, body: Data) -> Data {
        let totalSize = UInt32(16 + body.count)
        var packet = Data(capacity: Int(totalSize))
        appendUInt32(totalSize, to: &packet)
        appendUInt32(protocolSunRise, to: &packet)
        appendUInt32(packetFlag | opcode, to: &packet)
        appendUInt32(sendID, to: &packet)
        packet.append(body)
        return packet
    }

    private static func decodeBody(recvID: UInt32, body: Data) -> SimConnectMessage {
        switch recvID {
        case recvIDOpen:
            guard body.count >= 256 + 40 else { return .ignored(recvID: recvID) }
            let appName = readFixedString(from: body, at: 0, length: 256)
            return .open(SimConnectOpenInfo(
                applicationName: appName,
                applicationVersionMajor: readUInt32(from: body, at: 256) ?? 0,
                applicationVersionMinor: readUInt32(from: body, at: 260) ?? 0,
                simConnectVersionMajor: readUInt32(from: body, at: 272) ?? 0,
                simConnectVersionMinor: readUInt32(from: body, at: 276) ?? 0
            ))

        case recvIDQuit:
            return .quit

        case recvIDException:
            guard body.count >= 12 else { return .ignored(recvID: recvID) }
            return .exception(
                code: readUInt32(from: body, at: 0) ?? 0,
                sendID: readUInt32(from: body, at: 4) ?? 0,
                index: readUInt32(from: body, at: 8) ?? 0
            )

        case recvIDSimObjectData:
            // SIMCONNECT_RECV_SIMOBJECT_DATA header after recvID: 7 x UInt32 (28 bytes)
            guard body.count >= 28 else { return .ignored(recvID: recvID) }
            let requestID = readUInt32(from: body, at: 0) ?? 0
            let objectID = readUInt32(from: body, at: 4) ?? 0
            let defineID = readUInt32(from: body, at: 8) ?? 0
            return .simObjectData(
                requestID: requestID,
                objectID: objectID,
                defineID: defineID,
                payload: Data(body.dropFirst(28))
            )

        default:
            return .ignored(recvID: recvID)
        }
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendFloat32(_ value: Float, to data: inout Data) {
        appendUInt32(value.bitPattern, to: &data)
    }

    private static func appendFixedString(_ string: String, length: Int, to data: inout Data) {
        var bytes = Array(string.utf8.prefix(length))
        if bytes.count < length {
            bytes.append(contentsOf: repeatElement(UInt8(0), count: length - bytes.count))
        }
        data.append(contentsOf: bytes)
    }

    private static func readUInt32(from data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let start = data.startIndex + offset
        let b0 = UInt32(data[start])
        let b1 = UInt32(data[start + 1]) << 8
        let b2 = UInt32(data[start + 2]) << 16
        let b3 = UInt32(data[start + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private static func readFloat64(from data: Data, at offset: Int) -> Double? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        let start = data.startIndex + offset
        var bits: UInt64 = 0
        for i in 0..<8 {
            bits |= UInt64(data[start + i]) << UInt64(i * 8)
        }
        return Double(bitPattern: bits)
    }

    private static func readFixedString(from data: Data, at offset: Int, length: Int) -> String {
        guard offset >= 0, offset + length <= data.count else { return "" }
        let slice = data[(data.startIndex + offset)..<(data.startIndex + offset + length)]
        let trimmed = slice.prefix { $0 != 0 }
        return String(decoding: trimmed, as: UTF8.self)
    }
}

/// Live async TCP session connecting to MSFS 2024's SimConnect server and yielding ownship snapshots.
public final class SimConnectTCPClient: @unchecked Sendable {
    public enum Event: Sendable {
        case connected(SimConnectOpenInfo)
        case telemetry(SimConnectOwnshipTelemetry)
        case disconnected(String?)
    }

    private let host: String
    private let port: UInt16
    private let appName: String
    private let queue = DispatchQueue(label: "com.athenapatch.simconnect-tcp", qos: .userInitiated)

    public init(host: String = "127.0.0.1", port: UInt16 = SimConnectManager.defaultPort, appName: String = "AthenaPatchTelemetry") {
        self.host = host
        self.port = port
        self.appName = appName
    }

    /// Opens one SimConnect TCP session and streams events until the simulator disconnects, fails, or
    /// the calling task is cancelled.
    public func runSession(onEvent: @escaping @Sendable (Event) -> Void) async {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onEvent(.disconnected("Invalid SimConnect port \(port)."))
            return
        }

        let params = NWParameters.tcp
        if let tcpOptions = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcpOptions.noDelay = true
            tcpOptions.connectionTimeout = 5
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)

        final class SessionState: @unchecked Sendable {
            let lock = NSLock()
            let connection: NWConnection
            let onEvent: @Sendable (Event) -> Void
            var finished = false
            var buffer = Data()
            var sendID: UInt32 = 1
            var didOpen = false
            var continuation: CheckedContinuation<Void, Never>?

            init(connection: NWConnection, onEvent: @escaping @Sendable (Event) -> Void) {
                self.connection = connection
                self.onEvent = onEvent
            }

            func nextSendID() -> UInt32 {
                let id = sendID
                sendID &+= 1
                return id
            }

            func installContinuation(_ cont: CheckedContinuation<Void, Never>) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if finished {
                    return false
                }
                continuation = cont
                return true
            }

            func finish(reason: String?) {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                finished = true
                let cont = continuation
                continuation = nil
                lock.unlock()

                connection.cancel()
                onEvent(.disconnected(reason))
                cont?.resume()
            }

            func sendPacket(_ data: Data) {
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error {
                        self.finish(reason: error.localizedDescription)
                    }
                })
            }

            func sendRegistrationPackets() {
                for (name, unit) in SimConnectWire.ownshipSimVars {
                    let pkt = SimConnectWire.encodeAddToDataDefinition(
                        defineID: SimConnectWire.ownshipDefinitionID,
                        datumName: name,
                        unitsName: unit,
                        sendID: nextSendID()
                    )
                    sendPacket(pkt)
                }
                let req = SimConnectWire.encodeRequestDataOnSimObject(
                    requestID: SimConnectWire.ownshipRequestID,
                    defineID: SimConnectWire.ownshipDefinitionID,
                    interval: 6,
                    sendID: nextSendID()
                )
                sendPacket(req)
            }

            func receiveLoop() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let error {
                        self.finish(reason: error.localizedDescription)
                        return
                    }
                    if let data, !data.isEmpty {
                        self.buffer.append(data)
                        let drained = SimConnectWire.drainMessagesCheckingFraming(from: &self.buffer)
                        for message in drained.messages {
                            switch message {
                            case .open(let info):
                                if !self.didOpen {
                                    self.didOpen = true
                                    self.onEvent(.connected(info))
                                    self.sendRegistrationPackets()
                                }
                            case .quit:
                                self.finish(reason: "MSFS 2024 closed SimConnect.")
                                return
                            case .simObjectData(let requestID, _, _, let payload):
                                if requestID == SimConnectWire.ownshipRequestID,
                                   let telemetry = SimConnectWire.decodeOwnshipPayload(payload) {
                                    self.onEvent(.telemetry(telemetry))
                                }
                            case .exception, .ignored:
                                break
                            }
                        }
                        if drained.desynchronized {
                            self.finish(reason: "SimConnect stream desynchronized.")
                            return
                        }
                    }
                    if isComplete {
                        self.finish(reason: "SimConnect connection closed.")
                        return
                    }
                    self.receiveLoop()
                }
            }
        }

        let state = SessionState(connection: connection, onEvent: onEvent)

        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                guard state.installContinuation(cont) else {
                    cont.resume()
                    return
                }

                connection.stateUpdateHandler = { connState in
                    switch connState {
                    case .ready:
                        state.sendPacket(SimConnectWire.encodeOpen(appName: self.appName, sendID: state.nextSendID()))
                        state.receiveLoop()
                    case .waiting(let err):
                        state.finish(reason: err.localizedDescription)
                    case .failed(let err):
                        state.finish(reason: err.localizedDescription)
                    case .cancelled:
                        state.finish(reason: nil)
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            state.finish(reason: nil)
        }
    }
}
