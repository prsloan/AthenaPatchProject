// AthenaPatchInterface -- Native macOS LAN UDP broadcaster for EFB apps (Garmin Pilot, ForeFlight,
// SkyDemon, WingX, FltPlan Go). Encodes standard XGPS/XATT sentences (UDP 49002) and FAA GDL90
// binary frames (UDP 4000) directly from MSFS 2024 SimConnect telemetry.
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Pure-value encoders for EFB flight-simulator UDP protocols (`XGPS`/`XATT` and FAA `GDL90`).
public enum EFBPacketEncoder {
    public static let xgpsPort: UInt16 = 49002
    public static let gdl90Port: UInt16 = 4000

    private static let feetToMeters = 0.3048
    private static let knotsToMetersPerSecond = 0.514444

    /// `XGPS<sim>,<lon>,<lat>,<alt_m_msl>,<track_true_deg>,<gs_mps>` (1 Hz, UDP 49002).
    public static func encodeXGPS(_ telemetry: SimConnectOwnshipTelemetry, simName: String = "MSFS") -> Data {
        let altMeters = telemetry.altitudeTrueFeet * feetToMeters
        let gsMps = telemetry.groundSpeedKnots * knotsToMetersPerSecond
        let track = SimConnectOwnshipTelemetry.normalizeDegrees(telemetry.trackTrueDeg)
        let text = String(
            format: "XGPS%@,%0.6f,%0.6f,%0.1f,%0.2f,%0.2f",
            simName,
            telemetry.longitudeDeg,
            telemetry.latitudeDeg,
            altMeters,
            track,
            gsMps
        )
        return Data(text.utf8)
    }

    /// `XATT<sim>,<true_hdg>,<pitch_deg>,<roll_deg>` (4–10 Hz, UDP 49002).
    public static func encodeXATT(_ telemetry: SimConnectOwnshipTelemetry, simName: String = "MSFS") -> Data {
        let hdg = SimConnectOwnshipTelemetry.normalizeDegrees(telemetry.headingTrueDeg)
        let text = String(
            format: "XATT%@,%0.1f,%0.1f,%0.1f",
            simName,
            hdg,
            telemetry.pitchDeg,
            telemetry.bankDeg
        )
        return Data(text.utf8)
    }

    // MARK: - FAA GDL90 (UDP 4000)

