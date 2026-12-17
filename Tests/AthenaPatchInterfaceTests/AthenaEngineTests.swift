// AthenaPatchInterfaceTests -- End-to-end tests for AthenaEngine facade (library discovery, Show Unowned, profiles, apply/restore).
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

private struct StubDiscovery: GameDiscovering {
    let installed: [InstalledGame]
    func scanInstalledGames() throws -> [InstalledGame] { installed }
}

final class AthenaEngineTests: XCTestCase {
    private var tmpDir: URL!
    private var runtimeDir: URL!
    private var profilesDir: URL!
    private var fh6Dir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-engine-tests-\(UUID().uuidString)", isDirectory: true)
        runtimeDir = tmpDir.appendingPathComponent("runtime", isDirectory: true)
        profilesDir = tmpDir.appendingPathComponent("profiles", isDirectory: true)
        fh6Dir = tmpDir.appendingPathComponent("ForzaHorizon6", isDirectory: true)
        try FileManager.default.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fh6Dir, withIntermediateDirectories: true)
        try Data("FAKE-FH6-PROXY".utf8).write(to: runtimeDir.appendingPathComponent("d3d12-fh6.dll"))
        try Data("FAKE-FH6-PLUGIN".utf8).write(to: runtimeDir.appendingPathComponent("athena-fh6-plugin.dll"))
        try Data("FAKE-PIPELINE-CACHE".utf8).write(to: runtimeDir.appendingPathComponent("athena-pipeline-cache.dylib"))
        try Data("FAKE-FH5-PROXY".utf8).write(to: runtimeDir.appendingPathComponent("d3d12-fh5.dll"))
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testLoadLibraryShowUnownedAndApplyRecommendedEndToEnd() async throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalog = try GameCatalog.load(from: repoRoot.appendingPathComponent("games"))

        let fakeHome = tmpDir.appendingPathComponent("home-e2e", isDirectory: true)
        let npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let pluginsDir = npDir.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try Data("host".utf8).write(to: npDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.3.1\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))

        // Drop a legacy game-folder d3d12.dll to verify upgrading to the NotProton plugin cleans it up.
        let legacyProxyURL = fh6Dir.appendingPathComponent("d3d12.dll")
        // The cleanup only takes a file that carries the marker the manifest names for the old proxy.
        let legacyMarker = try XCTUnwrap(
            catalog.manifests.first { $0.id == "forza-horizon-6" }?.notProtonPlugin?.cleanupGameFiles?.first?.marker
        )
        try Data("LEGACY-GAME-FOLDER-PROXY \(legacyMarker)".utf8).write(to: legacyProxyURL)

        // User owns FH6 only; FH5 is unowned.
        let discovery = StubDiscovery(installed: [
            InstalledGame(steamAppId: 2483190, name: "Forza Horizon 6", installDirectory: fh6Dir),
        ])
        let profileStore = ProfileStore(profilesDirectory: profilesDir)
        let coordinator = InstallCoordinator(strategies: [
            .declarative: DeclarativeManifestStrategy(runtimeDirectory: runtimeDir),
            .notProtonPlugin: NotProtonPluginStrategy(home: fakeHome, runtimeDirectory: runtimeDir),
        ])
        let m5Hardware = HardwareProfile(
            chipBrand: "Apple M5 Pro",
            chipFamily: .m5,
            macOSMajor: 27,
            macOSMinor: 3,
            logicalCores: 18,
            memoryGB: 48
        )
        let engine = AthenaEngine(
            catalog: catalog,
            discovery: discovery,
            profileStore: profileStore,
            coordinator: coordinator,
            hardware: m5Hardware
        )

        // 1. Default view (owned only) returns only FH6
        let ownedOnly = try await engine.loadLibrary(includeUnowned: false)
        XCTAssertEqual(ownedOnly.map(\.id), ["forza-horizon-6"])
        XCTAssertEqual(ownedOnly[0].fixStatus, .notInstalled)

        // 2. "Show unowned" view includes FH5 with .unowned status + Steam Store link
        let allEntries = try await engine.loadLibrary(includeUnowned: true)
        XCTAssertGreaterThanOrEqual(allEntries.count, 2)
        let fh5Entry = try XCTUnwrap(allEntries.first { $0.id == "forza-horizon-5" })
        XCTAssertFalse(fh5Entry.isOwnedAndInstalled)
        XCTAssertEqual(fh5Entry.fixStatus, .unowned)
        XCTAssertEqual(fh5Entry.manifest.steamClientStoreURL?.absoluteString, "steam://store/1551360")

        // 3. One-click Apply Recommended installs NotProton plugin DLL + .conf, cleans up legacy d3d12.dll,
        //    and writes profiles/2483190.env
        let fh6Entry = try XCTUnwrap(allEntries.first { $0.id == "forza-horizon-6" })
        let applyRes = try await engine.applyRecommended(for: fh6Entry)
        XCTAssertTrue(applyRes.succeeded, applyRes.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyProxyURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pluginsDir.appendingPathComponent("athena-2483190.conf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pluginsDir.appendingPathComponent("athena-fh6-plugin.dll").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pluginsDir.appendingPathComponent("athena-pipeline-cache.conf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pluginsDir.appendingPathComponent("athena-pipeline-cache.dylib").path))

        let savedProfile = try XCTUnwrap(profileStore.loadProfile(for: 2483190))
        XCTAssertEqual(savedProfile.values["HB_TSSHIM_NARROW_SPARSE"], "4")
        XCTAssertEqual(savedProfile.values["D3DM_DEVICE_DESCRIPTION"], "NVIDIA GeForce RTX 4070")
        XCTAssertEqual(savedProfile.values["STEAM_DYLD_INSERT_LIBRARIES"], "")

        // 4. Immediately after apply, PatchHealthState must be .upToDate and hasCustomProfileOverrides must be false
        let afterApply = try await engine.loadLibrary(includeUnowned: false)
        XCTAssertEqual(afterApply[0].patchState, .upToDate)
        XCTAssertFalse(afterApply[0].hasCustomProfileOverrides)

        // 5. Modifying a recommended key causes .profileDrifted + hasCustomProfileOverrides == true;
        //    re-applying (e.g., payload update) preserves custom keys & merges missing defaults,
        //    while resetProfileToDefaults restores exact standard defaults.
        _ = try engine.setProfileValue("0", forKey: "MTL_HUD_ENABLED", appId: 2483190)
        _ = try engine.setProfileValue("1", forKey: "MGF_FH6_STALL_LOG", appId: 2483190)
        let drifted = try await engine.loadLibrary(includeUnowned: false)
        XCTAssertEqual(drifted[0].patchState, .profileDrifted(changedKeys: ["MTL_HUD_ENABLED"]))
        XCTAssertTrue(drifted[0].hasCustomProfileOverrides)
        XCTAssertEqual(try profileStore.loadProfile(for: 2483190)?.values["MTL_HUD_ENABLED"], "0")

        // Payload update preserves both modified standard key AND extra custom key
        let updateRes = try await engine.applyRecommended(for: drifted[0])
        XCTAssertTrue(updateRes.succeeded, updateRes.message)
        let afterUpdateProfile = try XCTUnwrap(profileStore.loadProfile(for: 2483190))
        XCTAssertEqual(afterUpdateProfile.values["MTL_HUD_ENABLED"], "0")
        XCTAssertEqual(afterUpdateProfile.values["MGF_FH6_STALL_LOG"], "1")

        // Explicit reset restores exact standard defaults and hides the reset button
        _ = try engine.resetProfileToDefaults(for: drifted[0])
        let afterReset = try await engine.loadLibrary(includeUnowned: false)
        XCTAssertEqual(afterReset[0].patchState, .upToDate)
        XCTAssertFalse(afterReset[0].hasCustomProfileOverrides)
        XCTAssertNil(afterReset[0].activeProfile?.values["MGF_FH6_STALL_LOG"])
        XCTAssertEqual(afterReset[0].activeProfile?.values["MTL_HUD_ENABLED"], "1")

        // 6. Contextual crash diagnoser resolves ForzaTech for FH6
        XCTAssertEqual(fh6Entry.manifest.crashEngine, "ForzaTech")
        XCTAssertNotNil(engine.diagnostics.diagnoser(forEngine: "ForzaTech"))

        // 7. Payload readiness reflects live deployment in NotProton's plugins folder (deployed while patched)
        let deployedReadiness = engine.payloadReadiness(
            for: fh6Entry.manifest,
            installation: fh6Entry.installation,
            runtimeDirectory: runtimeDir,
            notProtonPluginsDirectory: pluginsDir
        )
        XCTAssertEqual(deployedReadiness.count, 2)
        XCTAssertTrue(deployedReadiness.allSatisfy(\.isAvailable))
        for item in deployedReadiness {
            if case .deployed(let prefix, let hasBackup) = item.deploymentState {
                XCTAssertEqual(prefix.count, 8)
                XCTAssertTrue(hasBackup)
            } else {
                XCTFail("Expected .deployed state after apply for \(item.payload.source), got \(item.deploymentState)")
            }
        }

        // 8. revertManagedPatches cleanly restores FH6, deletes its profile, and flips payload state to .notDeployed
        let revertRes = try await engine.revertManagedPatches()
        XCTAssertTrue(revertRes.succeeded, revertRes.message)
        XCTAssertNil(try profileStore.loadProfile(for: 2483190))
        let afterRestore = try await engine.loadLibrary(includeUnowned: false)
        XCTAssertEqual(afterRestore[0].fixStatus, .notInstalled)
        XCTAssertEqual(afterRestore[0].patchState, .notPatched)

        let stockReadiness = engine.payloadReadiness(
            for: fh6Entry.manifest,
            installation: fh6Entry.installation,
            runtimeDirectory: runtimeDir,
            notProtonPluginsDirectory: pluginsDir
        )
        XCTAssertEqual(stockReadiness[0].deploymentState, .notDeployed)
        XCTAssertTrue(stockReadiness[0].isAvailable)
    }

    private func builtInEnvGame() -> GameManifest {
        GameManifest(
            id: "built-in-env-game",
            title: "Built-in Env Game",
            steamAppId: 4242,
            executable: "Game.exe",
            supportTier: .playable,
            graphicsBackend: "test",
            summary: "A game whose patched file carries some settings as its own defaults.",
            strategy: .declarative,
            payloads: [FilePayload(source: "d3d12-fh6.dll", destination: "d3d12.dll")],
            defaultEnv: ["STILL_NEEDED": "1"],
            builtInEnv: ["NOW_BUILT_IN": "1", "ALSO_BUILT_IN": "fast", "NEVER_SAVED": "1"]
        )
    }

    private func engine(for game: GameManifest, profileStore: ProfileStore) -> AthenaEngine {
        AthenaEngine(
            catalog: GameCatalog(manifests: [game]),
            discovery: StubDiscovery(installed: [
                InstalledGame(steamAppId: 4242, name: game.title, installDirectory: fh6Dir),
            ]),
            profileStore: profileStore,
            coordinator: InstallCoordinator(strategies: [
                .declarative: DeclarativeManifestStrategy(runtimeDirectory: runtimeDir),
            ])
        )
    }

    func testApplyRecommendedPrunesSavedSettingsThatAreNowBuiltIntoThePatchedFiles() async throws {
        let game = builtInEnvGame()
        try game.validate()
        let profileStore = ProfileStore(profilesDirectory: profilesDir)
        // A profile saved by an earlier version, when these were still exported: one at the value the
        // binaries now default to, one the user changed, and one setting of the user's own.
        try profileStore.saveProfile(
            GameProfile(appId: 4242, values: [
                "STILL_NEEDED": "1",
                "NOW_BUILT_IN": "1",
                "ALSO_BUILT_IN": "slow",
                "USER_EXTRA": "yes",
            ]),
            headerComment: nil
        )
        let engine = engine(for: game, profileStore: profileStore)
        let entries = try await engine.loadLibrary(includeUnowned: false)

        let result = try await engine.applyRecommended(for: entries[0])
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertTrue(result.message.contains("removed 1 setting(s) that are now built into the patched files"), result.message)
        XCTAssertFalse(result.message.contains("new default"), result.message)
        XCTAssertEqual(try profileStore.loadProfile(for: 4242)?.values, [
            "STILL_NEEDED": "1",
            "ALSO_BUILT_IN": "slow",
            "USER_EXTRA": "yes",
        ])

        // Nothing left to prune: a second apply leaves the profile as it is.
        let reloaded = try await engine.loadLibrary(includeUnowned: false)
        let again = try await engine.applyRecommended(for: reloaded[0])
        XCTAssertTrue(again.succeeded, again.message)
        XCTAssertTrue(again.message.contains("Preserved existing .env profile."), again.message)

        // A fresh profile never has the built-in settings.
        XCTAssertEqual(try engine.resetProfileToDefaults(for: entries[0])?.values, ["STILL_NEEDED": "1"])
    }

    func testAFailedInstallKeepsSavedSettingsThatTheOldFilesStillNeed() async throws {
        let game = builtInEnvGame()
        let profileStore = ProfileStore(profilesDirectory: profilesDir)
        let saved = ["STILL_NEEDED": "1", "NOW_BUILT_IN": "1"]
        try profileStore.saveProfile(GameProfile(appId: 4242, values: saved), headerComment: nil)
        let engine = engine(for: game, profileStore: profileStore)
        let entries = try await engine.loadLibrary(includeUnowned: false)

        // The new binaries cannot be installed, so the old ones (which do not default it on) stay.
        try FileManager.default.removeItem(at: runtimeDir.appendingPathComponent("d3d12-fh6.dll"))
        let result = try await engine.applyRecommended(for: entries[0])
        XCTAssertFalse(result.succeeded, result.message)
        XCTAssertEqual(try profileStore.loadProfile(for: 4242)?.values, saved)
    }

    func testAManifestCannotListASettingAsBothDefaultAndBuiltIn() {
        let game = GameManifest(
            id: "contradiction",
            title: "Contradiction",
            steamAppId: 4243,
            executable: "Game.exe",
            supportTier: .playable,
            graphicsBackend: "test",
            summary: "Lists one setting twice.",
            strategy: .declarative,
            payloads: [FilePayload(source: "a.dll", destination: "a.dll")],
            defaultEnv: ["TWICE": "1"],
            builtInEnv: ["TWICE": "1"]
        )
        XCTAssertThrowsError(try game.validate()) { error in
            XCTAssertEqual(
                (error as? ManifestValidationError)?.issues,
                ["'TWICE' is in both defaultEnv and builtInEnv"]
            )
        }
    }

    func testPayloadDeploymentStateDetectsBackupsOutdatedAndMissingSource() async throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalog = try GameCatalog.load(from: repoRoot.appendingPathComponent("games"))
        let fh5Manifest = try XCTUnwrap(catalog.manifests.first { $0.id == "forza-horizon-5" })
        let fh5Dir = tmpDir.appendingPathComponent("ForzaHorizon5", isDirectory: true)
        try FileManager.default.createDirectory(at: fh5Dir, withIntermediateDirectories: true)
        let installation = InstalledGame(steamAppId: 1551360, name: "Forza Horizon 5", installDirectory: fh5Dir)

        let engine = AthenaEngine(
            catalog: catalog,
            discovery: StubDiscovery(installed: [installation]),
            profileStore: ProfileStore(profilesDirectory: profilesDir),
            coordinator: InstallCoordinator(strategies: [
                .declarative: DeclarativeManifestStrategy(runtimeDirectory: runtimeDir),
            ])
        )

        // Pre-existing older drop-in proxy at destination before patching -> .outdated(..., hasBackup: false)
        let dstURL = fh5Dir.appendingPathComponent("d3d12.dll")
        try Data("OLD-FH5-PROXY-V1".utf8).write(to: dstURL)
        let beforePatch = engine.payloadReadiness(for: fh5Manifest, installation: installation, runtimeDirectory: runtimeDir)
        if case .outdated(_, _, let hasBackup) = beforePatch[0].deploymentState {
            XCTAssertFalse(hasBackup)
        } else {
            XCTFail("Expected .outdated(hasBackup: false) for older drop-in proxy, got \(beforePatch[0].deploymentState)")
        }

        // Apply patch -> updates drop-in cleanly WITHOUT creating a bogus .athena-original of the old proxy
        let entries = try await engine.loadLibrary(includeUnowned: false)
        if case .updateAvailable = entries[0].patchState {
            // Expected: rebuilding a drop-in proxy triggers Update Available!
        } else {
            XCTFail("Expected .updateAvailable for older drop-in proxy, got \(entries[0].patchState)")
        }
        let applyRes = try await engine.applyRecommended(for: entries[0])
        XCTAssertTrue(applyRes.succeeded, applyRes.message)
        let afterPatch = engine.payloadReadiness(for: fh5Manifest, installation: installation, runtimeDirectory: runtimeDir)
        if case .deployed(_, let hasBackup) = afterPatch[0].deploymentState {
            XCTAssertFalse(hasBackup)
        } else {
            XCTFail("Expected .deployed(hasBackup: false) for drop-in proxy, got \(afterPatch[0].deploymentState)")
        }

        // Rebuild payload source with new bytes -> .outdated(..., hasBackup: false) and .updateAvailable
        try Data("NEW-FH5-PROXY-V2".utf8).write(to: runtimeDir.appendingPathComponent("d3d12-fh5.dll"))
        let afterRebuild = engine.payloadReadiness(for: fh5Manifest, installation: installation, runtimeDirectory: runtimeDir)
        if case .outdated(let installed, let available, let hasBackup) = afterRebuild[0].deploymentState {
            XCTAssertNotEqual(installed, available)
            XCTAssertFalse(hasBackup)
        } else {
            XCTFail("Expected .outdated after source rebuild, got \(afterRebuild[0].deploymentState)")
        }

        // Missing source binary -> .sourceMissing
        try FileManager.default.removeItem(at: runtimeDir.appendingPathComponent("d3d12-fh5.dll"))
        let missingSource = engine.payloadReadiness(for: fh5Manifest, installation: installation, runtimeDirectory: runtimeDir)
        XCTAssertEqual(missingSource[0].deploymentState, .sourceMissing)
        XCTAssertFalse(missingSource[0].isAvailable)
    }

    func testSystemReadinessCheckerDetectsRunnersAndHookVersionDrift() throws {
        let fakeHome = tmpDir.appendingPathComponent("fake-home", isDirectory: true)
        let npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let pluginsDir = npDir.appendingPathComponent("plugins", isDirectory: true)
        let runnerDir = npDir.appendingPathComponent("runners/crossover-27.0.0.41303-fex/CrossOver", isDirectory: true)
        let profiles = fakeHome.appendingPathComponent("Library/Application Support/AthenaPatch/profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: runnerDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)

        try Data("host".utf8).write(to: npDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.4.2\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        try Data("conf".utf8).write(to: pluginsDir.appendingPathComponent("mgf-shared.conf"))
        try Data("OLD-HOOK".utf8).write(to: pluginsDir.appendingPathComponent("mgf-engine.dylib"))
        try Data("NEW-HOOK".utf8).write(to: runtimeDir.appendingPathComponent("mgf-engine.dylib"))

        let checker = SystemReadinessChecker(home: fakeHome, runtimeBuildDirectory: runtimeDir)
        let checks = checker.runChecks()
        let hookCheck = try XCTUnwrap(checks.first { $0.id == "engine-hook" })
        XCTAssertEqual(hookCheck.severity, .warning)
        XCTAssertEqual(hookCheck.versionSummary, "Update available")

        let runnerCheck = try XCTUnwrap(checks.first { $0.id == "crossover" })
        XCTAssertEqual(runnerCheck.severity, .ok)
        XCTAssertTrue(runnerCheck.detail.contains("crossover-27.0.0.41303-fex"))

        // Thermal state was removed from Host System Readiness (non-actionable when idle).
        XCTAssertNil(checks.first { $0.id == "thermal" })
        XCTAssertNotNil(checks.first { $0.id == "app-installation" })
    }
}
