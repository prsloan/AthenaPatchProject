// AthenaPatchInterfaceTests -- Unit tests for DeclarativeManifestStrategy, LegacyScriptStrategy, and InstallCoordinator.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

private struct MockProcessRunner: ProcessRunning {
    let handler: @Sendable (String, [String], [String: String]) -> ProcessResult

    func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        handler(executable, arguments, environment)
    }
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
            payloads: [FilePayload(source: "d3d12-fh6.dll", destination: "d3d12.dll", sha256: expectedHash)]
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

    func testLegacyScriptStrategyDelegatesStatusInstallAndRestore() async {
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
}