    /// GDL90 Heartbeat (Message ID `0x00`, 1 Hz).
    public static func encodeGDL90Heartbeat(at date: Date = Date()) -> Data {
        let secondsSinceMidnight = Int(date.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400))
        let utcSeconds = max(0, secondsSinceMidnight)
        let status1: UInt8 = 0x81 // GPS position valid + UAT initialized
        let status2: UInt8 = UInt8(((utcSeconds >> 16) & 0x01) << 7) | 0x01 // timestamp MSB + UTC OK
        let tsLow = UInt8(utcSeconds & 0xFF)
        let tsMid = UInt8((utcSeconds >> 8) & 0xFF)
        let payload = Data([0x00, status1, status2, tsLow, tsMid, 0x00, 0x00])
        return frameGDL90(payload)
    }

    /// GDL90 Ownship Report (Message ID `0x0A`, 1 Hz).
    public static func encodeGDL90Ownship(
        _ telemetry: SimConnectOwnshipTelemetry,
        callsign: String = "MSFS2024"
    ) -> Data {
        var msg = Data(capacity: 28)
        msg.append(0x0A) // Message ID: Ownship Report
        msg.append(0x00) // Traffic alert status (0) | Address type (0 = ADS-B with ICAO)
        // Fixed synthetic 24-bit ICAO address for ownship.
        msg.append(contentsOf: [0xF0, 0x00, 0x01])

        // 24-bit signed semicircles (big-endian)
        appendSemicircle24(telemetry.latitudeDeg, to: &msg)
        appendSemicircle24(telemetry.longitudeDeg, to: &msg)

        // Pressure/indicated altitude: 12-bit unsigned, 25-ft steps with +1000 ft offset.
        let altRaw = clamp(Int(((telemetry.altitudeIndicatedFeet + 1000.0) / 25.0).rounded()), min: 0, max: 0xFFE)
        let isAirborne = telemetry.altitudeAGLFeet > 50.0 || telemetry.groundSpeedKnots > 35.0
        let misc: UInt8 = isAirborne ? 0x09 : 0x01 // bit 3 = airborne, bits 0-1 = 01 (true track)
        msg.append(UInt8((altRaw >> 4) & 0xFF))
        msg.append(UInt8(((altRaw & 0x0F) << 4) | Int(misc & 0x0F)))

        // Integrity (NIC = 8) & Accuracy (NACp = 8)
        msg.append(0x88)

        // Horizontal velocity (12-bit unsigned knots) & vertical velocity (12-bit signed, 64 fpm steps)
        let horiz = clamp(Int(telemetry.groundSpeedKnots.rounded()), min: 0, max: 0xFFE)
        let vertSigned = clamp(Int((telemetry.verticalSpeedFPM / 64.0).rounded()), min: -0x1FE, max: 0x1FE)
        let vertBits = vertSigned & 0x0FFF
        msg.append(UInt8((horiz >> 4) & 0xFF))
        msg.append(UInt8(((horiz & 0x0F) << 4) | ((vertBits >> 8) & 0x0F)))
        msg.append(UInt8(vertBits & 0xFF))

        // Track: 8-bit angular resolution (360 / 256 degrees)
        let track = SimConnectOwnshipTelemetry.normalizeDegrees(telemetry.trackTrueDeg)
        let trackByte = UInt8(Int((track * 256.0 / 360.0).rounded()) & 0xFF)
        msg.append(trackByte)

        // Emitter category (1 = Light)
        msg.append(0x01)

        // 8-byte space-padded uppercase ASCII callsign
        let cleaned = Array(callsign.uppercased().utf8.prefix(8))
        msg.append(contentsOf: cleaned)
        if cleaned.count < 8 {
            msg.append(contentsOf: repeatElement(UInt8(0x20), count: 8 - cleaned.count))
        }

        // Emergency/priority code (0)
        msg.append(0x00)
        return frameGDL90(msg)
    }

    /// GDL90 Ownship Geometric Altitude (Message ID `0x0B`, 1 Hz).
    public static func encodeGDL90GeometricAltitude(_ telemetry: SimConnectOwnshipTelemetry) -> Data {
        let steps = clamp(Int((telemetry.altitudeTrueFeet / 5.0).rounded()), min: -32768, max: 32767)
        let raw = UInt16(bitPattern: Int16(steps))
        let payload = Data([
            0x0B,
            UInt8((raw >> 8) & 0xFF),
            UInt8(raw & 0xFF),
            0x00,
            0x0A, // 10m VFOM
        ])
        return frameGDL90(payload)
    }

    /// Computes FAA GDL90 CRC-16 CCITT (MSB-first polynomial `0x1021`, initial `0`).
    public static func gdl90CRC16(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0
        for byte in data {
            crc = crcTable[Int(crc >> 8)] ^ (crc << 8) ^ UInt16(byte)
        }
        return crc
    }

    /// Frames a GDL90 message with CRC-16 (LSB first), `0x7D` byte-stuffing, and `0x7E` delimiters.
    public static func frameGDL90(_ message: Data) -> Data {
        let crc = gdl90CRC16(message)
        var unescaped = Data(capacity: message.count + 2)
        unescaped.append(message)
        unescaped.append(UInt8(crc & 0xFF))
        unescaped.append(UInt8((crc >> 8) & 0xFF))

        var framed = Data(capacity: unescaped.count + 4)
        framed.append(0x7E)
        for byte in unescaped {
            if byte == 0x7E || byte == 0x7D {
                framed.append(0x7D)
                framed.append(byte ^ 0x20)
            } else {
                framed.append(byte)
            }
        }
        framed.append(0x7E)
        return framed
    }

    // Standard FAA GDL90 ICD Section 2.2.3 lookup table.
    private static let crcTable: [UInt16] = {
        var table = [UInt16](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = UInt16(i) << 8
            for _ in 0..<8 {
                crc = (crc << 1) ^ ((crc & 0x8000) != 0 ? 0x1021 : 0)
            }
            table[i] = crc
        }
        return table
    }()

    private static func appendSemicircle24(_ degrees: Double, to data: inout Data) {
        let clamped = max(-180.0, min(180.0, degrees))
        let raw = Int32((clamped * (Double(1 << 23) / 180.0)).rounded())
        let bits = UInt32(bitPattern: raw)
        data.append(UInt8((bits >> 16) & 0xFF))
        data.append(UInt8((bits >> 8) & 0xFF))
        data.append(UInt8(bits & 0xFF))
    }

    private static func clamp(_ value: Int, min lower: Int, max upper: Int) -> Int {
        Swift.max(lower, Swift.min(upper, value))
    }
}

