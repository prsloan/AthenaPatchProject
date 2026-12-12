// AthenaPatchInterfaceTests -- Unit tests for MSFS 2024 pure-Swift SimConnect wire protocol,
// native Navigraph Simlink Socket.IO framing, EFB XGPS/XATT + FAA GDL90 encoders, and TelemetryBridgeManager.
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import XCTest
@testable import AthenaPatchInterface

final class MSFS2024TelemetryBridgeTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-telemetry-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    // MARK: - SimConnectWire

    func testSimConnectOpenPacketLayoutAndHeader() {
        let packet = SimConnectWire.encodeOpen(appName: "AthenaTest", sendID: 42)
        // Header (16) + appName (256) + zero (4) + 0x00 (1) + "RS\0" (3) + 4 x UInt32 version fields (16) = 296
        XCTAssertEqual(packet.count, 296)
        XCTAssertEqual(readUInt32LE(packet, at: 0), 296)
        XCTAssertEqual(readUInt32LE(packet, at: 4), SimConnectWire.protocolSunRise)
        XCTAssertEqual(readUInt32LE(packet, at: 8), 0xF000_0001)
        XCTAssertEqual(readUInt32LE(packet, at: 12), 42)
        // Application name prefix
        XCTAssertEqual(String(decoding: packet[16..<26], as: UTF8.self), "AthenaTest")
        XCTAssertEqual(packet[26], 0)
        // Alias bytes at 16 + 256 + 4 = 276: [0x00, 'R', 'S', 0x00]
        XCTAssertEqual(Array(packet[276..<280]), [0x00, UInt8(ascii: "R"), UInt8(ascii: "S"), 0x00])
        XCTAssertEqual(readUInt32LE(packet, at: 280), 12)
        XCTAssertEqual(readUInt32LE(packet, at: 284), 2)
    }

    func testSimConnectAddToDataDefinitionAndRequestEncoding() {
        let defPkt = SimConnectWire.encodeAddToDataDefinition(
            defineID: 1,
            datumName: "PLANE LATITUDE",
            unitsName: "degrees",
            sendID: 7
        )
        // Header (16) + defineID (4) + datum (256) + unit (256) + dataType (4) + epsilon (4) + datumID (4) = 544
        XCTAssertEqual(defPkt.count, 544)
        XCTAssertEqual(readUInt32LE(defPkt, at: 0), 544)
        XCTAssertEqual(readUInt32LE(defPkt, at: 8), 0xF000_000C)
        XCTAssertEqual(readUInt32LE(defPkt, at: 12), 7)
        XCTAssertEqual(readUInt32LE(defPkt, at: 16), 1)
        XCTAssertEqual(readUInt32LE(defPkt, at: 532), SimConnectWire.dataTypeFloat64)
        XCTAssertEqual(readUInt32LE(defPkt, at: 540), SimConnectWire.unusedDatumID)

        let reqPkt = SimConnectWire.encodeRequestDataOnSimObject(
            requestID: 1,
            defineID: 1,
            interval: 6,
            sendID: 8
        )
        // Header (16) + 8 x UInt32 (32) = 48
        XCTAssertEqual(reqPkt.count, 48)
        XCTAssertEqual(readUInt32LE(reqPkt, at: 0), 48)
        XCTAssertEqual(readUInt32LE(reqPkt, at: 8), 0xF000_000E)
        XCTAssertEqual(readUInt32LE(reqPkt, at: 40), 6)
    }

    func testSimConnectStreamFramingHandlesFragmentationAndDecodesOwnship() {
        // Build a synthetic RecvOpen + RecvSimObjectData concatenated in one byte stream.
        var openBody = Data()
        appendFixedString("SunRise", length: 256, to: &openBody)
        for v: UInt32 in [12, 2, 282174, 999, 12, 2, 0, 0, 19, 0] {
            appendUInt32LE(v, to: &openBody)
        }
        let openFrame = makeServerFrame(recvID: 2, body: openBody)

        var simObjBody = Data()
        // requestID, objectID, defineID, flags, entryNumber, outOf, defineCount
        for v: UInt32 in [1, 0, 1, 0, 1, 1, 16] {
            appendUInt32LE(v, to: &simObjBody)
        }
        let values: [Double] = [
            34.39787,    // lat
            -119.73217,  // lon
            1234.5,      // alt true ft
            1200.0,      // alt agl ft
            1210.0,      // alt indicated ft
            106.2,       // gs kt
            112.0,       // ias kt
            114.5,       // tas kt
            -430.0,      // vs fpm
            -10.0,       // hdg true (wraps to 350)
            370.0,       // hdg mag (wraps to 10)
            64.0,        // track true
            -12.5,       // MSFS bank (negative = right wing down -> +12.5)
            -5.25,       // MSFS pitch (negative = nose up -> +5.25)
            1.5,         // turn rate
            1.02,        // gforce
        ]
        for value in values {
            appendFloat64LE(value, to: &simObjBody)
        }
        let dataFrame = makeServerFrame(recvID: 8, body: simObjBody)

        var combined = openFrame
        combined.append(dataFrame)

        // Feed fragmented chunks (split mid-frame) to verify incremental reassembly.
        var buffer = Data()
        let splitPoint = openFrame.count + 17
        buffer.append(combined.prefix(splitPoint))
        let firstBatch = SimConnectWire.drainMessages(from: &buffer)
        XCTAssertEqual(firstBatch.count, 1)
        if case .open(let info) = firstBatch[0] {
            XCTAssertEqual(info.applicationName, "SunRise")
            XCTAssertEqual(info.applicationVersionMajor, 12)
            XCTAssertEqual(info.simConnectVersionMinor, 2)
        } else {
            XCTFail("Expected .open, got \(firstBatch[0])")
        }
        XCTAssertEqual(buffer.count, 17, "Partial second frame must remain buffered")

        buffer.append(combined.dropFirst(splitPoint))
        let secondBatch = SimConnectWire.drainMessages(from: &buffer)
        XCTAssertEqual(secondBatch.count, 1)
        XCTAssertTrue(buffer.isEmpty)

        guard case .simObjectData(let reqID, _, _, let payload) = secondBatch[0] else {
            return XCTFail("Expected .simObjectData")
        }
        XCTAssertEqual(reqID, 1)
        let ownship = SimConnectWire.decodeOwnshipPayload(payload)
        XCTAssertNotNil(ownship)
        XCTAssertEqual(ownship?.latitudeDeg ?? 0, 34.39787, accuracy: 1e-6)
        XCTAssertEqual(ownship?.longitudeDeg ?? 0, -119.73217, accuracy: 1e-6)
        XCTAssertEqual(ownship?.headingTrueDeg ?? 0, 350.0, accuracy: 1e-6)
        XCTAssertEqual(ownship?.headingMagneticDeg ?? 0, 10.0, accuracy: 1e-6)
        XCTAssertEqual(ownship?.bankDeg ?? 0, 12.5, accuracy: 1e-6)
        XCTAssertEqual(ownship?.pitchDeg ?? 0, 5.25, accuracy: 1e-6)
        XCTAssertEqual(ownship?.verticalSpeedFPM ?? 0, -430.0, accuracy: 1e-6)
    }

    // MARK: - NavigraphSimlinkWire

    func testNavigraphSimlinkWireHandshakeAndOwnshipJSON() throws {
        XCTAssertEqual(NavigraphSimlinkWire.parseServerFrame("0{\"sid\":\"abc\"}"), .engineOpen)
        XCTAssertEqual(NavigraphSimlinkWire.parseServerFrame("2"), .enginePing)
        XCTAssertEqual(NavigraphSimlinkWire.parseServerFrame("40/v1/source,{\"sid\":\"xyz\"}"), .namespaceConnected)
        if case .namespaceError(let msg) = NavigraphSimlinkWire.parseServerFrame("44/v1/source,{\"message\":\"bad\"}") {
            XCTAssertTrue(msg.contains("bad"))
        } else {
            XCTFail("Expected .namespaceError")
        }

        let connect = NavigraphSimlinkWire.encodeConnectFrame()
        XCTAssertTrue(connect.hasPrefix("40/v1/source,{"))
        let connectJSON = try JSONSerialization.jsonObject(
            with: Data(connect.dropFirst("40/v1/source,".count).utf8)
        ) as? [String: Any]
        XCTAssertEqual(connectJSON?["id"] as? String, "athena-msfs2024")
        XCTAssertEqual(connectJSON?["displayName"] as? String, "MSFS 2024 (Athena Patch)")
        let caps = connectJSON?["capabilities"] as? [String: Any]
        XCTAssertEqual(caps?["events"] as? [String], ["telemetry.ownship"])

        let sample = sampleTelemetry()
        let event = NavigraphSimlinkWire.encodeOwnshipEventFrame(sample)
        XCTAssertTrue(event.hasPrefix("42/v1/source,["))
        let arr = try JSONSerialization.jsonObject(
            with: Data(event.dropFirst("42/v1/source,".count).utf8)
        ) as? [Any]
        XCTAssertEqual(arr?.first as? String, "telemetry.ownship")
        let payload = arr?.last as? [String: Any]
        XCTAssertEqual(payload?["type"] as? String, "standard")
        let aircraft = payload?["aircraft"] as? [String: Any]
        let pos = aircraft?["position"] as? [String: Double]
        XCTAssertEqual(pos?["latitude"] ?? 0, sample.latitudeDeg, accuracy: 1e-6)
        XCTAssertEqual(pos?["longitude"] ?? 0, sample.longitudeDeg, accuracy: 1e-6)
    }

    // MARK: - EFBPacketEncoder (XGPS / XATT / FAA GDL90)

    func testEFBXGPSAndXATTEncoding() {
        let sample = sampleTelemetry()
        let xgps = String(decoding: EFBPacketEncoder.encodeXGPS(sample), as: UTF8.self)
        // 1234.0 ft * 0.3048 = 376.1232 m -> 376.1, 106.0 kt * 0.514444 = 54.53 m/s
        XCTAssertEqual(xgps, "XGPSMSFS,-119.732170,34.397870,376.1,64.00,54.53")

        let xatt = String(decoding: EFBPacketEncoder.encodeXATT(sample), as: UTF8.self)
        XCTAssertEqual(xatt, "XATTMSFS,64.0,3.5,-1.2")
    }

    func testGDL90CRC16AndByteStuffingAndFrames() {
        // FAA GDL90 Public ICD Section 2.2.3 official CRC test vector:
        // Heartbeat [0x00, 0x81, 0x41, 0xDB, 0xD0, 0x08, 0x02] -> CRC 0x8BB3 (wire LSB-first: 0xB3, 0x8B)
        let icdVector = Data([0x00, 0x81, 0x41, 0xDB, 0xD0, 0x08, 0x02])
        XCTAssertEqual(EFBPacketEncoder.gdl90CRC16(icdVector), 0x8BB3)
        let icdFramed = EFBPacketEncoder.frameGDL90(icdVector)
        XCTAssertEqual(Array(icdFramed.suffix(3)), [0xB3, 0x8B, 0x7E])

        // Verify 0x7E and 0x7D inside payload are byte-stuffed with 0x7D escape.
        let special = Data([0x00, 0x7E, 0x7D])
        let framed = EFBPacketEncoder.frameGDL90(special)
        XCTAssertEqual(framed.first, 0x7E)
        XCTAssertEqual(framed.last, 0x7E)
        let interior = Array(framed.dropFirst().dropLast())
        XCTAssertFalse(interior.contains(0x7E), "Unescaped 0x7E flag must never appear inside a GDL90 frame")
        // Expect [0x00, 0x7D, 0x5E, 0x7D, 0x5D, ...]
        XCTAssertEqual(Array(interior.prefix(5)), [0x00, 0x7D, 0x5E, 0x7D, 0x5D])

        // Verify Ownship (0x0A) and Geometric Altitude (0x0B) frames have valid delimiters and IDs.
        let sample = sampleTelemetry()
        let hb = EFBPacketEncoder.encodeGDL90Heartbeat(at: Date(timeIntervalSince1970: 3600))
        XCTAssertEqual(hb.first, 0x7E)
        XCTAssertEqual(hb[1], 0x00)
        XCTAssertEqual(hb.last, 0x7E)

        let own = EFBPacketEncoder.encodeGDL90Ownship(sample)
        XCTAssertEqual(own.first, 0x7E)
        XCTAssertEqual(own[1], 0x0A)
        XCTAssertEqual(own.last, 0x7E)

        let geo = EFBPacketEncoder.encodeGDL90GeometricAltitude(sample)
        XCTAssertEqual(geo.first, 0x7E)
        XCTAssertEqual(geo[1], 0x0B)
        XCTAssertEqual(geo.last, 0x7E)
    }

    // MARK: - TelemetryBridgeManager config & validation

    func testTelemetryBridgeConfigPersistenceAndValidation() async throws {
        let cfgURL = tempRoot.appendingPathComponent("telemetry.json")
        let mgr = TelemetryBridgeManager(configURL: cfgURL)

        let defaults = mgr.loadConfig()
        XCTAssertTrue(defaults.simlinkEnabled)
        XCTAssertTrue(defaults.efbUDPEnabled)
        XCTAssertTrue(defaults.gdl90Enabled)
        XCTAssertEqual(defaults.targetHost, "")

        // Reject invalid IPv4 hostnames/strings
        XCTAssertThrowsError(try mgr.saveConfig(TelemetryBridgeConfig(targetHost: "not-an-ip"))) { error in
            XCTAssertEqual(error as? TelemetryBridgeError, .invalidTargetHost("not-an-ip"))
        }

        // Accept valid IPv4 address (with whitespace trimmed) and persist round-trip.
        let saved = try mgr.saveConfig(TelemetryBridgeConfig(
            simlinkEnabled: false,
            efbUDPEnabled: true,
            gdl90Enabled: false,
            targetHost: " 192.168.1.42 "
        ))
        XCTAssertEqual(saved.targetHost, "192.168.1.42")

        let reloaded = TelemetryBridgeManager(configURL: cfgURL).loadConfig()
        XCTAssertEqual(reloaded, saved)

        // Refuses to run when all outputs are disabled.
        _ = try mgr.saveConfig(TelemetryBridgeConfig(
            simlinkEnabled: false,
            efbUDPEnabled: false,
            gdl90Enabled: false,
            targetHost: ""
        ))
        do {
            try await mgr.run()
            XCTFail("Expected noOutputsEnabled")
        } catch let error as TelemetryBridgeError {
            XCTAssertEqual(error, .noOutputsEnabled)
        }
    }

    func testSimConnectTCPClientEndToEndOverLoopback() async throws {
        // Bind a real ephemeral loopback TCP listener acting as a minimal MSFS 2024 SimConnect server.
        let serverFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        defer { Darwin.close(serverFD) }

        var reuse: Int32 = 1
        setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(serverFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(Darwin.listen(serverFD, 1), 0)

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(serverFD, sa, &addrLen)
            }
        }
        XCTAssertEqual(nameRes, 0)
        let port = UInt16(bigEndian: boundAddr.sin_port)

        // Prepare server responses: RecvOpen followed by one RecvSimObjectData snapshot.
        var openBody = Data()
        appendFixedString("SunRise", length: 256, to: &openBody)
        for v: UInt32 in [12, 2, 282174, 999, 12, 2, 0, 0, 19, 0] {
            appendUInt32LE(v, to: &openBody)
        }
        let openFrame = makeServerFrame(recvID: 2, body: openBody)

        var simObjBody = Data()
        for v: UInt32 in [1, 0, 1, 0, 1, 1, 16] {
            appendUInt32LE(v, to: &simObjBody)
        }
        let values: [Double] = [
            34.4262, -119.8404, 1500, 1480, 1510, 110, 108, 112, 500, 270, 258, 270, -10, -4, 0, 1.0,
        ]
        for v in values { appendFloat64LE(v, to: &simObjBody) }
        let dataFrame = makeServerFrame(recvID: 8, body: simObjBody)

        let serverTask = Task.detached { () -> Int in
            let clientFD = Darwin.accept(serverFD, nil, nil)
            guard clientFD >= 0 else { return 0 }
            defer { Darwin.close(clientFD) }

            // Read client Open packet, reply with RecvOpen, then wait for registration + request packets.
            var buf = [UInt8](repeating: 0, count: 16384)
            let n1 = Darwin.recv(clientFD, &buf, buf.count, 0)
            guard n1 >= 296 else { return n1 }

            _ = openFrame.withUnsafeBytes { Darwin.send(clientFD, $0.baseAddress, openFrame.count, 0) }
            // Read AddToDataDefinition x16 + RequestDataOnSimObject x1
            var totalBytes = n1
            let expectedRegBytes = 16 * 544 + 48
            var regReceived = n1 - 296
            while regReceived < expectedRegBytes {
                let n = Darwin.recv(clientFD, &buf, buf.count, 0)
                if n <= 0 { break }
                regReceived += n
                totalBytes += n
            }
            _ = dataFrame.withUnsafeBytes { Darwin.send(clientFD, $0.baseAddress, dataFrame.count, 0) }
            try? await Task.sleep(nanoseconds: 200_000_000)
            return totalBytes
        }

        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var openInfo: SimConnectOpenInfo?
            var telemetry: SimConnectOwnshipTelemetry?
        }
        let collector = Collector()
        let client = SimConnectTCPClient(host: "127.0.0.1", port: port, appName: "AthenaLoopbackTest")
        let clientTask = Task {
            await client.runSession { event in
                collector.lock.lock()
                switch event {
                case .connected(let info):
                    collector.openInfo = info
                case .telemetry(let sample):
                    collector.telemetry = sample
                case .disconnected:
                    break
                }
                collector.lock.unlock()
            }
        }

        _ = await serverTask.value
        clientTask.cancel()
        await clientTask.value

        XCTAssertEqual(collector.openInfo?.applicationName, "SunRise")
        XCTAssertEqual(collector.telemetry?.latitudeDeg ?? 0, 34.4262, accuracy: 1e-4)
        XCTAssertEqual(collector.telemetry?.longitudeDeg ?? 0, -119.8404, accuracy: 1e-4)
        XCTAssertEqual(collector.telemetry?.bankDeg ?? 0, 10.0, accuracy: 1e-4)
        XCTAssertEqual(collector.telemetry?.pitchDeg ?? 0, 4.0, accuracy: 1e-4)
    }

    // MARK: - Helpers

    private func sampleTelemetry() -> SimConnectOwnshipTelemetry {
        SimConnectOwnshipTelemetry(
            latitudeDeg: 34.39787,
            longitudeDeg: -119.73217,
            altitudeTrueFeet: 1234.0,
            altitudeAGLFeet: 1180.0,
            altitudeIndicatedFeet: 1203.0,
            groundSpeedKnots: 106.0,
            indicatedAirspeedKnots: 112.0,
            trueAirspeedKnots: 115.0,
            verticalSpeedFPM: -430.0,
            headingTrueDeg: 64.0,
            headingMagneticDeg: 52.0,
            trackTrueDeg: 64.0,
            bankDeg: -1.2,
            pitchDeg: 3.5,
            turnRateDegPerSec: 0.0,
            gForce: 1.0
        )
    }

    private func makeServerFrame(recvID: UInt32, body: Data) -> Data {
        var frame = Data()
        appendUInt32LE(UInt32(12 + body.count), to: &frame)
        appendUInt32LE(SimConnectWire.protocolSunRise, to: &frame)
        appendUInt32LE(recvID, to: &frame)
        frame.append(body)
        return frame
    }

    private func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendFloat64LE(_ value: Double, to data: inout Data) {
        var le = value.bitPattern.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendFixedString(_ string: String, length: Int, to data: inout Data) {
        var bytes = Array(string.utf8.prefix(length))
        if bytes.count < length {
            bytes.append(contentsOf: repeatElement(UInt8(0), count: length - bytes.count))
        }
        data.append(contentsOf: bytes)
    }

    private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let s = data.startIndex + offset
        return UInt32(data[s])
            | (UInt32(data[s + 1]) << 8)
            | (UInt32(data[s + 2]) << 16)
            | (UInt32(data[s + 3]) << 24)
    }
}
