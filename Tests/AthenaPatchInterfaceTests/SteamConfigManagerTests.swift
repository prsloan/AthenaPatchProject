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

        // An app Steam has no block for cannot be configured.
        let unknownAppId: UInt32 = 999
        XCTAssertThrowsError(try mgr.applyMinimalLaunchOptions(Self.minimalDemoLine, for: unknownAppId)) { err in
            XCTAssertEqual(err as? SteamConfigError, .appEntryNotFound(unknownAppId))
        }
        XCTAssertEqual(
            mgr.launchOptionsReport(for: aot3Manifest(appId: unknownAppId), useAthenaHook: true).status,
            .missingTokens(
                current: nil,
                recommended: Self.minimalDemoLine,
                missing: ["STEAM_DYLD_INSERT_LIBRARIES=\"\"", "WINEMSYNC=1", "NOTPROTON_ATHENA_ENGINE=1"]
            )
        )
    }
}
