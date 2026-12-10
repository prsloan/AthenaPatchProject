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
        XCTAssertFalse(AthenaHookStatus.notProtonOutdated(installedVersion: "1.2.9", minimumVersion: "1.3.0").isInstalled)
        XCTAssertFalse(AthenaHookStatus.sourceMissing(expectedPath: "/missing").isInstalled)
        XCTAssertFalse(AthenaHookStatus.notInstalled(legacyMGFActive: true).isInstalled)
    }

    func testRejectsNotProtonBelow130ForStatusAndInstall() throws {
        let npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        try Data("1.2.9\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        try Data("ATHENA-HOOK-V1".utf8).write(to: runtimeDir.appendingPathComponent("athena-engine.dylib"))

        let mgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)
        XCTAssertEqual(mgr.status(), .notProtonOutdated(installedVersion: "1.2.9", minimumVersion: "1.3.0"))

        let res = try mgr.installOrUpdate()
        XCTAssertFalse(res.succeeded)
        XCTAssertTrue(res.message.contains("1.3.0"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mgr.installedDylibURL.path))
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
