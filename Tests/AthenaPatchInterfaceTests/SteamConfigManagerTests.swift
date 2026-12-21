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

    // MARK: - Minimal launch options

    private static let demoAppId: UInt32 = 4517540
    private static let minimalDemoLine =
        "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_ATHENA_ENGINE=1 %command%"

    private var localConfigURL: URL {
        steamRoot.appendingPathComponent("userdata/1328709/config/localconfig.vdf")
    }

    private func aot3Manifest(id: String = "attack-on-titan-3-demo", appId: UInt32? = demoAppId) -> GameManifest {
        GameManifest(
            id: id,
            title: "A.O.T. 3",
            steamAppId: appId,
            executable: "AOT3.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4",
            summary: "test",
            strategy: .declarative,
            defaultEnv: [
                "WINEMSYNC": "1",
                "WINEDEBUG": "-all",
                "NOTPROTON_ATHENA_ENGINE": "1",
                "STEAM_DYLD_INSERT_LIBRARIES": "",
            ]
        )
    }

    /// Writes a `localconfig.vdf` with one block per app; a `nil` value leaves `LaunchOptions` out.
    private func writeLocalConfig(_ launchOptionsByApp: KeyValuePairs<UInt32, String?>) throws {
        var appBlocks = ""
        for (appId, launchOptions) in launchOptionsByApp {
            appBlocks += "\t\t\t\t\t\"\(appId)\"\n\t\t\t\t\t{\n\t\t\t\t\t\t\"LastPlayed\"\t\t\"1796886137\"\n"
            if let launchOptions {
                let escaped = launchOptions.replacingOccurrences(of: "\"", with: "\\\"")
                appBlocks += "\t\t\t\t\t\t\"LaunchOptions\"\t\t\"\(escaped)\"\n"
            }
            appBlocks += "\t\t\t\t\t}\n"
        }
        let text = """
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
        \(appBlocks)\t\t\t\t}
        \t\t\t}
        \t\t}
        \t}
        }
        """
        try text.write(to: localConfigURL, atomically: true, encoding: .utf8)
    }

    private func applyMinimalDemoLine(with manager: SteamConfigManager) throws -> String {
        try manager.applyMinimalLaunchOptions(Self.minimalDemoLine, for: Self.demoAppId)
    }

    func testLaunchOptionsReportAndApplyMinimalLaunchOptions() throws {
        let fullAppId: UInt32 = 2916700
        try writeLocalConfig([Self.demoAppId: "", fullAppId: nil])
        let demoManifest = aot3Manifest()
        let fullManifest = aot3Manifest(id: "attack-on-titan-3", appId: fullAppId)
        XCTAssertEqual(
            SteamConfigManager.minimalLaunchOptions(for: demoManifest, useAthenaHook: true),
            Self.minimalDemoLine
        )

        // Steam running guard must prevent writes.
        let runningMgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { true })
        XCTAssertThrowsError(try applyMinimalDemoLine(with: runningMgr)) { err in
            XCTAssertEqual(err as? SteamConfigError, .steamIsRunning)
        }

        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })
        let before = mgr.launchOptionsReport(for: demoManifest, useAthenaHook: true)
        XCTAssertFalse(before.activatesRuntimeHook)
        XCTAssertEqual(
            before.status,
            .missingTokens(
                current: "",
                recommended: Self.minimalDemoLine,
                missing: ["STEAM_DYLD_INSERT_LIBRARIES=\"\"", "WINEMSYNC=1", "NOTPROTON_ATHENA_ENGINE=1"]
            )
        )

        // Apply to an existing empty "LaunchOptions" key.
        XCTAssertEqual(try applyMinimalDemoLine(with: mgr), Self.minimalDemoLine)
        let after = mgr.launchOptionsReport(for: demoManifest, useAthenaHook: true)
        XCTAssertTrue(after.activatesRuntimeHook)
        XCTAssertEqual(after.status, .configured(current: Self.minimalDemoLine, recommended: Self.minimalDemoLine))

        // Apply to an app block that had no "LaunchOptions" key at all.
        let fullBefore = mgr.launchOptionsReport(for: fullManifest, useAthenaHook: true)
        XCTAssertEqual(
            fullBefore.status,
            .missingTokens(
                current: nil,
                recommended: Self.minimalDemoLine,
                missing: ["STEAM_DYLD_INSERT_LIBRARIES=\"\"", "WINEMSYNC=1", "NOTPROTON_ATHENA_ENGINE=1"]
            )
        )
        XCTAssertEqual(try mgr.applyMinimalLaunchOptions(Self.minimalDemoLine, for: fullAppId), Self.minimalDemoLine)
        XCTAssertTrue(mgr.launchOptionsReport(for: fullManifest, useAthenaHook: true).activatesRuntimeHook)
        XCTAssertTrue(FileManager.default.fileExists(atPath: localConfigURL.path + ".athena-backup"))

        // The other app's line is left exactly as written.
        XCTAssertEqual(
            mgr.launchOptionsReport(for: demoManifest, useAthenaHook: true).status,
            .configured(current: Self.minimalDemoLine, recommended: Self.minimalDemoLine)
        )
    }

    func testApplyMinimalLaunchOptionsKeepsTheUsersOwnTokensAndArguments() throws {
        try writeLocalConfig([Self.demoAppId: "MTL_HUD_ENABLED=1 WINEMSYNC=1 %command% --windowed -dx12"])
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })

        let report = mgr.launchOptionsReport(for: aot3Manifest(), useAthenaHook: true)
        XCTAssertFalse(report.activatesRuntimeHook)
        XCTAssertEqual(
            report.status,
            .missingTokens(
                current: "MTL_HUD_ENABLED=1 WINEMSYNC=1 %command% --windowed -dx12",
                recommended: Self.minimalDemoLine,
                missing: ["STEAM_DYLD_INSERT_LIBRARIES=\"\"", "NOTPROTON_ATHENA_ENGINE=1"]
            )
        )

        // Missing tokens go just before %command%; everything the user wrote stays in place.
        let merged = "MTL_HUD_ENABLED=1 WINEMSYNC=1 STEAM_DYLD_INSERT_LIBRARIES=\"\" NOTPROTON_ATHENA_ENGINE=1 "
            + "%command% --windowed -dx12"
        XCTAssertEqual(try applyMinimalDemoLine(with: mgr), merged)
        XCTAssertEqual(
            mgr.launchOptionsReport(for: aot3Manifest(), useAthenaHook: true).status,
            .configured(current: merged, recommended: Self.minimalDemoLine)
        )

        // Applying again changes nothing.
        let textAfterFirstApply = try String(contentsOf: localConfigURL, encoding: .utf8)
        XCTAssertEqual(try applyMinimalDemoLine(with: mgr), merged)
        XCTAssertEqual(try String(contentsOf: localConfigURL, encoding: .utf8), textAfterFirstApply)
    }

    func testApplyMinimalLaunchOptionsAppendsTheCommandPlaceholderWhenTheLineHasNone() throws {
        try writeLocalConfig([Self.demoAppId: "MTL_HUD_ENABLED=1"])
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })

        XCTAssertEqual(
            try applyMinimalDemoLine(with: mgr),
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_ATHENA_ENGINE=1 MTL_HUD_ENABLED=1 %command%"
        )
    }

    func testEquivalentLaunchTokensCountAsConfiguredAndAreNotRewritten() throws {
        let equivalentLines = [
            // '' quoting and the legacy MacGameFix engine token.
            "STEAM_DYLD_INSERT_LIBRARIES='' WINEMSYNC=1 NOTPROTON_MGF_ENGINE=1 %command%",
            // The per-game activation token.
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 \(AthenaHookManager.profileConfToken(for: Self.demoAppId))=1 %command%",
            // An explicit plugin path, for either hook.
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_PLUGIN_LIBS=/plugins/athena-engine.dylib %command%",
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_PLUGIN_LIBS=/plugins/mgf-engine.dylib %command%",
        ]
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })

        for line in equivalentLines {
            try writeLocalConfig([Self.demoAppId: line])
            let report = mgr.launchOptionsReport(for: aot3Manifest(), useAthenaHook: true)
            XCTAssertTrue(report.activatesRuntimeHook, line)
            XCTAssertEqual(report.status, .configured(current: line, recommended: Self.minimalDemoLine), line)

            XCTAssertEqual(try applyMinimalDemoLine(with: mgr), line)
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: localConfigURL.path + ".athena-backup"),
                "A line that needs no change must not be rewritten: \(line)"
            )
        }

        // A plugin path for some other library does not activate the hook.
        try writeLocalConfig([Self.demoAppId: "WINEMSYNC=1 NOTPROTON_PLUGIN_LIBS=/plugins/other.dylib %command%"])
        XCTAssertFalse(mgr.launchOptionsReport(for: aot3Manifest(), useAthenaHook: true).activatesRuntimeHook)
    }

    func testAUsersOwnValueForATunableKeyCountsAsConfiguredAndIsNotOverridden() throws {
        let manifest = GameManifest(
            id: "tunable-keys",
            title: "Tunable Keys",
            steamAppId: Self.demoAppId,
            executable: "Game.exe",
            supportTier: .playable,
            graphicsBackend: "D3DMetal 4",
            summary: "test",
            strategy: .declarative,
            defaultEnv: [
                "WINEMSYNC": "1",
                "NOTPROTON_RETINA": "1",
                "NOTPROTON_ENV_WINEDEBUG": "-all",
                "NOTPROTON_ROSETTA_TRAP_BOOST": "1",
                "NOTPROTON_ATHENA_ENGINE": "1",
                "STEAM_DYLD_INSERT_LIBRARIES": "",
            ]
        )
        let minimalLine = SteamConfigManager.minimalLaunchOptions(for: manifest, useAthenaHook: true)
        XCTAssertEqual(
            minimalLine,
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_RETINA=1 NOTPROTON_ENV_WINEDEBUG=-all "
                + "NOTPROTON_ATHENA_ENGINE=1 NOTPROTON_ROSETTA_TRAP_BOOST=1 %command%"
        )
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })

        // The user's own values for the tunable keys, plus a custom variable and game arguments.
        let customLine = "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=0 NOTPROTON_RETINA=0 "
            + "NOTPROTON_ENV_WINEDEBUG=+seh,+tid NOTPROTON_ROSETTA_TRAP_BOOST=0 MTL_HUD_ENABLED=1 "
            + "NOTPROTON_ATHENA_ENGINE=1 %command% -dx12"
        try writeLocalConfig([Self.demoAppId: customLine])
        XCTAssertEqual(
            mgr.launchOptionsReport(for: manifest, useAthenaHook: true).status,
            .configured(current: customLine, recommended: minimalLine)
        )
        XCTAssertEqual(try mgr.applyMinimalLaunchOptions(minimalLine, for: Self.demoAppId), customLine)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: localConfigURL.path + ".athena-backup"),
            "A line that only differs in the user's own values must not be rewritten"
        )

        // A tunable key that is absent is still asked for, and added without touching the others.
        try writeLocalConfig([Self.demoAppId: "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=0 NOTPROTON_ATHENA_ENGINE=1 %command%"])
        guard case .missingTokens(_, _, let missingTunables) = mgr.launchOptionsReport(for: manifest, useAthenaHook: true).status else {
            return XCTFail("Expected the absent tunable keys to be reported")
        }
        XCTAssertEqual(
            missingTunables,
            ["NOTPROTON_RETINA=1", "NOTPROTON_ENV_WINEDEBUG=-all", "NOTPROTON_ROSETTA_TRAP_BOOST=1"]
        )

        // A key that only starts with a tunable key's name does not stand in for it.
        try writeLocalConfig([Self.demoAppId: "WINEMSYNC_EXTRA=1 %command%"])
        guard case .missingTokens(_, _, let missingAfterLookalike) = mgr.launchOptionsReport(for: manifest, useAthenaHook: true).status else {
            return XCTFail("Expected missing tokens")
        }
        XCTAssertTrue(missingAfterLookalike.contains("WINEMSYNC=1"))

        // The switch that loads the hook, and the emptied overlay variable, must still match.
        let strictLine = "STEAM_DYLD_INSERT_LIBRARIES=/overlay.dylib WINEMSYNC=1 NOTPROTON_RETINA=1 "
            + "NOTPROTON_ENV_WINEDEBUG=-all NOTPROTON_ATHENA_ENGINE=0 NOTPROTON_ROSETTA_TRAP_BOOST=1 %command%"
        try writeLocalConfig([Self.demoAppId: strictLine])
        let strictReport = mgr.launchOptionsReport(for: manifest, useAthenaHook: true)
        XCTAssertFalse(strictReport.activatesRuntimeHook)
        XCTAssertEqual(
            strictReport.status,
            .missingTokens(
                current: strictLine,
                recommended: minimalLine,
                missing: ["STEAM_DYLD_INSERT_LIBRARIES=\"\"", "NOTPROTON_ATHENA_ENGINE=1"]
            )
        )
    }

    func testMixedCaseNotProtonEnvPassThroughIsPreWineAndUserTunable() throws {
        let manifest = GameManifest(
            id: "msfs-jsc-test",
            title: "MSFS JSC Test",
            steamAppId: Self.demoAppId,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "D3DMetal 4",
            summary: "test",
            strategy: .runnerStack,
            defaultEnv: [
                "WINEMSYNC": "1",
                "NOTPROTON_ENV_WINEDEBUG": "-all",
                "NOTPROTON_ENV_JSC_useJIT": "false",
                "NOTPROTON_ATHENA_2537590": "1",
            ]
        )
        XCTAssertTrue(SteamConfigManager.isPreWineKey("NOTPROTON_ENV_JSC_useJIT"))
        let minimalLine = SteamConfigManager.minimalLaunchOptions(for: manifest, useAthenaHook: true)
        XCTAssertEqual(
            minimalLine,
            "WINEMSYNC=1 NOTPROTON_ENV_WINEDEBUG=-all NOTPROTON_ENV_JSC_useJIT=false %command%"
        )

        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })
        // User explicitly opting back into JIT satisfies the tunable token without being overwritten.
        let customLine = "WINEMSYNC=1 NOTPROTON_ENV_WINEDEBUG=-all NOTPROTON_ENV_JSC_useJIT=true %command%"
        try writeLocalConfig([Self.demoAppId: customLine])
        XCTAssertEqual(
            mgr.launchOptionsReport(for: manifest, useAthenaHook: true).status,
            .configured(current: customLine, recommended: minimalLine)
        )

        // When missing, only the missing token is reported and inserted before %command%.
        let oldLine = "WINEMSYNC=1 NOTPROTON_ENV_WINEDEBUG=-all %command%"
        try writeLocalConfig([Self.demoAppId: oldLine])
        guard case .missingTokens(_, _, let missing) = mgr.launchOptionsReport(for: manifest, useAthenaHook: true).status else {
            return XCTFail("Expected NOTPROTON_ENV_JSC_useJIT=false to be reported as missing")
        }
        XCTAssertEqual(missing, ["NOTPROTON_ENV_JSC_useJIT=false"])
    }

    func testLaunchOptionsReportForGamesThatNeedNoTokensOrHaveNoSteamEntry() throws {
        try writeLocalConfig([Self.demoAppId: "NOTPROTON_ATHENA_ENGINE=1 %command%"])
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })

        // No Steam AppID: nothing to configure, and nothing is read.
        XCTAssertEqual(
            mgr.launchOptionsReport(for: aot3Manifest(appId: nil), useAthenaHook: true),
            LaunchOptionsReport(status: .notRequired, activatesRuntimeHook: false)
        )

        // No pre-Wine tokens in the manifest: not required, but the hook activation is still reported.
        let plainManifest = GameManifest(
            id: "plain",
            title: "Plain",
            steamAppId: Self.demoAppId,
            executable: "Plain.exe",
            supportTier: .testing,
            graphicsBackend: "D3DMetal 4",
            summary: "test",
            strategy: .declarative
        )
        XCTAssertEqual(
            mgr.launchOptionsReport(for: plainManifest, useAthenaHook: true),
            LaunchOptionsReport(status: .notRequired, activatesRuntimeHook: true)
        )
        XCTAssertEqual(try mgr.applyMinimalLaunchOptions("%command%", for: Self.demoAppId), "%command%")

        // An app Steam has no block for is reported as missing everything.
        let unknownAppId: UInt32 = 999
        XCTAssertEqual(
            mgr.launchOptionsReport(for: aot3Manifest(appId: unknownAppId), useAthenaHook: true).status,
            .missingTokens(
                current: nil,
                recommended: Self.minimalDemoLine,
                missing: ["STEAM_DYLD_INSERT_LIBRARIES=\"\"", "WINEMSYNC=1", "NOTPROTON_ATHENA_ENGINE=1"]
            )
        )
    }

    // MARK: - Games Steam has no entry for yet

    func testApplyMinimalLaunchOptionsCreatesTheEntryForAGameSteamHasNotRecorded() throws {
        let otherAppId: UInt32 = 730
        try writeLocalConfig([otherAppId: "-novid %command%"])
        let before = try String(contentsOf: localConfigURL, encoding: .utf8)
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })

        XCTAssertEqual(try applyMinimalDemoLine(with: mgr), Self.minimalDemoLine)

        // The new block is the last entry of `apps`, indented the way Steam writes it, and nothing
        // else in the file moved.
        let after = try String(contentsOf: localConfigURL, encoding: .utf8)
        let escapedLine = Self.minimalDemoLine.replacingOccurrences(of: "\"", with: "\\\"")
        let block = "\t\t\t\t\t\"\(Self.demoAppId)\"\n\t\t\t\t\t{\n\t\t\t\t\t\t\"LaunchOptions\"\t\t\"\(escapedLine)\"\n\t\t\t\t\t}\n"
        XCTAssertEqual(after.replacingOccurrences(of: block, with: ""), before)
        XCTAssertTrue(after.contains(block + "\t\t\t\t}\n"), after)
        XCTAssertEqual(
            try String(contentsOf: URL(fileURLWithPath: localConfigURL.path + ".athena-backup"), encoding: .utf8),
            before
        )

        // Steam's own entries are untouched and the new one reads back as configured.
        XCTAssertEqual(mgr.inspectLaunchOptions(for: otherAppId)?.rawLaunchOptions, "-novid %command%")
        XCTAssertEqual(
            mgr.launchOptionsReport(for: aot3Manifest(), useAthenaHook: true),
            LaunchOptionsReport(
                status: .configured(current: Self.minimalDemoLine, recommended: Self.minimalDemoLine),
                activatesRuntimeHook: true
            )
        )

        // Applying again finds the entry and changes nothing.
        XCTAssertEqual(try applyMinimalDemoLine(with: mgr), Self.minimalDemoLine)
        XCTAssertEqual(try String(contentsOf: localConfigURL, encoding: .utf8), after)
    }

    func testCreatingAnEntryRefusesWhileSteamRunsAndWhenNoAccountHasAnAppsSection() throws {
        try writeLocalConfig([730: ""])
        let before = try String(contentsOf: localConfigURL, encoding: .utf8)
        let running = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { true })
        XCTAssertThrowsError(try applyMinimalDemoLine(with: running)) { err in
            XCTAssertEqual(err as? SteamConfigError, .steamIsRunning)
        }
        XCTAssertEqual(try String(contentsOf: localConfigURL, encoding: .utf8), before)

        // A file whose only "apps" block is not Software/Valve/Steam/apps is never written to.
        let stray = "\"UserLocalConfigStore\"\n{\n\t\"friends\"\n\t{\n\t\t\"apps\"\n\t\t{\n\t\t}\n\t}\n}\n"
        try stray.write(to: localConfigURL, atomically: true, encoding: .utf8)
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })
        XCTAssertThrowsError(try applyMinimalDemoLine(with: mgr)) { err in
            XCTAssertEqual(err as? SteamConfigError, .steamAccountNotFound)
        }
        XCTAssertEqual(try String(contentsOf: localConfigURL, encoding: .utf8), stray)
    }

    func testCreatingAnEntryPicksTheAccountSteamUsedLastWhenThereAreSeveral() throws {
        // Two accounts, neither with the game. 76561197960265728 + 1328709 is the first one's SteamID64.
        try writeLocalConfig([730: ""])
        let secondURL = steamRoot.appendingPathComponent("userdata/42/config/localconfig.vdf")
        try FileManager.default.createDirectory(at: secondURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: localConfigURL, to: secondURL)
        let untouched = try String(contentsOf: secondURL, encoding: .utf8)
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })

        // Steam does not say who signed in last: refuse rather than guess.
        XCTAssertThrowsError(try applyMinimalDemoLine(with: mgr)) { err in
            XCTAssertEqual(err as? SteamConfigError, .steamAccountAmbiguous)
        }
        XCTAssertEqual(try String(contentsOf: localConfigURL, encoding: .utf8), untouched)

        let loginUsers = """
        "users"
        {
        \t"76561197960265770"
        \t{
        \t\t"AccountName"\t\t"second"
        \t\t"MostRecent"\t\t"0"
        \t}
        \t"76561197961594437"
        \t{
        \t\t"AccountName"\t\t"first"
        \t\t"MostRecent"\t\t"1"
        \t}
        }
        """
        try loginUsers.write(
            to: steamRoot.appendingPathComponent("config/loginusers.vdf"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(try applyMinimalDemoLine(with: mgr), Self.minimalDemoLine)
        XCTAssertTrue(try String(contentsOf: localConfigURL, encoding: .utf8).contains("\"\(Self.demoAppId)\""))
        XCTAssertEqual(try String(contentsOf: secondURL, encoding: .utf8), untouched)
    }

    // MARK: - The legacy MacGameFix token

    func testTheLegacyTokenOnlyCountsWhereTheLegacyHookIsInstalled() throws {
        // NotProton switches a plugin on by the variable named after its own section, so without
        // MacGameFix's engine installed NOTPROTON_MGF_ENGINE=1 loads nothing.
        let legacyLine = "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_MGF_ENGINE=1 %command%"
        try writeLocalConfig([Self.demoAppId: legacyLine])
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })

        XCTAssertEqual(
            mgr.launchOptionsReport(for: aot3Manifest(), useAthenaHook: true, legacyHookInstalled: true),
            LaunchOptionsReport(
                status: .configured(current: legacyLine, recommended: Self.minimalDemoLine),
                activatesRuntimeHook: true
            )
        )
        XCTAssertEqual(
            mgr.launchOptionsReport(for: aot3Manifest(), useAthenaHook: true, legacyHookInstalled: false),
            LaunchOptionsReport(
                status: .missingTokens(
                    current: legacyLine,
                    recommended: Self.minimalDemoLine,
                    missing: ["NOTPROTON_ATHENA_ENGINE=1"]
                ),
                activatesRuntimeHook: false
            )
        )

        // Athena's token is added and the user's line is otherwise kept.
        XCTAssertEqual(
            try mgr.applyMinimalLaunchOptions(Self.minimalDemoLine, for: Self.demoAppId, legacyHookInstalled: false),
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_MGF_ENGINE=1 NOTPROTON_ATHENA_ENGINE=1 %command%"
        )
        XCTAssertTrue(
            mgr.launchOptionsReport(for: aot3Manifest(), useAthenaHook: true, legacyHookInstalled: false)
                .activatesRuntimeHook
        )
    }

    func testCompatToolCommaSeparatedAlternativesAndPreferenceOrder() throws {
        XCTAssertTrue(SteamConfigManager.matchesPattern("notproton-fex-41428", pattern: "notproton-fex-41428,notproton-fex-41303"))
        XCTAssertTrue(SteamConfigManager.matchesPattern("notproton-fex-41303", pattern: "notproton-fex-41428,notproton-fex-41303"))
        XCTAssertFalse(SteamConfigManager.matchesPattern("notproton-fex-49999", pattern: "notproton-fex-41428,notproton-fex-41303"))

        let compatDir = steamRoot.appendingPathComponent("compatibilitytools.d", isDirectory: true)
        try FileManager.default.createDirectory(at: compatDir.appendingPathComponent("notproton-fex-41303"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: compatDir.appendingPathComponent("notproton-fex-41428"), withIntermediateDirectories: true)

        let rec = CompatToolRecommendation(
            pattern: "notproton-fex-41428,notproton-fex-41303",
            label: "NotProton 41428 or 41303",
            reason: "FEX required"
        )
        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })
        // Prefers the first matching alternative (41428) even though 41303 sorts alphabetically before 41428.
        XCTAssertEqual(mgr.resolveRecommendedTool(for: rec), "notproton-fex-41428")

        // Falls back to 41303 when 41428 is not installed.
        try FileManager.default.removeItem(at: compatDir.appendingPathComponent("notproton-fex-41428"))
        XCTAssertEqual(mgr.resolveRecommendedTool(for: rec), "notproton-fex-41303")
    }

    func testMultiAccountLocalConfigPrefersMostRecentAccount() throws {
        // Account 1111111 sorts alphabetically before 2222222, but 2222222 is MostRecent in loginusers.vdf.
        let olderVDF = steamRoot.appendingPathComponent("userdata/1111111/config/localconfig.vdf")
        let recentVDF = steamRoot.appendingPathComponent("userdata/2222222/config/localconfig.vdf")
        try FileManager.default.createDirectory(at: olderVDF.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: recentVDF.deletingLastPathComponent(), withIntermediateDirectories: true)

        func makeVDF(launchOptions: String) -> String {
            """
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
            \t\t\t\t\t"\(Self.demoAppId)"
            \t\t\t\t\t{
            \t\t\t\t\t\t"LaunchOptions"\t\t"\(launchOptions)"
            \t\t\t\t\t}
            \t\t\t\t}
            \t\t\t}
            \t\t}
            \t}
            }
            """
        }
        try makeVDF(launchOptions: "WINEMSYNC=1 NOTPROTON_ATHENA_ENGINE=1 %command%").write(to: olderVDF, atomically: true, encoding: .utf8)
        try makeVDF(launchOptions: "").write(to: recentVDF, atomically: true, encoding: .utf8)

        // SteamID64 = 76561197960265728 + accountId (low 32 bits == 2222222)
        let recentSteamId64: UInt64 = 76561197960265728 + 2222222
        let loginUsers = """
        "users"
        {
        \t"76561197961376839"
        \t{
        \t\t"MostRecent"\t\t"0"
        \t}
        \t"\(recentSteamId64)"
        \t{
        \t\t"MostRecent"\t\t"1"
        \t}
        }
        """
        let loginUsersURL = steamRoot.appendingPathComponent("config/loginusers.vdf")
        try FileManager.default.createDirectory(at: loginUsersURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try loginUsers.write(to: loginUsersURL, atomically: true, encoding: .utf8)

        let mgr = SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false })
        let report = mgr.launchOptionsReport(for: aot3Manifest(), useAthenaHook: true, legacyHookInstalled: false)
        guard case .missingTokens = report.status else {
            return XCTFail("Expected missingTokens on most-recent account 2222222, got \(report.status)")
        }

        _ = try mgr.applyMinimalLaunchOptions(Self.minimalDemoLine, for: Self.demoAppId, legacyHookInstalled: false)
        let updatedRecent = try String(contentsOf: recentVDF, encoding: .utf8)
        XCTAssertTrue(updatedRecent.contains("NOTPROTON_ATHENA_ENGINE=1"), updatedRecent)
    }
}
