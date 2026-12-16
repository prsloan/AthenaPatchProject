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

    /// A payload that has not been downloaded yet is the normal state of a fresh install, so it
    /// must read as "not patched" (or "needs attention" when something was deployed before), never
    /// as an error.
    func testDeclarativeStatusTreatsAnUndownloadedPayloadAsNotPatchedRatherThanAnError() async throws {
        let install = InstalledGame(steamAppId: 1, name: "Game", installDirectory: gameDir)
        let strategy = DeclarativeManifestStrategy(runtimeDirectory: runtimeDir)
        func manifest(_ payload: FilePayload) -> GameManifest {
            GameManifest(
                id: "game", title: "Game", steamAppId: 1, executable: "g.exe", supportTier: .testing,
                graphicsBackend: "D3DMetal", summary: "s", strategy: .declarative, payloads: [payload]
            )
        }
        let stockReplacing = FilePayload(source: "proxy.dll", destination: "d3d12.dll", backupOriginal: true)
        try Data("STOCK".utf8).write(to: gameDir.appendingPathComponent("d3d12.dll"))

        // The game's own file, never patched: nothing has been done yet.
        let fresh = await strategy.status(for: manifest(stockReplacing), installation: install)
        XCTAssertEqual(fresh, .notInstalled)

        // A backup means Athena replaced the file before; it cannot be verified without the payload.
        try Data("ORIGINAL".utf8).write(
            to: DeclarativeManifestStrategy.backupURL(for: stockReplacing, in: gameDir)
        )
        let patchedBefore = await strategy.status(for: manifest(stockReplacing), installation: install)
        XCTAssertEqual(
            patchedBefore,
            .partiallyInstalled(reason: "d3d12.dll cannot be checked until proxy.dll is downloaded")
        )

        // A file where the game ships none can only be a payload deployed earlier.
        let dropIn = FilePayload(source: "extra.dll", destination: "extra.dll")
        try Data("DEPLOYED-EARLIER".utf8).write(to: gameDir.appendingPathComponent("extra.dll"))
        let dropInStatus = await strategy.status(for: manifest(dropIn), installation: install)
        XCTAssertEqual(
            dropInStatus,
            .partiallyInstalled(reason: "extra.dll cannot be checked until extra.dll is downloaded")
        )

        // A pinned SHA-256 is enough to verify a deployed file without the payload being here.
        let deployed = Data("PINNED-PAYLOAD".utf8)
        try deployed.write(to: gameDir.appendingPathComponent("pinned.dll"))
        let pinned = FilePayload(
            source: "pinned-src.dll", destination: "pinned.dll", sha256: PayloadRepository.sha256Hex(of: deployed)
        )
        let pinnedStatus = await strategy.status(for: manifest(pinned), installation: install)
        XCTAssertEqual(pinnedStatus, .installed)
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

    func testNotProtonPluginStrategyLifecycleAndIsolation() async throws {
        let fakeHome = tmpDir.appendingPathComponent("home", isDirectory: true)
        let npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let pluginsDir = npDir.appendingPathComponent("plugins", isDirectory: true)
        let strategy = NotProtonPluginStrategy(home: fakeHome)

        let pluginConfig = NotProtonPluginConfig(
            fileName: "athena-4150720.conf",
            pluginId: "NOTPROTON_ATHENA_4150720",
            label: "Unreal Engine videos (PUKEY GODDESS SHOT TRICK)",
            group: "Athena Patch / Game Fixes",
            description: "Fixes black-screen videos in Unreal Engine games.",
            neededFor: "Videos play as a black screen with sound only.",
            patches: [
                "winegstreamer.dll/x86_64: 31 d2 e8 ?? ?? ?? ?? 85 c0 75=eb",
            ]
        )
        let manifest = GameManifest(
            id: "pukey-goddess-shot-trick",
            title: "PUKEY GODDESS SHOT TRICK",
            steamAppId: 4150720,
            executable: "PUKEY_GODDESS_SHOT_TRICK.exe",
            supportTier: .testing,
            graphicsBackend: "D3DMetal (Unreal Engine 5.8 · D3D12)",
            summary: "Unreal Engine video fix",
            strategy: .notProtonPlugin,
            notProtonPlugin: pluginConfig
        )
        try manifest.validate()
        let install = InstalledGame(steamAppId: 4150720, name: manifest.title, installDirectory: gameDir)

        // 1. Missing NotProton plugin-host.dylib reports error cleanly
        let missingStatus = await strategy.status(for: manifest, installation: install)
        if case .error = missingStatus {
            // Expected
        } else {
            XCTFail("Expected .error when NotProton is missing, got \(missingStatus)")
        }

        // 2. Outdated NotProton (< 1.3.0) reports an actionable error and refuses install
        try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try Data("macho-host".utf8).write(to: npDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.2.9\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        if case .error(let msg) = await strategy.status(for: manifest, installation: install) {
            XCTAssertTrue(msg.contains("Update NotProton to 1.3.0+"), msg)
        } else {
            XCTFail("Expected .error when NotProton is < 1.3.0")
        }
        let outdatedInstall = await strategy.install(manifest: manifest, installation: install)
        XCTAssertFalse(outdatedInstall.succeeded)
        XCTAssertTrue(outdatedInstall.message.contains("Update NotProton to 1.3.0+"), outdatedInstall.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: strategy.installedConfURL(for: pluginConfig).path))

        // 3. Provision supported NotProton 1.3.0 with a pre-existing third-party plugin
        try Data("1.3.0\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        let thirdPartyConf = pluginsDir.appendingPathComponent("40-unreal-video.conf")
        try Data("[NOTPROTON_UNREAL_VIDEO]\nlabel = Third party\n".utf8).write(to: thirdPartyConf)

        let beforeStatus = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(beforeStatus, .notInstalled)

        // 3. Install writes athena-4150720.conf with expected directives
        let installRes = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(installRes.succeeded, installRes.message)
        let installedStatus = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(installedStatus, .installed)

        let confText = try String(contentsOf: strategy.installedConfURL(for: pluginConfig), encoding: .utf8)
        XCTAssertTrue(confText.contains("[NOTPROTON_ATHENA_4150720]"))
        XCTAssertTrue(confText.contains("apps = 4150720"))
        XCTAssertTrue(confText.contains("needed_for = 4150720 Videos play as a black screen with sound only."))
        XCTAssertTrue(confText.contains("patch = winegstreamer.dll/x86_64: 31 d2 e8 ?? ?? ?? ?? 85 c0 75=eb"))

        // 4. Outdated conf reports .partiallyInstalled
        try Data("[NOTPROTON_ATHENA_4150720]\nlabel = stale\n".utf8).write(to: strategy.installedConfURL(for: pluginConfig))
        let staleStatus = await strategy.status(for: manifest, installation: install)
        if case .partiallyInstalled = staleStatus {
            // Expected
        } else {
            XCTFail("Expected .partiallyInstalled for drifted conf, got \(staleStatus)")
        }

        // 5. Restore removes only Athena's conf and preserves third-party 40-unreal-video.conf
        let restoreRes = await strategy.restore(manifest: manifest, installation: install)
        XCTAssertTrue(restoreRes.succeeded, restoreRes.message)
        let afterRestore = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(afterRestore, .notInstalled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: thirdPartyConf.path))
    }

    func testDualForwarderAndDropInPayloadsLifecycle() async throws {
        let stockSteam = Data("STOCK-AOT3-STEAM-API64".utf8)
        let stockAgs = Data("STOCK-AOT3-AMD-AGS".utf8)
        let proxySteam = Data("ATHENA-AOT3-PROXY".utf8)
        let proxyAgs = Data("KATANA-VIDEO-BRIDGE".utf8)
        let readerDll = Data("MGVF-ASF-READER".utf8)
        let readerLic = Data("FFMPEG-LGPL-NOTICE".utf8)
        let markerTxt = Data("Ask the fix's own reader before the engine's decoder.\n".utf8)

        try stockSteam.write(to: gameDir.appendingPathComponent("steam_api64.dll"))
        try stockAgs.write(to: gameDir.appendingPathComponent("amd_ags_x64.dll"))
        try proxySteam.write(to: runtimeDir.appendingPathComponent("steam_api64-aot3.dll"))
        try proxyAgs.write(to: runtimeDir.appendingPathComponent("amd_ags_x64-katana.dll"))
        try readerDll.write(to: runtimeDir.appendingPathComponent("mgvf-asf-reader.dll"))
        try readerLic.write(to: runtimeDir.appendingPathComponent("mgvf-asf-reader-LICENCES.md"))
        try markerTxt.write(to: runtimeDir.appendingPathComponent("mgvf-own-decoder-first.txt"))

        let manifest = GameManifest(
            id: "attack-on-titan-3-demo",
            title: "A.O.T. 3 DEMO",
            steamAppId: 4517540,
            executable: "AOT3_Demo.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4 (Katana Engine · D3D12)",
            summary: "Test AOT3 dual forwarder + drop-in companion files",
            strategy: .declarative,
            payloads: [
                FilePayload(source: "steam_api64-aot3.dll", destination: "steam_api64.dll", forwardOriginalTo: "steam_api64_real.dll"),
                FilePayload(source: "amd_ags_x64-katana.dll", destination: "amd_ags_x64.dll", forwardOriginalTo: "amd_ags_x64_real.dll"),
                FilePayload(source: "mgvf-asf-reader.dll", destination: "mgvf-asf-reader.dll"),
                FilePayload(source: "mgvf-asf-reader-LICENCES.md", destination: "mgvf-asf-reader-LICENCES.md"),
                FilePayload(source: "mgvf-own-decoder-first.txt", destination: "mgvf-own-decoder-first.txt"),
            ]
        )
        try manifest.validate()

        let install = InstalledGame(steamAppId: 4517540, name: manifest.title, installDirectory: gameDir)
        let fs = LocalFileSystem()
        let strategy = DeclarativeManifestStrategy(runtimeDirectory: runtimeDir, fs: fs)

        let preStatus = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(preStatus, .notInstalled)

        let installRes = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(installRes.succeeded, installRes.message)
        let postInstall = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(postInstall, .installed)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("steam_api64.dll")), proxySteam)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("steam_api64_real.dll")), stockSteam)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("amd_ags_x64.dll")), proxyAgs)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("amd_ags_x64_real.dll")), stockAgs)
        XCTAssertTrue(fs.fileExists(at: gameDir.appendingPathComponent("mgvf-asf-reader.dll")))
        XCTAssertTrue(fs.fileExists(at: gameDir.appendingPathComponent("mgvf-asf-reader-LICENCES.md")))
        XCTAssertTrue(fs.fileExists(at: gameDir.appendingPathComponent("mgvf-own-decoder-first.txt")))

        let restoreRes = await strategy.restore(manifest: manifest, installation: install)
        XCTAssertTrue(restoreRes.succeeded, restoreRes.message)
        let postRestore = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(postRestore, .notInstalled)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("steam_api64.dll")), stockSteam)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("amd_ags_x64.dll")), stockAgs)
        XCTAssertFalse(fs.fileExists(at: gameDir.appendingPathComponent("steam_api64_real.dll")))
        XCTAssertFalse(fs.fileExists(at: gameDir.appendingPathComponent("amd_ags_x64_real.dll")))
        XCTAssertFalse(fs.fileExists(at: gameDir.appendingPathComponent("mgvf-asf-reader.dll")))
        XCTAssertFalse(fs.fileExists(at: gameDir.appendingPathComponent("mgvf-asf-reader-LICENCES.md")))
        XCTAssertFalse(fs.fileExists(at: gameDir.appendingPathComponent("mgvf-own-decoder-first.txt")))
    }

    func testNotProtonPluginStrategyWithDylibPayloadAndSharedRestore() async throws {
        let fakeHome = tmpDir.appendingPathComponent("home-dylib", isDirectory: true)
        let npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let pluginsDir = npDir.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try Data("macho-host".utf8).write(to: npDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.3.1\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))

        let pluginConfig = NotProtonPluginConfig(
            fileName: "athena-2357570.conf",
            pluginId: "NOTPROTON_ATHENA_2357570",
            label: "Overwatch Input & Display Fixes (Athena WineMac)",
            group: "Athena Patch / Game Fixes",
            description: "Fixes stuck movement keys and filters redundant EDR display re-syncs.",
            neededFor: "Held movement keys can stick after release.",
            tools: ["notproton-*"],
            env: [
                "ATHENA_WINEMAC_FAST_KEYS": "1",
                "D3DM_ENABLE_METALFX": "1",
            ],
            injectDylib: "athena-winemac.dylib"
        )
        let dylibPayload = FilePayload(
            source: "athena-winemac.dylib",
            destination: "athena-winemac.dylib",
            targetScope: .notProtonPlugin
        )
        let manifest = GameManifest(
            id: "overwatch",
            title: "Overwatch",
            steamAppId: 2357570,
            executable: "Overwatch.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4 (D3D12 · MetalFX)",
            summary: "Overwatch input & display fix",
            strategy: .notProtonPlugin,
            payloads: [dylibPayload],
            defaultEnv: ["NOTPROTON_RETINA": "1"],
            notProtonPlugin: pluginConfig
        )
        try manifest.validate()

        // Launch options include both NOTPROTON_RETINA=1 and NOTPROTON_ATHENA_2357570=1.
        let launchOpts = SteamConfigManager.minimalLaunchOptions(for: manifest)
        XCTAssertEqual(launchOpts, "NOTPROTON_RETINA=1 NOTPROTON_ATHENA_2357570=1 %command%")

        let install = InstalledGame(steamAppId: 2357570, name: manifest.title, installDirectory: gameDir)
        let strategy = NotProtonPluginStrategy(home: fakeHome, runtimeDirectory: runtimeDir)

        // 1. Missing payload source fails cleanly without writing conf
        let missingRes = await strategy.install(manifest: manifest, installation: install)
        XCTAssertFalse(missingRes.succeeded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: strategy.installedConfURL(for: pluginConfig).path))

        // 2. Stage source dylib and install
        let dylibV1 = Data("ATHENA-WINEMAC-V1".utf8)
        let srcURL = runtimeDir.appendingPathComponent("athena-winemac.dylib")
        try dylibV1.write(to: srcURL)

        let installRes = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(installRes.succeeded, installRes.message)
        let installedStatus = await strategy.status(for: manifest, installation: install)
        XCTAssertEqual(installedStatus, .installed)

        let dstDylib = strategy.installedPayloadURL(for: dylibPayload)
        XCTAssertEqual(try Data(contentsOf: dstDylib), dylibV1)

        let confText = try String(contentsOf: strategy.installedConfURL(for: pluginConfig), encoding: .utf8)
        XCTAssertTrue(confText.contains("inject = 1"))
        XCTAssertTrue(confText.contains("requires = Library/Application Support/notproton/plugins/athena-winemac.dylib"))
        XCTAssertTrue(confText.contains("env = ATHENA_WINEMAC_FAST_KEYS=1"))
        XCTAssertTrue(confText.contains("env = D3DM_ENABLE_METALFX=1"))

        // 3. Updating source dylib marks status .partiallyInstalled
        let dylibV2 = Data("ATHENA-WINEMAC-V2".utf8)
        try dylibV2.write(to: srcURL)
        let driftedStatus = await strategy.status(for: manifest, installation: install)
        if case .partiallyInstalled(let reason) = driftedStatus {
            XCTAssertTrue(reason.contains("athena-winemac.dylib"), reason)
        } else {
            XCTFail("Expected .partiallyInstalled when newer dylib is available, got \(driftedStatus)")
        }

        // 4. Restore keeps shared dylib if another .conf still requires it
        let otherConf = pluginsDir.appendingPathComponent("athena-2537590-winemac.conf")
        try Data("[NOTPROTON_OTHER]\nrequires = Library/Application Support/notproton/plugins/athena-winemac.dylib\n".utf8)
            .write(to: otherConf)
        let restoreShared = await strategy.restore(manifest: manifest, installation: install)
        XCTAssertTrue(restoreShared.succeeded, restoreShared.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: strategy.installedConfURL(for: pluginConfig).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dstDylib.path))

        // 5. Reinstall, remove other conf, and restore removes both conf and unreferenced dylib
        let reinstall = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(reinstall.succeeded, reinstall.message)
        try FileManager.default.removeItem(at: otherConf)
        let restoreFinal = await strategy.restore(manifest: manifest, installation: install)
        XCTAssertTrue(restoreFinal.succeeded, restoreFinal.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: strategy.installedConfURL(for: pluginConfig).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dstDylib.path))
    }
}
