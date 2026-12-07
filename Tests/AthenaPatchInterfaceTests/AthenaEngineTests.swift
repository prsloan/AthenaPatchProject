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

        // User owns FH6 only; FH5 is unowned.
        let discovery = StubDiscovery(installed: [
            InstalledGame(steamAppId: 2483190, name: "Forza Horizon 6", installDirectory: fh6Dir),
        ])
        let profileStore = ProfileStore(profilesDirectory: profilesDir)
        let coordinator = InstallCoordinator(strategies: [
            .declarative: DeclarativeManifestStrategy(runtimeDirectory: runtimeDir),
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

        // 3. One-click Apply Recommended installs DLL + writes profiles/2483190.env
        let fh6Entry = try XCTUnwrap(allEntries.first { $0.id == "forza-horizon-6" })
        let applyRes = try await engine.applyRecommended(for: fh6Entry)
        XCTAssertTrue(applyRes.succeeded, applyRes.message)

        let savedProfile = try XCTUnwrap(profileStore.loadProfile(for: 2483190))
        XCTAssertEqual(savedProfile.values["HB_TSSHIM_NARROW_SPARSE"], "4")
        XCTAssertEqual(savedProfile.values["D3DM_DEVICE_DESCRIPTION"], "NVIDIA GeForce RTX 4070")
        XCTAssertEqual(savedProfile.values["STEAM_DYLD_INSERT_LIBRARIES"], "")

        // 4. Live profile toggle updates .env without touching Steam
        let updated = try engine.setProfileValue("1", forKey: "MTL_HUD_ENABLED", appId: 2483190)
        XCTAssertEqual(updated.values["MTL_HUD_ENABLED"], "1")
        XCTAssertEqual(try profileStore.loadProfile(for: 2483190)?.values["MTL_HUD_ENABLED"], "1")

        // 5. Restore with deleteProfile=true cleans up both game DLL and .env file
        let reloaded = try await engine.loadLibrary(includeUnowned: false)
        XCTAssertEqual(reloaded[0].fixStatus, .installed)
        let restoreRes = try await engine.restore(for: reloaded[0], deleteProfile: true)
        XCTAssertTrue(restoreRes.succeeded, restoreRes.message)
        XCTAssertNil(try profileStore.loadProfile(for: 2483190))
        let afterRestore = try await engine.loadLibrary(includeUnowned: false)
        XCTAssertEqual(afterRestore[0].fixStatus, .notInstalled)
    }
}
