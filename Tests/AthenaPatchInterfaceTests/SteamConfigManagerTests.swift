// AthenaPatchInterfaceTests -- Unit tests for SteamConfigManager (CompatToolMapping & LaunchOptions migration).
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class SteamConfigManagerTests: XCTestCase {
    private var tmpDir: URL!
    private var steamRoot: URL!
    private var profilesDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-steam-cfg-tests-\(UUID().uuidString)", isDirectory: true)
        steamRoot = tmpDir.appendingPathComponent("Steam", isDirectory: true)
        profilesDir = tmpDir.appendingPathComponent("profiles", isDirectory: true)
        try FileManager.default.createDirectory(
            at: steamRoot.appendingPathComponent("config", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: steamRoot.appendingPathComponent("compatibilitytools.d/notproton-26.3", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: steamRoot.appendingPathComponent("compatibilitytools.d/notproton-fex-rosetta-41073", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: steamRoot.appendingPathComponent("compatibilitytools.d/notproton-fex-rosetta-41303", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: steamRoot.appendingPathComponent("userdata/1328709/config", isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testCompatToolReadResolveUpsertAndSteamRunningGuard() throws {
        let sampleConfigVDF = """
        "InstallConfigStore"
        {
        \t"Software"
        \t{
        \t\t"Valve"
        \t\t{
        \t\t\t"Steam"
        \t\t\t{
        \t\t\t\t"CompatToolMapping"
        \t\t\t\t{
        \t\t\t\t\t"0"
        \t\t\t\t\t{
        \t\t\t\t\t\t"name"\t\t"notproton-26.3"
        \t\t\t\t\t\t"config"\t\t""
        \t\t\t\t\t\t"priority"\t\t"75"
        \t\t\t\t\t}
        \t\t\t\t\t"2835570"
        \t\t\t\t\t{
        \t\t\t\t\t\t"name"\t\t"notproton-26.3"
        \t\t\t\t\t\t"config"\t\t""
        \t\t\t\t\t\t"priority"\t\t"250"
        \t\t\t\t\t}
        \t\t\t\t}
        \t\t\t\t"DownloadThrottleKbps"\t\t"0"
        \t\t\t}
        \t\t}
        \t}
        }
        """
        try sampleConfigVDF.write(to: steamRoot.appendingPathComponent("config/config.vdf"), atomically: true, encoding: .utf8)

        let fh6Manifest = GameManifest(
            id: "forza-horizon-6",
            title: "Forza Horizon 6",
            steamAppId: 2483190,
            executable: "forzahorizon6.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4",
            summary: "FH6",
            strategy: .declarative,
            payloads: [FilePayload(source: "d3d12-fh6.dll", destination: "d3d12.dll")],
            recommendedCompatTool: CompatToolRecommendation(
                pattern: "notproton-fex-rosetta-*",
                label: "NotProton CrossOver Preview (Rosetta)",
                reason: "Required for D3DMetal 4.0b3"
            )
        )

        // 1. Guard refuses writes while Steam is running
        let runningMgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { true })
        XCTAssertThrowsError(try runningMgr.setCompatTool("notproton-fex-rosetta-41303", for: 2483190)) { error in
            XCTAssertEqual(error as? SteamConfigError, .steamIsRunning)
        }

        // 2. When Steam is closed, detects inherited mismatch and resolves newest Rosetta tool (41303 > 41073)
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })
        let initialStatus = mgr.compatToolStatus(for: fh6Manifest)
        XCTAssertEqual(
            initialStatus,
            .mismatch(
                activeTool: "notproton-26.3",
                isInheritedDefault: true,
                targetTool: "notproton-fex-rosetta-41303",
                recommendedLabel: "NotProton CrossOver Preview (Rosetta)",
                reason: "Required for D3DMetal 4.0b3"
            )
        )

        // 3. Upsert inserts 2483190 cleanly without disturbing 0, 2835570, or DownloadThrottleKbps
        try mgr.setCompatTool("notproton-fex-rosetta-41303", for: 2483190)
        XCTAssertEqual(
            mgr.compatToolStatus(for: fh6Manifest),
            .configured(
                activeTool: "notproton-fex-rosetta-41303",
                isInheritedDefault: false,
                recommendedLabel: "NotProton CrossOver Preview (Rosetta)"
            )
        )
        XCTAssertEqual(mgr.currentCompatTool(for: 2835570).toolName, "notproton-26.3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: steamRoot.appendingPathComponent("config/config.vdf.athena-backup").path))

        // 4. Updating an existing per-app entry replaces its name cleanly
        try mgr.setCompatTool("notproton-fex-rosetta-41073", for: 2483190)
        XCTAssertEqual(mgr.currentCompatTool(for: 2483190).toolName, "notproton-fex-rosetta-41073")
    }

    func testLegacyLaunchOptionsInspectionAndMigration() throws {
        let localConfig = """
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
        \t\t\t\t\t"2483190"
        \t\t\t\t\t{
        \t\t\t\t\t\t"LastPlayed"\t\t"1796700370"
        \t\t\t\t\t\t"LaunchOptions"\t\t"STEAM_DYLD_INSERT_LIBRARIES=\\"\\" WINEMSYNC=1 NOTPROTON_MGF_ENGINE=1 NOTPROTON_ENV_D3DM_VENDOR_ID=4318 NOTPROTON_ENV_D3DM_DEVICE_DESCRIPTION=\\"NVIDIA GeForce RTX 4070\\" D3DM_MAX_FPS=60 MTL_HUD_ENABLED=1 %command% --windowed"
        \t\t\t\t\t}
        \t\t\t\t}
        \t\t\t}
        \t\t}
        \t}
        }
        """
        let lcURL = steamRoot.appendingPathComponent("userdata/1328709/config/localconfig.vdf")
        try localConfig.write(to: lcURL, atomically: true, encoding: .utf8)

        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })
        let inspection = try XCTUnwrap(mgr.inspectLaunchOptions(for: 2483190))
        XCTAssertTrue(inspection.needsMigration)
        XCTAssertEqual(inspection.migratableEnv["D3DM_VENDOR_ID"], "4318")
        XCTAssertEqual(inspection.migratableEnv["D3DM_DEVICE_DESCRIPTION"], "NVIDIA GeForce RTX 4070")
        XCTAssertEqual(inspection.migratableEnv["D3DM_MAX_FPS"], "60")
        XCTAssertEqual(inspection.migratableEnv["MTL_HUD_ENABLED"], "1")
        XCTAssertEqual(
            inspection.keptLaunchOptions,
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_MGF_ENGINE=1 %command% --windowed"
        )

        let store = ProfileStore(profilesDirectory: profilesDir)
        let res = try mgr.migrateLaunchOptions(for: 2483190, into: store)
        XCTAssertEqual(res.importedKeys, ["D3DM_DEVICE_DESCRIPTION", "D3DM_MAX_FPS", "D3DM_VENDOR_ID", "MTL_HUD_ENABLED"])

        let savedProfile = try XCTUnwrap(store.loadProfile(for: 2483190))
        XCTAssertEqual(savedProfile.values["D3DM_DEVICE_DESCRIPTION"], "NVIDIA GeForce RTX 4070")
        XCTAssertEqual(savedProfile.values["D3DM_MAX_FPS"], "60")

        // Re-inspecting localconfig.vdf after migration must report zero migratable legacy vars
        let after = try XCTUnwrap(mgr.inspectLaunchOptions(for: 2483190))
        XCTAssertFalse(after.needsMigration)
        XCTAssertEqual(
            after.rawLaunchOptions,
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_MGF_ENGINE=1 %command% --windowed"
        )
    }

    func testLaunchOptionsStatusAndApplyMinimalLaunchOptions() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-steam-launchopts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userCfg = tmp.appendingPathComponent("userdata/1328709/config")
        try FileManager.default.createDirectory(at: userCfg, withIntermediateDirectories: true)

        let localConfig = """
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
        \t\t\t\t\t"4517540"
        \t\t\t\t\t{
        \t\t\t\t\t\t"LastPlayed"\t\t"1796886137"
        \t\t\t\t\t\t"LaunchOptions"\t\t""
        \t\t\t\t\t}
        \t\t\t\t\t"2916700"
        \t\t\t\t\t{
        \t\t\t\t\t\t"LastPlayed"\t\t"1796886138"
        \t\t\t\t\t}
        \t\t\t\t}
        \t\t\t}
        \t\t}
        \t}
        }
        """
        let lcURL = userCfg.appendingPathComponent("localconfig.vdf")
        try localConfig.write(to: lcURL, atomically: true, encoding: .utf8)

        let demoManifest = GameManifest(
            id: "attack-on-titan-3-demo",
            title: "A.O.T. 3 DEMO",
            steamAppId: 4517540,
            executable: "AOT3_Demo.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4",
            summary: "Demo",
            strategy: .declarative,
            defaultEnv: [
                "WINEMSYNC": "1",
                "WINEDEBUG": "-all",
                "NOTPROTON_ATHENA_ENGINE": "1",
                "STEAM_DYLD_INSERT_LIBRARIES": "",
            ]
        )
        let fullManifest = GameManifest(
            id: "attack-on-titan-3",
            title: "Attack on Titan 3",
            steamAppId: 2916700,
            executable: "AOT3.exe",
            supportTier: .testing,
            graphicsBackend: "D3DMetal 4",
            summary: "Full",
            strategy: .declarative,
            defaultEnv: demoManifest.defaultEnv
        )

        // Steam running guard must prevent writes.
        let runningMgr = SteamConfigManager(steamRoot: tmp, isSteamRunning: { true })
        XCTAssertThrowsError(try runningMgr.applyMinimalLaunchOptions(for: demoManifest, useAthenaHook: true)) { err in
            XCTAssertEqual(err as? SteamConfigError, .steamIsRunning)
        }

        let mgr = SteamConfigManager(steamRoot: tmp, isSteamRunning: { false })
        XCTAssertFalse(mgr.hasRuntimeHookActivation(for: 4517540))
        if case .missingTokens(_, let rec, let missing) = mgr.launchOptionsStatus(for: demoManifest, useAthenaHook: true) {
            XCTAssertEqual(rec, "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_ATHENA_ENGINE=1 %command%")
            XCTAssertEqual(missing, ["STEAM_DYLD_INSERT_LIBRARIES=\"\"", "WINEMSYNC=1", "NOTPROTON_ATHENA_ENGINE=1"])
        } else {
            XCTFail("Expected .missingTokens for empty LaunchOptions")
        }

        // Apply to existing empty "LaunchOptions" key.
        let writtenDemo = try mgr.applyMinimalLaunchOptions(for: demoManifest, useAthenaHook: true)
        XCTAssertEqual(writtenDemo, "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_ATHENA_ENGINE=1 %command%")
        XCTAssertTrue(mgr.hasRuntimeHookActivation(for: 4517540))
        if case .configured(let current, _) = mgr.launchOptionsStatus(for: demoManifest, useAthenaHook: true) {
            XCTAssertEqual(current, writtenDemo)
        } else {
            XCTFail("Expected .configured after applying minimal LaunchOptions")
        }

        // Apply to app block that had no "LaunchOptions" key at all.
        let writtenFull = try mgr.applyMinimalLaunchOptions(for: fullManifest, useAthenaHook: true)
        XCTAssertEqual(writtenFull, "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_ATHENA_ENGINE=1 %command%")
        XCTAssertTrue(mgr.hasRuntimeHookActivation(for: 2916700))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lcURL.path + ".athena-backup"))
    }
}
