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

    /// Makes `home` look like NotProton `version` is installed there: the plugin host, its version
    /// file, and a plugins folder. Call it again to change the version.
    private func provisionNotProton(inHome home: URL, version: String) throws {
        let notProtonDir = NotProtonRequirement.notProtonDirectory(home: home)
        try FileManager.default.createDirectory(
            at: NotProtonRequirement.pluginsDirectory(home: home),
            withIntermediateDirectories: true
        )
        try Data("macho-host".utf8)
            .write(to: notProtonDir.appendingPathComponent(NotProtonRequirement.pluginHostFileName))
        try Data("\(version)\n".utf8)
            .write(to: notProtonDir.appendingPathComponent(NotProtonRequirement.dylibVersionFileName))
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
        let pluginsDir = NotProtonRequirement.pluginsDirectory(home: fakeHome)
        let strategy = NotProtonPluginStrategy(home: fakeHome, runtimeDirectory: runtimeDir)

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
        try provisionNotProton(inHome: fakeHome, version: "1.2.9")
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
        try provisionNotProton(inHome: fakeHome, version: "1.3.0")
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

    // MARK: - NotProton plugin that ships its own dylib (Overwatch's shape)

    /// A `.notProtonPlugin` manifest whose `.conf` injects a dylib delivered as a plugin payload,
    /// with the strategy that installs it into a scratch home running a supported NotProton.
    private struct DylibPluginFixture {
        static let dylibName = "athena-winemac.dylib"
        static let builtDylib = Data("ATHENA-WINEMAC-V1".utf8)

        let strategy: NotProtonPluginStrategy
        let manifest: GameManifest
        let config: NotProtonPluginConfig
        let installation: InstalledGame
        let pluginsDir: URL
        /// Where the build puts the dylib the strategy installs from.
        let sourceDylibURL: URL
        let installedDylibURL: URL
        let installedConfURL: URL

        func stageBuiltDylib(_ contents: Data = DylibPluginFixture.builtDylib) throws {
            try contents.write(to: sourceDylibURL)
        }

        func install() async -> FixOperationResult {
            await strategy.install(manifest: manifest, installation: installation)
        }

        func restore() async -> FixOperationResult {
            await strategy.restore(manifest: manifest, installation: installation)
        }

        func status() async -> FixStatus {
            await strategy.status(for: manifest, installation: installation)
        }

        /// Another plugin's descriptor that depends on the same dylib.
        func writeConfSharingTheDylib(named confName: String) throws -> URL {
            let confURL = pluginsDir.appendingPathComponent(confName)
            let conf = "[NOTPROTON_OTHER]\n\(NotProtonRequirement.requiresLine(forPluginFile: Self.dylibName))\n"
            try Data(conf.utf8).write(to: confURL)
            return confURL
        }
    }

    private func makeDylibPluginFixture() throws -> DylibPluginFixture {
        let fakeHome = tmpDir.appendingPathComponent("home-dylib", isDirectory: true)
        try provisionNotProton(inHome: fakeHome, version: "1.3.1")

        let config = NotProtonPluginConfig(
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
            injectDylib: DylibPluginFixture.dylibName
        )
        let payload = FilePayload(
            source: DylibPluginFixture.dylibName,
            destination: DylibPluginFixture.dylibName,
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
            payloads: [payload],
            defaultEnv: ["NOTPROTON_RETINA": "1"],
            notProtonPlugin: config
        )
        try manifest.validate()

        let strategy = NotProtonPluginStrategy(home: fakeHome, runtimeDirectory: runtimeDir)
        return DylibPluginFixture(
            strategy: strategy,
            manifest: manifest,
            config: config,
            installation: InstalledGame(steamAppId: 2357570, name: manifest.title, installDirectory: gameDir),
            pluginsDir: strategy.pluginsDirectory,
            sourceDylibURL: runtimeDir.appendingPathComponent(DylibPluginFixture.dylibName),
            installedDylibURL: strategy.installedPayloadURL(for: payload),
            installedConfURL: strategy.installedConfURL(for: config)
        )
    }

    private func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func testDylibPluginLaunchOptionsKeepTheRetinaSwitchAndThePluginToken() throws {
        let fixture = try makeDylibPluginFixture()

        XCTAssertEqual(
            SteamConfigManager.minimalLaunchOptions(for: fixture.manifest),
            "NOTPROTON_RETINA=1 NOTPROTON_ATHENA_2357570=1 %command%"
        )
    }

    func testDylibPluginInstallFailsWithoutItsPayloadAndWritesNoConf() async throws {
        let fixture = try makeDylibPluginFixture()

        let result = await fixture.install()

        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.message.contains(DylibPluginFixture.dylibName), result.message)
        XCTAssertFalse(fileExists(fixture.installedConfURL))
        let status = await fixture.status()
        XCTAssertEqual(status, .notInstalled)
    }

    func testDylibPluginInstallCopiesTheDylibAndRendersAnInjectingConf() async throws {
        let fixture = try makeDylibPluginFixture()
        try fixture.stageBuiltDylib()

        let result = await fixture.install()

        XCTAssertTrue(result.succeeded, result.message)
        let status = await fixture.status()
        XCTAssertEqual(status, .installed)
        XCTAssertEqual(try Data(contentsOf: fixture.installedDylibURL), DylibPluginFixture.builtDylib)

        let confText = try String(contentsOf: fixture.installedConfURL, encoding: .utf8)
        XCTAssertTrue(confText.contains("inject = 1"))
        XCTAssertTrue(confText.contains("requires = Library/Application Support/notproton/plugins/athena-winemac.dylib"))
        XCTAssertTrue(confText.contains("env = ATHENA_WINEMAC_FAST_KEYS=1"))
        XCTAssertTrue(confText.contains("env = D3DM_ENABLE_METALFX=1"))
    }

    func testDylibPluginInstallRejectsADylibThatFailsItsPinnedChecksum() async throws {
        let fixture = try makeDylibPluginFixture()
        try fixture.stageBuiltDylib()
        let pinnedPayload = FilePayload(
            source: DylibPluginFixture.dylibName,
            destination: DylibPluginFixture.dylibName,
            targetScope: .notProtonPlugin,
            sha256: String(repeating: "0", count: 64)
        )
        let pinnedManifest = GameManifest(
            id: fixture.manifest.id,
            title: fixture.manifest.title,
            steamAppId: fixture.manifest.steamAppId,
            executable: fixture.manifest.executable,
            supportTier: fixture.manifest.supportTier,
            graphicsBackend: fixture.manifest.graphicsBackend,
            summary: fixture.manifest.summary,
            strategy: .notProtonPlugin,
            payloads: [pinnedPayload],
            notProtonPlugin: fixture.config
        )

        let result = await fixture.strategy.install(manifest: pinnedManifest, installation: fixture.installation)

        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.message.contains("Checksum mismatch"), result.message)
        XCTAssertFalse(fileExists(fixture.installedDylibURL))
        XCTAssertFalse(fileExists(fixture.installedConfURL))
    }

    func testDylibPluginStatusReportsANewerBuildOfTheDylib() async throws {
        let fixture = try makeDylibPluginFixture()
        try fixture.stageBuiltDylib()
        let installResult = await fixture.install()
        XCTAssertTrue(installResult.succeeded, installResult.message)

        try fixture.stageBuiltDylib(Data("ATHENA-WINEMAC-V2".utf8))

        let status = await fixture.status()
        XCTAssertEqual(
            status,
            .partiallyInstalled(reason: "athena-winemac.dylib differs from the available build")
        )
    }

    func testDylibPluginStatusReportsAMissingConfWhenOnlyTheDylibIsInstalled() async throws {
        let fixture = try makeDylibPluginFixture()
        try fixture.stageBuiltDylib()
        let installResult = await fixture.install()
        XCTAssertTrue(installResult.succeeded, installResult.message)

        try FileManager.default.removeItem(at: fixture.installedConfURL)

        let status = await fixture.status()
        XCTAssertEqual(status, .partiallyInstalled(reason: "athena-2357570.conf is missing"))
    }

    func testDylibPluginRestoreKeepsADylibAnotherConfRequires() async throws {
        let fixture = try makeDylibPluginFixture()
        try fixture.stageBuiltDylib()
        let installResult = await fixture.install()
        XCTAssertTrue(installResult.succeeded, installResult.message)
        _ = try fixture.writeConfSharingTheDylib(named: "athena-2537590-winemac.conf")

        let result = await fixture.restore()

        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertFalse(fileExists(fixture.installedConfURL))
        XCTAssertTrue(fileExists(fixture.installedDylibURL))
    }

    func testDylibPluginRestoreRemovesTheConfAndAnUnreferencedDylib() async throws {
        let fixture = try makeDylibPluginFixture()
        try fixture.stageBuiltDylib()
        let installResult = await fixture.install()
        XCTAssertTrue(installResult.succeeded, installResult.message)

        let result = await fixture.restore()

        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertFalse(fileExists(fixture.installedConfURL))
        XCTAssertFalse(fileExists(fixture.installedDylibURL))
        let status = await fixture.status()
        XCTAssertEqual(status, .notInstalled)
    }

    // MARK: - Injected dylib configuration

    private func pluginConfig(injectAthenaEngine: Bool? = nil, injectDylib: String? = nil) -> NotProtonPluginConfig {
        NotProtonPluginConfig(
            fileName: "athena-1.conf",
            pluginId: "NOTPROTON_ATHENA_1",
            label: "Label",
            description: "Description",
            injectAthenaEngine: injectAthenaEngine,
            injectDylib: injectDylib
        )
    }

    private func pluginManifest(_ config: NotProtonPluginConfig) -> GameManifest {
        GameManifest(
            id: "plugin-game",
            title: "Plugin Game",
            steamAppId: 1,
            executable: "Game.exe",
            supportTier: .testing,
            graphicsBackend: "D3DMetal",
            summary: "Summary",
            strategy: .notProtonPlugin,
            notProtonPlugin: config
        )
    }

    func testInjectedDylibNameIsTheNamedDylibOrElseAthenaEngine() {
        XCTAssertEqual(pluginConfig(injectDylib: "athena-winemac.dylib").injectedDylibName, "athena-winemac.dylib")
        XCTAssertEqual(pluginConfig(injectAthenaEngine: true).injectedDylibName, AthenaHookManager.dylibName)
        XCTAssertEqual(
            pluginConfig(injectAthenaEngine: false, injectDylib: "athena-winemac.dylib").injectedDylibName,
            "athena-winemac.dylib"
        )
        XCTAssertNil(pluginConfig().injectedDylibName)
        XCTAssertNil(pluginConfig(injectAthenaEngine: false).injectedDylibName)
        XCTAssertNil(pluginConfig(injectDylib: "  ").injectedDylibName)
    }

    func testRenderedConfRequiresExactlyTheInjectedDylib() {
        let engineConfig = pluginConfig(injectAthenaEngine: true)
        let engineConf = NotProtonPluginStrategy.renderConf(for: pluginManifest(engineConfig), config: engineConfig)
        XCTAssertTrue(engineConf.contains(
            "inject = 1\nrequires = Library/Application Support/notproton/plugins/athena-engine.dylib\n"
        ), engineConf)

        let patchOnlyConfig = NotProtonPluginConfig(
            fileName: "athena-1.conf",
            pluginId: "NOTPROTON_ATHENA_1",
            label: "Label",
            description: "Description",
            patches: ["a.dll/x86_64: 00=01"]
        )
        let patchOnlyConf = NotProtonPluginStrategy.renderConf(for: pluginManifest(patchOnlyConfig), config: patchOnlyConfig)
        XCTAssertFalse(patchOnlyConf.contains("inject"), patchOnlyConf)
        XCTAssertFalse(patchOnlyConf.contains("requires"), patchOnlyConf)
    }

    func testManifestRejectsADescriptorThatAsksForBothInjectedDylibs() {
        let manifest = pluginManifest(pluginConfig(injectAthenaEngine: true, injectDylib: "athena-winemac.dylib"))

        XCTAssertThrowsError(try manifest.validate()) { error in
            XCTAssertEqual(
                (error as? ManifestValidationError)?.issues,
                ["notProtonPlugin must set only one of injectDylib or injectAthenaEngine"]
            )
        }
    }

    func testInjectDylibMustBeAPlainDylibFileName() throws {
        try pluginManifest(pluginConfig(injectDylib: "athena-winemac.dylib")).validate()

        for badName in ["sub/athena.dylib", "../athena.dylib", "a..dylib", "athena.so", "athena"] {
            XCTAssertFalse(NotProtonPluginConfig.isPlainDylibFileName(badName), badName)
            XCTAssertThrowsError(try pluginManifest(pluginConfig(injectDylib: badName)).validate(), badName) { error in
                XCTAssertEqual(
                    (error as? ManifestValidationError)?.issues,
                    ["notProtonPlugin.injectDylib '\(badName)' must be a plain .dylib filename"]
                )
            }
        }
    }

    func testInjectDllValidationRenderingAndLegacyGameFileCleanup() async throws {
        let legacyMarker = "tsshim: the real d3d12.dll resolved to the shim itself"
        // What the old game-folder proxy looks like to the cleanup: bytes with its marker in them.
        func legacyProxyBytes(_ build: String) -> Data {
            Data("MZ\u{0}\(build)\u{0}\(legacyMarker)\u{0}".utf8)
        }
        let validConfig = NotProtonPluginConfig(
            fileName: "athena-2483190.conf",
            pluginId: "NOTPROTON_ATHENA_2483190",
            label: "Forza Horizon 6 Fix",
            description: "Injects Windows PE DLL via NotProton 1.3.1+.",
            tools: ["notproton-fex-rosetta*"],
            injectDll: "athena-fh6-plugin.dll",
            cleanupGameFiles: [LegacyGameFile(path: "d3d12.dll", marker: legacyMarker)]
        )
        let manifest = GameManifest(
            id: "fh6-dll-plugin",
            title: "Forza Horizon 6",
            steamAppId: 2483190,
            executable: "forzahorizon6.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4",
            summary: "Injected PE DLL",
            strategy: .notProtonPlugin,
            payloads: [
                FilePayload(
                    source: "athena-fh6-plugin.dll",
                    destination: "athena-fh6-plugin.dll",
                    targetScope: .notProtonPlugin
                ),
            ],
            notProtonPlugin: validConfig
        )
        try manifest.validate()
        XCTAssertEqual(validConfig.injectedLibraryName, "athena-fh6-plugin.dll")
        XCTAssertNil(validConfig.injectedDylibName)

        let conf = NotProtonPluginStrategy.renderConf(for: manifest, config: validConfig)
        XCTAssertTrue(conf.contains(
            "inject = 1\nrequires = Library/Application Support/notproton/plugins/athena-fh6-plugin.dll\n"
        ), conf)

        // Reject invalid injectDll filenames and conflicting injection modes
        for badDll in ["sub/hook.dll", "../hook.dll", "hook.dylib", "hook"] {
            let bad = NotProtonPluginConfig(
                fileName: "athena-1.conf",
                pluginId: "NOTPROTON_ATHENA_1",
                label: "Label",
                description: "Description",
                injectDll: badDll
            )
            XCTAssertThrowsError(try pluginManifest(bad).validate(), badDll)
        }
        let conflict = NotProtonPluginConfig(
            fileName: "athena-1.conf",
            pluginId: "NOTPROTON_ATHENA_1",
            label: "Label",
            description: "Description",
            injectDylib: "a.dylib",
            injectDll: "b.dll"
        )
        XCTAssertThrowsError(try pluginManifest(conflict).validate())

        // Reject unsafe cleanupGameFiles paths, and markers too short or not plain text to identify a file
        func cleanupConfig(path: String, marker: String) -> NotProtonPluginConfig {
            NotProtonPluginConfig(
                fileName: "athena-1.conf",
                pluginId: "NOTPROTON_ATHENA_1",
                label: "Label",
                description: "Description",
                injectDll: "hook.dll",
                cleanupGameFiles: [LegacyGameFile(path: path, marker: marker)]
            )
        }
        for badPath in ["", "/etc/passwd", "../d3d12.dll", "a\\b.dll"] {
            XCTAssertThrowsError(try pluginManifest(cleanupConfig(path: badPath, marker: legacyMarker)).validate(), badPath)
        }
        for badMarker in ["", "MZ", "fifteen chars..", "a marker with a tab\tin it", "a marker that is not ASCII: é"] {
            XCTAssertThrowsError(try pluginManifest(cleanupConfig(path: "d3d12.dll", marker: badMarker)).validate(), badMarker)
        }
        XCTAssertNoThrow(try pluginManifest(cleanupConfig(path: "bin/d3d12.dll", marker: "sixteen chars...")).validate())

        // End-to-end install + legacy cleanup (without backup) + status drift detection
        let fakeHome = tmpDir.appendingPathComponent("home-dll", isDirectory: true)
        try provisionNotProton(inHome: fakeHome, version: "1.3.1")
        try Data("PE-DLL-V1".utf8).write(to: runtimeDir.appendingPathComponent("athena-fh6-plugin.dll"))
        let legacyProxy = gameDir.appendingPathComponent("d3d12.dll")
        try legacyProxyBytes("v1").write(to: legacyProxy)

        let strategy = NotProtonPluginStrategy(home: fakeHome, runtimeDirectory: runtimeDir)
        let installation = InstalledGame(steamAppId: 2483190, name: manifest.title, installDirectory: gameDir)
        let installRes = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(installRes.succeeded, installRes.message)
        XCTAssertFalse(fileExists(legacyProxy))
        XCTAssertTrue(fileExists(strategy.installedConfURL(for: validConfig)))
        XCTAssertTrue(fileExists(strategy.pluginsDirectory.appendingPathComponent("athena-fh6-plugin.dll")))
        let statusAfterInstall = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(statusAfterInstall, .installed)

        // A file at that path without the marker is not the old proxy: it is not reported, and an
        // install leaves it and a backup beside it exactly as they are.
        let backupURL = URL(fileURLWithPath: legacyProxy.path + DeclarativeManifestStrategy.backupSuffix)
        try Data("SOMEONE-ELSES-D3D12".utf8).write(to: legacyProxy)
        try Data("SOMEONE-ELSES-BACKUP".utf8).write(to: backupURL)
        let statusWithForeignFile = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(statusWithForeignFile, .installed)
        let installOverForeignFile = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(installOverForeignFile.succeeded, installOverForeignFile.message)
        XCTAssertFalse(installOverForeignFile.message.contains("Cleaned up"), installOverForeignFile.message)
        XCTAssertEqual(try Data(contentsOf: legacyProxy), Data("SOMEONE-ELSES-D3D12".utf8))
        XCTAssertEqual(try Data(contentsOf: backupURL), Data("SOMEONE-ELSES-BACKUP".utf8))

        // If the legacy proxy reappears in the game folder, status flags .partiallyInstalled;
        // if a backup exists beside it, install restores the original instead of deleting.
        try legacyProxyBytes("v2").write(to: legacyProxy)
        try Data("STOCK-ORIGINAL".utf8).write(to: backupURL)
        let statusWithLegacy = await strategy.status(for: manifest, installation: installation)
        if case .partiallyInstalled(let reason) = statusWithLegacy {
            XCTAssertTrue(reason.contains("d3d12.dll"), reason)
        } else {
            XCTFail("Expected .partiallyInstalled when legacy file exists, got \(statusWithLegacy)")
        }

        let reinstallRes = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(reinstallRes.succeeded, reinstallRes.message)
        XCTAssertTrue(reinstallRes.message.contains("d3d12.dll (restored original)"), reinstallRes.message)
        XCTAssertEqual(try Data(contentsOf: legacyProxy), Data("STOCK-ORIGINAL".utf8))
        XCTAssertFalse(fileExists(backupURL))

        // The original that was put back is not taken for the proxy: the fix reads as installed,
        // and installing again (an update, a repair) keeps the file.
        let statusAfterRestore = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(statusAfterRestore, .installed)
        let thirdInstall = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(thirdInstall.succeeded, thirdInstall.message)
        XCTAssertEqual(try Data(contentsOf: legacyProxy), Data("STOCK-ORIGINAL".utf8))
    }

    func testSharedPluginsInstallLaunchOptionsStatusAndRestore() async throws {
        let primary = NotProtonPluginConfig(
            fileName: "athena-2483190.conf",
            pluginId: "NOTPROTON_ATHENA_2483190",
            label: "FH6 Fix",
            description: "Injects FH6 DLL.",
            tools: ["notproton-fex-rosetta*"],
            injectDll: "athena-fh6-plugin.dll"
        )
        let shared = NotProtonPluginConfig(
            fileName: "athena-pipeline-cache.conf",
            pluginId: "NOTPROTON_ATHENA_PIPELINE_CACHE",
            label: "Rosetta Metal Pipeline Cache",
            group: "Athena Patch / Performance",
            description: "Caches compiled classic Metal pipelines.",
            tools: ["notproton-fex-rosetta*"],
            scopeToAppId: false,
            injectDylib: "athena-pipeline-cache.dylib"
        )
        let manifest = GameManifest(
            id: "fh6-with-cache",
            title: "Forza Horizon 6",
            steamAppId: 2483190,
            executable: "forzahorizon6.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4",
            summary: "FH6 + shared pipeline cache",
            strategy: .notProtonPlugin,
            payloads: [
                FilePayload(source: "athena-fh6-plugin.dll", destination: "athena-fh6-plugin.dll", targetScope: .notProtonPlugin),
                FilePayload(source: "athena-pipeline-cache.dylib", destination: "athena-pipeline-cache.dylib", targetScope: .notProtonPlugin),
            ],
            defaultEnv: ["WINEMSYNC": "1", "NOTPROTON_ATHENA_ENGINE": "1"],
            notProtonPlugin: primary,
            sharedPlugins: [shared]
        )
        try manifest.validate()

        // A shared descriptor may not reuse the primary's file name or id, and only the
        // notProtonPlugin strategy installs one.
        func sharing(_ extra: NotProtonPluginConfig, strategy: FixStrategyKind = .notProtonPlugin) -> GameManifest {
            GameManifest(
                id: "fh6-with-cache",
                title: "Forza Horizon 6",
                steamAppId: 2483190,
                executable: "forzahorizon6.exe",
                supportTier: .verified,
                graphicsBackend: "D3DMetal 4",
                summary: "FH6 + shared pipeline cache",
                strategy: strategy,
                notProtonPlugin: primary,
                sharedPlugins: [extra]
            )
        }
        let sameFile = NotProtonPluginConfig(
            fileName: "Athena-2483190.conf", pluginId: "NOTPROTON_ATHENA_OTHER", label: "Label",
            description: "Description", injectDylib: "athena-pipeline-cache.dylib"
        )
        let sameId = NotProtonPluginConfig(
            fileName: "athena-other.conf", pluginId: primary.pluginId, label: "Label",
            description: "Description", injectDylib: "athena-pipeline-cache.dylib"
        )
        func assertInvalid(_ candidate: GameManifest, _ expectedIssue: String, line: UInt = #line) {
            XCTAssertThrowsError(try candidate.validate(), line: line) { error in
                let issues = (error as? ManifestValidationError)?.issues ?? []
                XCTAssertTrue(issues.contains { $0.contains(expectedIssue) }, "\(issues)", line: line)
            }
        }
        assertInvalid(sharing(sameFile), "fileName 'Athena-2483190.conf' is used more than once")
        assertInvalid(sharing(sameId), "pluginId 'NOTPROTON_ATHENA_2483190' is used more than once")
        assertInvalid(sharing(shared, strategy: .declarative), "sharedPlugins requires the notProtonPlugin strategy")
        XCTAssertNoThrow(try sharing(shared).validate())

        XCTAssertEqual(
            SteamConfigManager.minimalLaunchOptions(for: manifest, useAthenaHook: true),
            "WINEMSYNC=1 NOTPROTON_ATHENA_2483190=1 NOTPROTON_ATHENA_PIPELINE_CACHE=1 NOTPROTON_ATHENA_ENGINE=1 %command%"
        )

        let fakeHome = tmpDir.appendingPathComponent("home-shared", isDirectory: true)
        try provisionNotProton(inHome: fakeHome, version: "1.3.1")
        try Data("DLL".utf8).write(to: runtimeDir.appendingPathComponent("athena-fh6-plugin.dll"))
        try Data("CACHE".utf8).write(to: runtimeDir.appendingPathComponent("athena-pipeline-cache.dylib"))

        let strategy = NotProtonPluginStrategy(home: fakeHome, runtimeDirectory: runtimeDir)
        let installation = InstalledGame(steamAppId: 2483190, name: manifest.title, installDirectory: gameDir)
        let installRes = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(installRes.succeeded, installRes.message)
        XCTAssertTrue(fileExists(strategy.installedConfURL(for: primary)))
        XCTAssertTrue(fileExists(strategy.installedConfURL(for: shared)))
        let installedStatus = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(installedStatus, .installed)

        // Removing the shared .conf flags .partiallyInstalled
        try FileManager.default.removeItem(at: strategy.installedConfURL(for: shared))
        let partialStatus = await strategy.status(for: manifest, installation: installation)
        if case .partiallyInstalled(let reason) = partialStatus {
            XCTAssertTrue(reason.contains("athena-pipeline-cache.conf"), reason)
        } else {
            XCTFail("Expected .partiallyInstalled when shared .conf missing, got \(partialStatus)")
        }

        // Restore cleans up both descriptors and unreferenced payloads
        let restoreRes = await strategy.restore(manifest: manifest, installation: installation)
        XCTAssertTrue(restoreRes.succeeded, restoreRes.message)
        XCTAssertFalse(fileExists(strategy.installedConfURL(for: primary)))
        XCTAssertFalse(fileExists(strategy.installedConfURL(for: shared)))
        XCTAssertFalse(fileExists(strategy.pluginsDirectory.appendingPathComponent("athena-fh6-plugin.dll")))
        XCTAssertFalse(fileExists(strategy.pluginsDirectory.appendingPathComponent("athena-pipeline-cache.dylib")))
        let finalStatus = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(finalStatus, .notInstalled)
    }

    // MARK: - Shared payload helpers

    func testPayloadSourceResolverPrefersTheRuntimeBuildThenTheCache() throws {
        let cacheDir = tmpDir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let resolver = PayloadSourceResolver(runtimeDirectory: runtimeDir, fallbackRuntimeDirectory: cacheDir)
        let payload = FilePayload(source: "hook.dylib", destination: "hook.dylib")
        let builtURL = runtimeDir.appendingPathComponent("hook.dylib")
        let cachedURL = cacheDir.appendingPathComponent("hook.dylib")

        // In neither place: nothing exists, and the runtime path names what is missing.
        XCTAssertNil(resolver.existingSourceURL(for: payload))
        XCTAssertEqual(resolver.sourceURL(for: payload), builtURL)

        // Only downloaded: the cache copy is used.
        try Data("cached".utf8).write(to: cachedURL)
        XCTAssertEqual(resolver.existingSourceURL(for: payload), cachedURL)
        XCTAssertEqual(resolver.sourceURL(for: payload), cachedURL)

        // Built locally as well: the runtime build wins.
        try Data("built".utf8).write(to: builtURL)
        XCTAssertEqual(resolver.existingSourceURL(for: payload), builtURL)
        XCTAssertEqual(resolver.sourceURL(for: payload), builtURL)

        // Without a cache directory only the runtime build counts.
        try FileManager.default.removeItem(at: builtURL)
        let buildOnlyResolver = PayloadSourceResolver(runtimeDirectory: runtimeDir)
        XCTAssertNil(buildOnlyResolver.existingSourceURL(for: payload))
    }

    func testPinnedChecksumComparisonIgnoresCaseAndPassesWhenNothingIsPinned() {
        let hash = String(repeating: "ab", count: 32)
        let pinned = FilePayload(source: "a", destination: "a", sha256: hash.uppercased())

        XCTAssertTrue(pinned.matchesPinnedChecksum(hash))
        XCTAssertTrue(pinned.matchesPinnedChecksum(hash.uppercased()))
        XCTAssertFalse(pinned.matchesPinnedChecksum(String(repeating: "cd", count: 32)))
        XCTAssertTrue(FilePayload(source: "a", destination: "a").matchesPinnedChecksum(hash))
    }

    func testOnlyAPluginPayloadHasADestinationWithoutAnInstalledGame() {
        let pluginsDir = tmpDir.appendingPathComponent("plugins", isDirectory: true)
        let manifest = pluginManifest(pluginConfig(injectDylib: "hook.dylib"))

        func destination(for scope: PayloadTargetScope, installation: InstalledGame?) -> URL? {
            RunnerStackStrategy.destinationURL(
                for: FilePayload(source: "hook.dylib", destination: "hook.dylib", targetScope: scope),
                manifest: manifest,
                installation: installation,
                notProtonLaunchersDirectory: tmpDir.appendingPathComponent("launchers", isDirectory: true),
                notProtonPluginsDirectory: pluginsDir
            )
        }

        XCTAssertEqual(
            destination(for: .notProtonPlugin, installation: nil),
            pluginsDir.appendingPathComponent("hook.dylib")
        )
        XCTAssertNil(destination(for: .gameDirectory, installation: nil))
        XCTAssertNil(destination(for: .notProtonRunner, installation: nil))
        XCTAssertNil(destination(for: .winePrefix, installation: nil))

        let installation = InstalledGame(steamAppId: 1, name: "Plugin Game", installDirectory: gameDir)
        XCTAssertEqual(
            destination(for: .gameDirectory, installation: installation),
            gameDir.appendingPathComponent("hook.dylib")
        )
        XCTAssertEqual(
            destination(for: .notProtonRunner, installation: installation),
            tmpDir.appendingPathComponent("launchers/1/runner/hook.dylib")
        )
    }
}