/// Sends EFB UDP datagrams (`XGPS`/`XATT` on 49002 and/or `GDL90` on 4000) to either active LAN
/// IPv4 broadcast addresses or a user-specified unicast device IP.
public final class EFBUDPBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var lastXGPSAt: Date = .distantPast
    private var lastXATTAt: Date = .distantPast
    private var lastGDL90At: Date = .distantPast
    private var cachedBroadcastAddresses: [String] = []
    private var cachedBroadcastAt: Date = .distantPast
    private static let broadcastCacheTTL: TimeInterval = 5.0

    public init() {}

    deinit {
        closeSocket()
    }

    public func closeSocket() {
        lock.lock()
        let current = fd
        fd = -1
        lock.unlock()
        if current >= 0 {
            Darwin.close(current)
        }
    }

    /// Emits rate-paced `XGPS` (1 Hz), `XATT` (~6 Hz), and/or `GDL90` (1 Hz) datagrams for `telemetry`.
    /// Returns the number of logical telemetry ticks transmitted (0 if all outputs are disabled or rate-limited).
    @discardableResult
    public func send(
        _ telemetry: SimConnectOwnshipTelemetry,
        enableXGPSXATT: Bool,
        enableGDL90: Bool,
        targetHost: String
    ) -> Int {
        guard enableXGPSXATT || enableGDL90 else { return 0 }

        let now = Date()
        lock.lock()
        let shouldSendXATT = enableXGPSXATT && now.timeIntervalSince(lastXATTAt) >= 0.16
        let shouldSendXGPS = enableXGPSXATT && now.timeIntervalSince(lastXGPSAt) >= 0.95
        let shouldSendGDL90 = enableGDL90 && now.timeIntervalSince(lastGDL90At) >= 0.95
        guard shouldSendXATT || shouldSendXGPS || shouldSendGDL90 else {
            lock.unlock()
            return 0
        }
        if shouldSendXATT { lastXATTAt = now }
        if shouldSendXGPS { lastXGPSAt = now }
        if shouldSendGDL90 { lastGDL90At = now }

        let trimmedTarget = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let destinations: [String]
        if !trimmedTarget.isEmpty {
            destinations = [trimmedTarget]
        } else {
            if now.timeIntervalSince(cachedBroadcastAt) >= Self.broadcastCacheTTL || cachedBroadcastAddresses.isEmpty {
                cachedBroadcastAddresses = Self.lanBroadcastAddresses()
                cachedBroadcastAt = now
            }
            destinations = cachedBroadcastAddresses
        }
        lock.unlock()

        guard !destinations.isEmpty else { return 0 }

        let xatt = shouldSendXATT ? EFBPacketEncoder.encodeXATT(telemetry) : nil
        let xgps = shouldSendXGPS ? EFBPacketEncoder.encodeXGPS(telemetry) : nil
        let gdl90: (Data, Data, Data)? = shouldSendGDL90
            ? (
                EFBPacketEncoder.encodeGDL90Heartbeat(at: now),
                EFBPacketEncoder.encodeGDL90Ownship(telemetry),
                EFBPacketEncoder.encodeGDL90GeometricAltitude(telemetry)
            )
            : nil

        lock.lock()
        defer { lock.unlock() }
        let sock = ensureSocketLocked()
        guard sock >= 0 else { return 0 }

        var sentCount = 0
        if let xatt {
            for host in destinations {
                if sendUDP(socket: sock, data: xatt, host: host, port: EFBPacketEncoder.xgpsPort) {
                    sentCount += 1
                }
            }
        }
        if let xgps {
            for host in destinations {
                if sendUDP(socket: sock, data: xgps, host: host, port: EFBPacketEncoder.xgpsPort) {
                    sentCount += 1
                }
            }
        }
        if let (hb, own, geo) = gdl90 {
            for host in destinations {
                _ = sendUDP(socket: sock, data: hb, host: host, port: EFBPacketEncoder.gdl90Port)
                if sendUDP(socket: sock, data: own, host: host, port: EFBPacketEncoder.gdl90Port) {
                    sentCount += 1
                }
                _ = sendUDP(socket: sock, data: geo, host: host, port: EFBPacketEncoder.gdl90Port)
            }
        }
        return sentCount
    }

    private func ensureSocketLocked() -> Int32 {
        if fd >= 0 { return fd }
        let s = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { return -1 }
        var broadcast: Int32 = 1
        _ = setsockopt(s, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size))
        var noSigPipe: Int32 = 1
        _ = setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        fd = s
        return s
    }

    /// Discovers subnet broadcast IPv4 addresses on active, non-loopback network interfaces (e.g.
    /// `192.168.1.255`), falling back to `255.255.255.255` if none are found.
    public static func lanBroadcastAddresses() -> [String] {
        var addresses: [String] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return ["255.255.255.255"]
        }
        defer { freeifaddrs(first) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            let hasBroadcast = (flags & IFF_BROADCAST) != 0
            if isUp, !isLoopback, hasBroadcast,
               let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               let bcast = current.pointee.ifa_dstaddr, bcast.pointee.sa_family == UInt8(AF_INET) {
                var sin = bcast.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &sin, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buffer)
                    if !ip.isEmpty, !addresses.contains(ip) {
                        addresses.append(ip)
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }

        if addresses.isEmpty {
            return ["255.255.255.255"]
        }
        return addresses
    }

    private func sendUDP(socket sock: Int32, data: Data, host: String, port: UInt16) -> Bool {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard host.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
            return false
        }

        let sent = data.withUnsafeBytes { rawBuf -> ssize_t in
            guard let base = rawBuf.baseAddress else { return -1 }
            return withUnsafePointer(to: &addr) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.sendto(sock, base, data.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent == data.count
    }
}
