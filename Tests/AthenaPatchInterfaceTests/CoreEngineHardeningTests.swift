// AthenaPatchInterfaceTests -- Regression tests for core engine, VDF, FS, telemetry, and diagnostics hardening.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class CoreEngineHardeningTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-hardening-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testMSFSUserCfgManagerResolvesCrossoverUserProfile() throws {
        let prefix = tempRoot.appendingPathComponent("pfx", isDirectory: true)
        let crossoverDir = prefix.appendingPathComponent(
            "drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: crossoverDir, withIntermediateDirectories: true)
        let cfgURL = crossoverDir.appendingPathComponent("UserCfg.opt")
        let sample = """
        {Video
        \tAntiAliasing TAA
        \tFrameGeneration NONE
        \tVSync 0
        \tFrameLimiter 0
        }
        {Graphics
        \tPreset High
        \t{Traffic
        \t\tAircraftTrafficQuantity 1
        \t\tParkedAircraftQuantity 1
        \t}
        }
        """
        try sample.write(to: cfgURL, atomically: true, encoding: .utf8)

        let manager = MSFSUserCfgManager()
        let inspected = manager.inspect(prefix: prefix)
        XCTAssertTrue(inspected.exists)
        XCTAssertEqual(inspected.currentPreset, "High")
        XCTAssertEqual(inspected.filePath, cfgURL.path)

        let updated = try manager.setSimulatedAirTraffic(enabled: false, inPrefix: prefix)
        XCTAssertFalse(updated.simulatedAirTrafficEnabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cfgURL.path + MSFSUserCfgManager.backupSuffix))
    }

    func testSteamConfigVDFHandlesAppsCasingAndIgnoresUnrelatedBlocksAndNestedKeys() throws {
        let vdf = """
        "UserLocalConfigStore"
        {
        \t"Cloud"
        \t{
        \t\t"2537590"
        \t\t{
        \t\t\t"LaunchOptions"\t\t"WRONG_BLOCK"
        \t\t}
        \t}
        \t"Software"
        \t{
        \t\t"Valve"
        \t\t{
        \t\t\t"Steam"
        \t\t\t{
        \t\t\t\t"Apps"
        \t\t\t\t{
        \t\t\t\t\t"2537590"
        \t\t\t\t\t{
        \t\t\t\t\t\t"Nested"
        \t\t\t\t\t\t{
        \t\t\t\t\t\t\t"LaunchOptions"\t\t"NESTED_WRONG"
        \t\t\t\t\t\t}
        \t\t\t\t\t\t"SomeKey"\t\t"LaunchOptions"
        \t\t\t\t\t\t"LaunchOptions"\t\t"WINEMSYNC=1 %command%"
        \t\t\t\t\t}
        \t\t\t\t}
        \t\t\t}
        \t\t}
        \t}
        }
        """

        let appRange = try XCTUnwrap(SteamConfigManager.findAppBlockBodyRange(appId: 2537590, in: vdf))
        let extracted = SteamConfigManager.extractKeyValue(key: "LaunchOptions", in: String(vdf[appRange]))
        XCTAssertEqual(extracted, "WINEMSYNC=1 %command%")

        // App absent from Apps must NOT fall back into Cloud/999999.
        let vdfOnlyCloud = """
        "UserLocalConfigStore"
        {
        \t"Cloud"
        \t{
        \t\t"999999"
        \t\t{
        \t\t\t"LaunchOptions"\t\t"WRONG"
        \t\t}
        \t}
        \t"Software"
        \t{
        \t\t"Valve"
        \t\t{
        \t\t\t"Steam"
        \t\t\t{
        \t\t\t\t"apps"
        \t\t\t\t{
        \t\t\t\t}
        \t\t\t}
        \t\t}
        \t}
        }
        """
        XCTAssertNil(SteamConfigManager.findAppBlockBodyRange(appId: 999999, in: vdfOnlyCloud))
    }

    func testMigrateLaunchOptionsAppendsCommandPlaceholderWhenAbsent() throws {
        let steamRoot = tempRoot.appendingPathComponent("Steam", isDirectory: true)
        let cfgDir = steamRoot.appendingPathComponent("userdata/42/config", isDirectory: true)
        try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let vdfURL = cfgDir.appendingPathComponent("localconfig.vdf")
        let vdf = """
        "UserLocalConfigStore"
        {
        \t"Software"
        \t{
        \t\t"Valve"
        \t\t{
        \t\t\t"Steam"
        \t\t\t{
        \t\t\t\t"apps"
        \t\t\t\t{
        \t\t\t\t\t"2537590"
        \t\t\t\t\t{
        \t\t\t\t\t\t"LaunchOptions"\t\t"FOO=bar -windowed"
        \t\t\t\t\t}
        \t\t\t\t}
        \t\t\t}
        \t\t}
        \t}
        }
        """
        try vdf.write(to: vdfURL, atomically: true, encoding: .utf8)

        let manager = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })
        let store = ProfileStore(profilesDirectory: tempRoot.appendingPathComponent("profiles", isDirectory: true))
        let res = try manager.migrateLaunchOptions(
            for: 2537590,
            into: store,
            requiredTokens: ["NOTPROTON_ATHENA_2537590=1"]
        )
        XCTAssertTrue(res.trimmedLaunchOptions.contains("NOTPROTON_ATHENA_2537590=1"))
        XCTAssertTrue(res.trimmedLaunchOptions.hasSuffix("%command%"))
    }

    func testLocalFileSystemHandlesBrokenSymlinksInRemoveAndMove() throws {
        let fs = LocalFileSystem()
        let broken = tempRoot.appendingPathComponent("dangling-link")
        try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: "/nonexistent/athena/target")

        // removeItem must remove dangling symlinks rather than ignoring them.
        try fs.removeItem(at: broken)
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: broken.path))

        // moveItem onto an existing dangling symlink must succeed cleanly.
        try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: "/nonexistent/athena/target")
        let src = tempRoot.appendingPathComponent("real-file.txt")
        try Data("hello".utf8).write(to: src)
        try fs.moveItem(from: src, to: broken)
        XCTAssertEqual(try Data(contentsOf: broken), Data("hello".utf8))
    }

    func testAthenaIdentitySafelyEncodesUnusualReleaseTags() {
        let asset = AthenaIdentity.releaseAssetURL(tag: "v1.0 beta", fileName: "athena engine.dylib")
        XCTAssertTrue(asset.absoluteString.contains("v1.0%20beta"))
        XCTAssertTrue(asset.absoluteString.contains("athena%20engine.dylib"))

        let page = AthenaIdentity.releasePageURL(tag: "v1.0 beta")
        XCTAssertTrue(page.absoluteString.contains("v1.0%20beta"))
    }

    func testIssueReportBuilderSanitizesBoundariesWinePathsCredentialsAndFences() throws {
        let raw = """
        Home: /Users/john/file and sibling /Users/johnny/file
        Wine: Z:\\Users\\alice\\AppData\\Roaming\\MSFS and C:\\Steam\\userdata\\98765432\\config
        Auth: Authorization: Bearer eyJhbGciOi.secret-token_123
        URL: https://pilot:supersecret@sim.example.com/api
        """
        let clean = IssueReportBuilder.sanitize(raw, homePath: "/Users/john")
        XCTAssertTrue(clean.contains("Home: ~/file"))
        XCTAssertFalse(clean.contains("~ny"), "Home prefix replacement must respect path boundaries")
        XCTAssertFalse(clean.contains("johnny"))
        XCTAssertFalse(clean.contains("alice"))
        XCTAssertFalse(clean.contains("98765432"))
        XCTAssertFalse(clean.contains("secret-token_123"))
        XCTAssertFalse(clean.contains("supersecret"))
        XCTAssertTrue(clean.contains("Bearer <redacted>"))
        XCTAssertTrue(clean.contains("https://<redacted>@sim.example.com/api"))

        // Backticks in log tail must not break out of fenced code block.
        let logURL = tempRoot.appendingPathComponent("notproton-wine.log")
        let bigPrefix = String(repeating: "prefix-line\n", count: 400)
        let tailText = bigPrefix + "line1\n```\nline2\n"
        try tailText.write(to: logURL, atomically: true, encoding: .utf8)
        let readTail = try XCTUnwrap(IssueReportBuilder.readSanitizedLogTail(at: logURL, maxLines: 5, maxBytes: 128))
        XCTAssertTrue(readTail.contains("line1"))
        XCTAssertTrue(readTail.contains("line2"))

        let game = GameIssueContext(
            id: "msfs-2024",
            title: "MSFS 2024",
            steamAppId: 2537590,
            fixStatus: .installed,
            graphicsBackend: "D3DMetal 4",
            wineLogTail: "before\n```\nafter"
        )
        let draft = IssueReportBuilder.buildDraft(
            context: IssueReportContext(
                hardware: HardwareProfile(chipBrand: "Apple M5 Max", chipFamily: .m5, macOSMajor: 27, macOSMinor: 3, logicalCores: 18, memoryGB: 48),
                selectedGame: game
            ),
            maxURLLength: 450
        )
        XCTAssertTrue(draft.diagnosticsMarkdown.contains("````text"))
        XCTAssertTrue(draft.wasURLTruncated)
    }

    func testSimConnectOwnshipSanitizesNonFiniteFieldsAndDetectsDesync() {
        var payload = Data()
        func appendDouble(_ v: Double) {
            var bits = v.bitPattern.littleEndian
            payload.append(Data(bytes: &bits, count: 8))
        }
        appendDouble(33.9425)        // lat
        appendDouble(-118.4081)      // lon
        appendDouble(125.0)          // altTrue
        appendDouble(.nan)           // altAGL
        appendDouble(.infinity)      // altIndicated
        appendDouble(.nan)           // gsKnots
        appendDouble(100.0)          // ias
        appendDouble(105.0)          // tas
        appendDouble(-.infinity)     // vsFPM
        appendDouble(.nan)           // hdgTrue
        appendDouble(250.0)          // hdgMag
        appendDouble(.nan)           // trackTrue
        appendDouble(0.0)            // bank
        appendDouble(0.0)            // pitch
        appendDouble(0.0)            // turnRate
        appendDouble(.nan)           // gForce

        let ownship = SimConnectWire.decodeOwnshipPayload(payload)
        XCTAssertNotNil(ownship)
        if let ownship {
            // Must not trap in Int(...) conversion inside EFBPacketEncoder.
            let gdl = EFBPacketEncoder.encodeGDL90Ownship(ownship)
            XCTAssertFalse(gdl.isEmpty)
        }

        // Corrupt packet length (< 12) must flag desync.
        var badBuf = Data([0x04, 0x00, 0x00, 0x00, 0, 0, 0, 0, 0, 0, 0, 0])
        let drained = SimConnectWire.drainMessagesCheckingFraming(from: &badBuf)
        XCTAssertTrue(drained.desynchronized)
        XCTAssertTrue(badBuf.isEmpty)
    }

    func testCrashDiagnosticEngineReadsNonUTF8LogsWithoutThrowing() throws {
        let logURL = tempRoot.appendingPathComponent("non-utf8.log")
        var bytes = Data("Crash log with invalid bytes: ".utf8)
        bytes.append(contentsOf: [0xFF, 0xFE, 0x80, 0x99])
        bytes.append(contentsOf: "\nend\n".utf8)
        try bytes.write(to: logURL)

        let manifest = GameManifest(
            id: "test-game",
            title: "Test Game",
            steamAppId: 12345,
            executable: "game.exe",
            supportTier: .playable,
            graphicsBackend: "D3DMetal",
            summary: "Test",
            strategy: .declarative,
            payloads: []
        )
        let diagnosis = try CrashDiagnosticEngine.default().diagnoseFile(at: logURL, for: manifest)
        XCTAssertTrue(diagnosis.headline.contains("non-utf8.log"))
    }

    func testURLSessionHTTPFetcherRejectsFileScheme() async {
        let fetcher = URLSessionHTTPFetcher()
        let fileURL = URL(fileURLWithPath: "/etc/hosts")
        do {
            _ = try await fetcher.fetchData(from: fileURL)
            XCTFail("Expected file:// URL to be rejected")
        } catch let error as PayloadRepositoryError {
            if case .invalidDownloadURL = error {
                // Expected.
            } else {
                XCTFail("Unexpected PayloadRepositoryError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMSFSLogAnalyzerDoesNotGrabUnrelatedNumberBeforeFps() {
        let log = "frame #999 hb-framestat: waiting for fps data\n"
        let summary = MSFSLogAnalyzer.parse(log)
        XCTAssertEqual(summary.frameStatSamples, 0)
        XCTAssertNil(summary.medianFps)
    }
}
