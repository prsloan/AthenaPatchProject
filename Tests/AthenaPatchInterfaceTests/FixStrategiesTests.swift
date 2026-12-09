// AthenaPatchInterfaceTests -- Unit tests for DeclarativeManifestStrategy, LegacyScriptStrategy, and InstallCoordinator.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

private struct MockProcessRunner: ProcessRunning {
    let handler: @Sendable (String, [String], [String: String]) -> ProcessResult

    func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        handler(executable, arguments, environment)
    }

    func launchDetached(executable: String, arguments: [String], environment: [String: String], currentDirectory: URL?) throws {}
}

final class FixStrategiesTests: XCTestCase {
    private var tmpDir: URL!
    private var runtimeDir: URL!
    private var gameDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-strategy-tests-\(UUID().uuidString)", isDirectory: true)
        runtimeDir = tmpDir.appendingPathComponent("runtime", isDirectory: true)
        gameDir = tmpDir.appendingPathComponent("game", isDirectory: true)
        try FileManager.default.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testDeclarativeStrategyFullInstallIdempotencyAndRestoreLifecycle() async throws {
        let payloadBytes = Data("ATHENA-PROXY-V1".utf8)
        let originalGameBytes = Data("STOCK-GAME-D3D12".utf8)
        try payloadBytes.write(to: runtimeDir.appendingPathComponent("d3d12-fh6.dll"))
        try originalGameBytes.write(to: gameDir.appendingPathComponent("d3d12.dll"))

        let fs = LocalFileSystem()
        let expectedHash = try fs.sha256Hex(at: runtimeDir.appendingPathComponent("d3d12-fh6.dll"))

        let manifest = GameManifest(
            id: "test-game",
            title: "Test Game",
            steamAppId: 2483190,
            executable: "game.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4",
            summary: "Test",
            strategy: .declarative,
            payloads: [FilePayload(source: "d3d12-fh6.dll", destination: "d3d12.dll", backupOriginal: true, sha256: expectedHash)]
        )
        let install = InstalledGame(steamAppId: 2483190, name: "Test Game", installDirectory: gameDir)
        let strategy = DeclarativeManifestStrategy(runtimeDirectory: runtimeDir, fs: fs)

        // 1. Before install: stock file present -> notInstalled
        let initialStatus = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(initialStatus, .notInstalled)

        // 2. Install: backs up stock bytes and atomically writes proxy payload
        let installRes = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(installRes.succeeded, installRes.message)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll")), payloadBytes)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll.athena-original")), originalGameBytes)

        let installedStatus = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(installedStatus, .installed)

        // 3. Reinstall is idempotent and must NOT clobber original backup
        let reinstallRes = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(reinstallRes.succeeded)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll.athena-original")), originalGameBytes)

        // 4. Restore puts original bytes back and removes backup file
        let restoreRes = await strategy.restore(manifest: manifest, installation: install)
        XCTAssertTrue(restoreRes.succeeded, restoreRes.message)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll")), originalGameBytes)
        XCTAssertFalse(fs.fileExists(at: gameDir.appendingPathComponent("d3d12.dll.athena-original")))

        let finalStatus = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(finalStatus, .notInstalled)
    }

    func testDeclarativeStrategyRejectsChecksumMismatchAndMissingPayload() async throws {
        try Data("PAYLOAD".utf8).write(to: runtimeDir.appendingPathComponent("d3d12-fh6.dll"))
        let install = InstalledGame(steamAppId: 1, name: "Bad Hash", installDirectory: gameDir)
        let strategy = DeclarativeManifestStrategy(runtimeDirectory: runtimeDir)

        let badHashManifest = GameManifest(
            id: "bad-hash",
            title: "Bad Hash",
            steamAppId: 1,
            executable: "g.exe",
            supportTier: .testing,
            graphicsBackend: "D3DMetal",
            summary: "s",
            strategy: .declarative,
            payloads: [FilePayload(source: "d3d12-fh6.dll", destination: "d3d12.dll", sha256: "0000")]
        )
        let badRes = await strategy.install(manifest: badHashManifest, installation: install)
        XCTAssertFalse(badRes.succeeded)
        XCTAssertTrue(badRes.message.contains("Checksum mismatch"))

        let missingManifest = GameManifest(
            id: "missing",
            title: "Missing",
            steamAppId: 1,
            executable: "g.exe",
            supportTier: .testing,
            graphicsBackend: "D3DMetal",
            summary: "s",
            strategy: .declarative,
            payloads: [FilePayload(source: "does-not-exist.dll", destination: "d3d12.dll")]
        )
        let missingRes = await strategy.install(manifest: missingManifest, installation: install)
        XCTAssertFalse(missingRes.succeeded)
        XCTAssertTrue(missingRes.message.contains("Missing runtime payload"))
    }

    func testLegacyScriptStrategyDelegatesStatusInstallAndRestore() async throws {
        let runner = MockProcessRunner { executable, args, env in
            XCTAssertEqual(executable, "/bin/bash")
            XCTAssertEqual(env["MGVF_FRONTEND"], "app")
            XCTAssertEqual(env["MGVF_BOTTLE"], "/tmp/pfx")
            if args.contains("--status") {
                return ProcessResult(exitCode: 0, output: "half-installed: missing steam_api")
            }
            if args.contains("--restore") {
                return ProcessResult(exitCode: 0, output: "Restored successfully")
            }
            return ProcessResult(exitCode: 0, output: "Installed successfully")
        }

        try Data("#!/bin/bash\n".utf8).write(to: tmpDir.appendingPathComponent("install-fh5-fix.sh"))
        let strategy = LegacyScriptStrategy(scriptsDirectory: tmpDir, runner: runner)
        let manifest = GameManifest(
            id: "legacy-title",
            title: "Legacy Title",
            steamAppId: 1551360,
            executable: "Game.exe",
            supportTier: .playable,
            graphicsBackend: "D3DMetal",
            summary: "Legacy",
            strategy: .legacyScript,
            legacyInstaller: "install-fh5-fix.sh"
        )
        let install = InstalledGame(
            steamAppId: 1551360,
            name: "Legacy Title",
            installDirectory: gameDir,
            compatDataPrefix: URL(fileURLWithPath: "/tmp/pfx")
        )

        let status = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(status, .partiallyInstalled(reason: "half-installed: missing steam_api"))

        let ins = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(ins.succeeded)

        let res = await strategy.restore(manifest: manifest, installation: install)
        XCTAssertTrue(res.succeeded)
    }

    func testLegacyScriptStrategyExplainsAMissingScriptWithoutRunningAnything() async {
        let runner = MockProcessRunner { _, _, _ in
            XCTFail("nothing may be executed when the installer script is absent")
            return ProcessResult(exitCode: 127, output: "")
        }
        // A packaged build has no legacy/fixes directory at all.
        let strategy = LegacyScriptStrategy(
            scriptsDirectory: tmpDir.appendingPathComponent("not-shipped", isDirectory: true),
            runner: runner
        )
        let manifest = GameManifest(
            id: "legacy-title",
            title: "Legacy Title",
            steamAppId: 1551360,
            executable: "Game.exe",
            supportTier: .playable,
            graphicsBackend: "D3DMetal",
            summary: "Legacy",
            strategy: .legacyScript,
            legacyInstaller: "install-fh5-fix.sh"
        )
        let install = InstalledGame(steamAppId: 1551360, name: "Legacy Title", installDirectory: gameDir)

        guard case .error(let message) = await strategy.status(for: manifest, installation: install) else {
            return XCTFail("expected an explanatory error status")
        }
        XCTAssertTrue(message.contains("not included in this build"), message)

        let ins = await strategy.install(manifest: manifest, installation: install)
        XCTAssertFalse(ins.succeeded)
        XCTAssertTrue(ins.message.contains("install-fh5-fix.sh"), ins.message)
    }

    func testForwarderProxyLifecycleUpgradeAndStockProtection() async throws {
        let subDir = gameDir.appendingPathComponent("Buckshot Roulette_windows", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let stockBytes = Data("STOCK-STEAM-API64".utf8)
        let oldMGFProxy = Data("OLD-MGF-PROXY".utf8)
        let newAthenaProxy = Data("NEW-ATHENA-PROXY".utf8)

        let liveURL = subDir.appendingPathComponent("steam_api64.dll")
        let realURL = subDir.appendingPathComponent("steam_api64_real.dll")
        try newAthenaProxy.write(to: runtimeDir.appendingPathComponent("steam_api64-buckshot.dll"))

        let manifest = GameManifest(
            id: "buckshot-roulette",
            title: "Buckshot Roulette",
            steamAppId: 2835570,
            executable: "Buckshot Roulette.exe",
            carrierDirectory: "Buckshot Roulette_windows",
            supportTier: .verified,
            graphicsBackend: "Vulkan (MoltenVK)",
            summary: "Test forwarder proxy",
            strategy: .declarative,
            payloads: [
                FilePayload(
                    source: "steam_api64-buckshot.dll",
                    destination: "Buckshot Roulette_windows/steam_api64.dll",
                    forwardOriginalTo: "Buckshot Roulette_windows/steam_api64_real.dll"
                ),
            ]
        )
        let install = InstalledGame(steamAppId: 2835570, name: "Buckshot Roulette", installDirectory: gameDir)
        let fs = LocalFileSystem()
        let strategy = DeclarativeManifestStrategy(runtimeDirectory: runtimeDir, fs: fs)

        // 1. Simulate pre-existing MacGameFix install (older proxy + steam_api64_real.dll)
        try oldMGFProxy.write(to: liveURL)
        try stockBytes.write(to: realURL)

        let preStatus = await strategy.status(for: manifest, installation: install)
        if case .partiallyInstalled = preStatus {
            // Expected: update available without overwriting real original
        } else {
            XCTFail("Expected .partiallyInstalled for pre-existing proxy + real backup, got \(preStatus)")
        }

        // 2. Apply updates proxy in place and MUST preserve stockBytes in steam_api64_real.dll
        let upgradeRes = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(upgradeRes.succeeded, upgradeRes.message)
        XCTAssertEqual(try Data(contentsOf: liveURL), newAthenaProxy)
        XCTAssertEqual(try Data(contentsOf: realURL), stockBytes)
        let installedStatus = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(installedStatus, .installed)

        // 3. Restore moves steam_api64_real.dll back to steam_api64.dll
        let restoreRes = await strategy.restore(manifest: manifest, installation: install)
        XCTAssertTrue(restoreRes.succeeded, restoreRes.message)
        XCTAssertEqual(try Data(contentsOf: liveURL), stockBytes)
        XCTAssertFalse(fs.fileExists(at: realURL))
        let stockStatus = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(stockStatus, .notInstalled)

        // 4. Calling restore again on a stock install MUST NOT delete stock steam_api64.dll
        let secondRestore = await strategy.restore(manifest: manifest, installation: install)
        XCTAssertTrue(secondRestore.succeeded)
        XCTAssertTrue(fs.fileExists(at: liveURL))
        XCTAssertEqual(try Data(contentsOf: liveURL), stockBytes)

        // 5. Fresh install from stock preserves stock into steam_api64_real.dll
        let freshInstall = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(freshInstall.succeeded, freshInstall.message)
        XCTAssertEqual(try Data(contentsOf: liveURL), newAthenaProxy)
        XCTAssertEqual(try Data(contentsOf: realURL), stockBytes)
    }
}
