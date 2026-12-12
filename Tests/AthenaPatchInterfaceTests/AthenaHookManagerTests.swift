// AthenaPatchInterfaceTests -- Unit tests for AthenaHookManager (athena-engine.dylib + athena.conf lifecycle & coexistence).
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class AthenaHookManagerTests: XCTestCase {
    private var tmpDir: URL!
    private var fakeHome: URL!
    private var runtimeDir: URL!
    private var pluginsDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-hook-tests-\(UUID().uuidString)", isDirectory: true)
        fakeHome = tmpDir.appendingPathComponent("home", isDirectory: true)
        runtimeDir = tmpDir.appendingPathComponent("runtime", isDirectory: true)
        let npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        pluginsDir = npDir.appendingPathComponent("plugins", isDirectory: true)

        try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
        try Data("host".utf8).write(to: npDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.3.0\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testIsInstalledIsTrueWheneverTheHookIsInThePluginsFolder() {
        XCTAssertTrue(AthenaHookStatus.upToDate(sha256Prefix: "abcd1234").isInstalled)
        XCTAssertTrue(
            AthenaHookStatus.updateAvailable(installedPrefix: "abcd1234", availablePrefix: "ef567890", confNeedsUpdate: false)
                .isInstalled
        )
        XCTAssertFalse(AthenaHookStatus.notProtonMissing.isInstalled)
        XCTAssertFalse(AthenaHookStatus.notProtonOutdated(installedVersion: "1.2.9", hookInstalled: false).isInstalled)
        XCTAssertTrue(AthenaHookStatus.notProtonOutdated(installedVersion: "1.2.9", hookInstalled: true).isInstalled)
        XCTAssertFalse(AthenaHookStatus.sourceMissing(expectedPath: "/missing").isInstalled)
        XCTAssertFalse(AthenaHookStatus.notInstalled(legacyMGFActive: true).isInstalled)
    }

    private var npDir: URL {
        fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
    }

    func testRejectsNotProtonBelow130ForStatusAndInstall() throws {
        try Data("1.2.9\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        try Data("ATHENA-HOOK-V1".utf8).write(to: runtimeDir.appendingPathComponent("athena-engine.dylib"))

        let mgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)
        XCTAssertEqual(mgr.status(), .notProtonOutdated(installedVersion: "1.2.9", hookInstalled: false))

        let res = try mgr.installOrUpdate()
        XCTAssertFalse(res.succeeded)
        XCTAssertTrue(res.message.contains("Update NotProton to 1.3.0+"), res.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mgr.installedDylibURL.path))
    }

    /// The activation token frontends show and write follows `isInstalled`, so an outdated NotProton
    /// must not hide a hook that is in place and loadable.
    func testOutdatedNotProtonStillReportsAnInstalledLoadableHook() throws {
        try Data("ATHENA-HOOK-V1".utf8).write(to: runtimeDir.appendingPathComponent("athena-engine.dylib"))
        let mgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)
        XCTAssertTrue(try mgr.installOrUpdate().succeeded)
        XCTAssertTrue(mgr.status().isInstalled)

        // A development build: plugin host present, version still reads 1.2.9.
        try Data("1.2.9\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        XCTAssertEqual(mgr.status(), .notProtonOutdated(installedVersion: "1.2.9", hookInstalled: true))
        XCTAssertTrue(mgr.status().isInstalled)

        // Without a plugin host nothing can load the hook, whatever is in the plugins folder.
        try FileManager.default.removeItem(at: npDir.appendingPathComponent("plugin-host.dylib"))
        XCTAssertEqual(mgr.status(), .notProtonOutdated(installedVersion: "1.2.9", hookInstalled: false))
        XCTAssertFalse(mgr.status().isInstalled)

        // A new enough NotProton with its plugin host gone reads as missing, as it did before.
        try Data("1.3.0\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        XCTAssertEqual(mgr.status(), .notProtonMissing)
        let res = try mgr.installOrUpdate()
        XCTAssertFalse(res.succeeded)
        XCTAssertTrue(res.message.contains("Reinstall or repair"), res.message)
    }

    func testInstallsOnANotProtonSourceBuildThatRecordsNoVersion() throws {
        try FileManager.default.removeItem(at: npDir.appendingPathComponent("dylib.version"))
        try Data("ATHENA-HOOK-V1".utf8).write(to: runtimeDir.appendingPathComponent("athena-engine.dylib"))

        let mgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)
        XCTAssertEqual(mgr.status(), .notInstalled(legacyMGFActive: false))
        XCTAssertTrue(try mgr.installOrUpdate().succeeded)
        XCTAssertTrue(mgr.status().isInstalled)
    }

    func testGameProfileConfIsOnlyWrittenForAUsableNotProton() throws {
        let manifest = GameManifest(
            id: "runner-stack-game",
            title: "Runner Stack Game",
            steamAppId: 2537590,
            executable: "Game.exe",
            supportTier: SupportTier.allCases[0],
            graphicsBackend: "DXVK",
            summary: "test",
            strategy: .runnerStack
        )
        let profile = GameProfile(appId: 2537590, values: ["WINEDLLOVERRIDES": "dxgi=n,b"])
        let mgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)
        let confURL = mgr.installedProfileConfURL(for: 2537590)
        let prelaunchURL = mgr.installedPrelaunchScriptURL(for: 2537590)

        // NotProton 1.2.9 refuses a descriptor with a `group` key, so nothing is written for it.
        try Data("1.2.9\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        try mgr.syncGameProfilePluginConf(for: manifest, profile: profile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: confURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: prelaunchURL.path))

        try Data("1.3.0\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        try mgr.syncGameProfilePluginConf(for: manifest, profile: profile)
        let conf = try String(contentsOf: confURL, encoding: .utf8)
        XCTAssertTrue(conf.contains("group = Athena Patch / Game Profiles"), conf)
        XCTAssertTrue(conf.contains("overrides = dxgi=n,b"), conf)
        XCTAssertTrue(
            conf.contains("prelaunch = Library/Application Support/notproton/plugins/athena-prelaunch-2537590.sh"),
            conf
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: prelaunchURL.path))
        let perms = try FileManager.default.attributesOfItem(atPath: prelaunchURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o755)

        // The skip above is silent, so the same manager says why for callers that report to a user.
        try Data("1.2.9\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        let warning = try XCTUnwrap(mgr.notProtonPluginWarning(for: manifest))
        XCTAssertTrue(warning.hasPrefix("Runner Stack Game relies on NotProton plugins"), warning)
        XCTAssertTrue(warning.contains("Update NotProton to 1.3.0+"), warning)
        XCTAssertNotNil(mgr.notProtonPluginWarning(subject: "The profile for app 1"))

        let filesOnly = GameManifest(
            id: "files-only",
            title: "Files Only",
            steamAppId: 1,
            executable: "Game.exe",
            supportTier: SupportTier.allCases[0],
            graphicsBackend: "D3DMetal",
            summary: "test",
            strategy: .declarative
        )
        XCTAssertNil(mgr.notProtonPluginWarning(for: filesOnly))

        try Data("1.3.0\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        XCTAssertNil(mgr.notProtonPluginWarning(for: manifest))
        XCTAssertNil(mgr.notProtonPluginWarning(subject: "The profile for app 1"))

        // Removal is never gated, so an old descriptor and its prelaunch script can always be cleaned up.
        try Data("1.2.9\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        try mgr.removeGameProfilePluginConf(for: 2537590)
        XCTAssertFalse(FileManager.default.fileExists(atPath: confURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: prelaunchURL.path))
    }

    func testInstallUpdateUninstallAndCoexistenceWithLegacyMacGameFix() throws {
        // Seed pre-existing MacGameFix files that Athena MUST NOT clobber or delete
        let mgfDylib = pluginsDir.appendingPathComponent("mgf-engine.dylib")
        let mgfConf = pluginsDir.appendingPathComponent("mgf-shared.conf")
        try Data("MGF-ORIGINAL".utf8).write(to: mgfDylib)
        try Data("MGF-CONF".utf8).write(to: mgfConf)

        let builtHook = runtimeDir.appendingPathComponent("athena-engine.dylib")
        try Data("ATHENA-HOOK-V1".utf8).write(to: builtHook)

        let mgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)

        // 1. Before install: detects legacy MGF hook present
        XCTAssertEqual(mgr.status(), .notInstalled(legacyMGFActive: true))

        // 2. Install deploys athena-engine.dylib + athena.conf cleanly
        let installRes = try mgr.installOrUpdate()
        XCTAssertTrue(installRes.succeeded, installRes.message)
        if case .upToDate(let prefix) = mgr.status() {
            XCTAssertEqual(prefix.count, 8)
        } else {
            XCTFail("Expected .upToDate after install, got \(mgr.status())")
        }

        // Legacy MacGameFix files are completely untouched
        XCTAssertEqual(try Data(contentsOf: mgfDylib), Data("MGF-ORIGINAL".utf8))
        XCTAssertEqual(try Data(contentsOf: mgfConf), Data("MGF-CONF".utf8))

        // 3. Rebuilding athena-engine.dylib triggers .updateAvailable
        try Data("ATHENA-HOOK-V2".utf8).write(to: builtHook)
        if case .updateAvailable(let installed, let available, let confDrifted) = mgr.status() {
            XCTAssertNotEqual(installed, available)
            XCTAssertFalse(confDrifted)
        } else {
            XCTFail("Expected .updateAvailable after rebuild, got \(mgr.status())")
        }

        // 4. Uninstall removes ONLY athena-engine.dylib and athena.conf
        let uninstallRes = try mgr.uninstall()
        XCTAssertTrue(uninstallRes.succeeded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mgr.installedDylibURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mgr.installedConfURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mgfDylib.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mgfConf.path))
    }
}
