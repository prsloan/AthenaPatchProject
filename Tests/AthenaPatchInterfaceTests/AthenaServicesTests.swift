// AthenaPatchInterfaceTests -- Shared composition root: location resolution, lenient catalog loading,
// and the cross-service use cases every frontend relies on.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class AthenaServicesTests: XCTestCase {
    private var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-services-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    private func makeDirectory(_ relativePath: String) throws -> URL {
        let url = tmpDir.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Root resolution

    func testResolveRootPrefersEnvironmentThenBundleThenWorkingDirectoryThenSharedData() throws {
        let bundleRoot = try makeDirectory("bundle")
        let cwdRoot = try makeDirectory("cwd")
        let sharedRoot = try makeDirectory("shared")
        let emptyDir = try makeDirectory("empty")
        for root in [bundleRoot, cwdRoot, sharedRoot] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("games", isDirectory: true),
                withIntermediateDirectories: true
            )
        }

        // 1. The environment override wins even when it does not contain games/.
        XCTAssertEqual(
            AthenaLocations.resolveRoot(
                environment: [AthenaLocations.rootEnvironmentKey: emptyDir.path],
                bundleResourceURL: bundleRoot,
                currentDirectory: cwdRoot,
                sharedDataDirectories: [sharedRoot]
            ).path,
            emptyDir.path
        )
        // 2. Bundle resources beat the working directory.
        XCTAssertEqual(
            AthenaLocations.resolveRoot(
                environment: [:],
                bundleResourceURL: bundleRoot,
                currentDirectory: cwdRoot,
                sharedDataDirectories: [sharedRoot]
            ).path,
            bundleRoot.path
        )
        // 3. A bundle without games/ (a bare SwiftPM executable) falls through to the working directory.
        XCTAssertEqual(
            AthenaLocations.resolveRoot(
                environment: [:],
                bundleResourceURL: emptyDir,
                currentDirectory: cwdRoot,
                sharedDataDirectories: [sharedRoot]
            ).path,
            cwdRoot.path
        )
        // 4. Then Homebrew-style shared data.
        XCTAssertEqual(
            AthenaLocations.resolveRoot(
                environment: [:],
                bundleResourceURL: nil,
                currentDirectory: emptyDir,
                sharedDataDirectories: [sharedRoot]
            ).path,
            sharedRoot.path
        )
    }

    func testLocationsDeriveEveryDirectoryFromOneRoot() {
        let root = URL(fileURLWithPath: "/opt/athena", isDirectory: true)
        let cache = URL(fileURLWithPath: "/tmp/cache", isDirectory: true)
        let locations = AthenaLocations(root: root, payloadCacheDirectory: cache)
        XCTAssertEqual(locations.gamesDirectory.path, "/opt/athena/games")
        XCTAssertEqual(locations.runtimeBuildDirectory.path, "/opt/athena/runtime/build")
        XCTAssertEqual(locations.legacyScriptsDirectory.path, "/opt/athena/legacy/fixes")
        XCTAssertEqual(locations.payloadCacheDirectory.path, "/tmp/cache")
    }

    func testLocateCLIExecutableReturnsNilRatherThanAGuessedPath() throws {
        let root = try makeDirectory("root")
        let binDir = try makeDirectory("bin")
        let locations = AthenaLocations(root: root, payloadCacheDirectory: tmpDir)

        XCTAssertNil(locations.locateCLIExecutable(
            mainExecutableURL: tmpDir.appendingPathComponent("AthenaPatchClient"),
            auxiliaryExecutableURL: nil,
            searchDirectories: [binDir]
        ))

        // A copy shipped beside the running app is preferred over a system-wide install.
        let embedded = tmpDir.appendingPathComponent("embedded-\(AthenaIdentity.cliName)")
        let systemWide = binDir.appendingPathComponent(AthenaIdentity.cliName)
        try Data("cli".utf8).write(to: embedded)
        try Data("cli".utf8).write(to: systemWide)
        XCTAssertEqual(
            locations.locateCLIExecutable(
                mainExecutableURL: tmpDir.appendingPathComponent("AthenaPatchClient"),
                auxiliaryExecutableURL: embedded,
                searchDirectories: [binDir]
            )?.path,
            embedded.path
        )

        // When the running process is the CLI itself, it schedules its own absolute path.
        let running = binDir.appendingPathComponent(AthenaIdentity.cliName)
        XCTAssertEqual(
            locations.locateCLIExecutable(
                mainExecutableURL: running,
                auxiliaryExecutableURL: embedded,
                searchDirectories: []
            )?.path,
            running.path
        )
    }

    // MARK: - Darwin user cache folder (MoltenVK shader cache)

    func testDarwinUserCacheDirectoryIsTheSystemFolderForTheRealHome() {
        let realHome = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        let system = URL(fileURLWithPath: "/var/folders/ab/cdef/C", isDirectory: true)

        XCTAssertEqual(
            AthenaIdentity.darwinUserCacheDirectory(home: realHome, realHome: realHome, systemDirectory: system),
            system
        )
        // The same home spelled differently is still the real home.
        XCTAssertEqual(
            AthenaIdentity.darwinUserCacheDirectory(
                home: URL(fileURLWithPath: "/Users/someone/./", isDirectory: true),
                realHome: realHome,
                systemDirectory: system
            ),
            system
        )
        // If the system cannot report the folder, the real home has none. It is not redirected.
        XCTAssertNil(AthenaIdentity.darwinUserCacheDirectory(home: realHome, realHome: realHome, systemDirectory: nil))

        // With the defaults, the real home resolves to exactly what the system reports.
        XCTAssertEqual(
            AthenaIdentity.darwinUserCacheDirectory(home: FileManager.default.homeDirectoryForCurrentUser)?.path,
            AthenaIdentity.systemDarwinUserCacheDirectory()?.path
        )
    }

    func testDarwinUserCacheDirectoryStaysInsideAScratchHome() throws {
        let home = try makeDirectory("home")
        let resolved = try XCTUnwrap(AthenaIdentity.darwinUserCacheDirectory(home: home))

        XCTAssertEqual(
            resolved.path,
            home.appendingPathComponent(AthenaIdentity.scratchDarwinUserCacheRelativePath, isDirectory: true).path
        )
        XCTAssertTrue(resolved.path.hasPrefix(home.path + "/"))
        XCTAssertNotEqual(
            resolved.standardizedFileURL.path,
            AthenaIdentity.systemDarwinUserCacheDirectory()?.standardizedFileURL.path
        )

        // A scratch home is redirected even when the system folder is unknown.
        XCTAssertEqual(
            AthenaIdentity.darwinUserCacheDirectory(home: home, systemDirectory: nil)?.path,
            resolved.path
        )
        // The ATHENA_PATCH_HOME override and the strategy's own default go through the same rule.
        let viaEnvironment = AthenaIdentity.homeDirectory(environment: ["ATHENA_PATCH_HOME": home.path])
        XCTAssertEqual(AthenaIdentity.darwinUserCacheDirectory(home: viaEnvironment)?.path, resolved.path)
        XCTAssertEqual(RunnerStackStrategy.defaultDarwinUserCacheDirectory(home: home)?.path, resolved.path)
    }

    func testWiredRunnerStackReadsTheShaderCacheFromTheScratchHome() throws {
        let home = try makeDirectory("home")
        let subpath = "highball/FlightSimulator2024.exe"
        let scratchCache = home
            .appendingPathComponent(AthenaIdentity.scratchDarwinUserCacheRelativePath, isDirectory: true)
            .appendingPathComponent(subpath, isDirectory: true)
        try FileManager.default.createDirectory(at: scratchCache, withIntermediateDirectories: true)
        try Data("cache-a".utf8).write(to: scratchCache.appendingPathComponent("moltenvk-test-hb5-01.bin"))
        try Data("cache-b".utf8).write(to: scratchCache.appendingPathComponent("moltenvk-test-hb5-02.bin"))

        let game = GameManifest(
            id: "msfs-2024",
            title: "Test Game",
            steamAppId: 2537590,
            executable: "FlightSimulator2024.exe",
            supportTier: SupportTier.allCases[0],
            graphicsBackend: "vkd3d-proton + MoltenVK",
            summary: "test",
            strategy: .runnerStack,
            runnerStack: RunnerStackConfig(
                materializePaths: [],
                moltenVKCacheFormat: "hb5",
                moltenVKCacheSubpath: subpath
            )
        )
        let locations = AthenaLocations(
            root: try makeDirectory("root"),
            payloadCacheDirectory: try makeDirectory("cache")
        )
        let services = AthenaServices(locations: locations, catalog: GameCatalog(manifests: [game]), home: home)
        let installation = InstalledGame(
            steamAppId: 2537590,
            name: "Test Game",
            installDirectory: try makeDirectory("game"),
            compatDataPrefix: try makeDirectory("pfx")
        )

        let inspection = services.runnerStack.inspect(manifest: game, installation: installation)

        // Exactly the two files staged in the scratch home, whatever the real cache holds.
        XCTAssertEqual(inspection.activeCacheFileCount, 2)
        XCTAssertEqual(inspection.moltenVKCacheDirectory, scratchCache.path)
    }

    // MARK: - Lenient catalog loading

    func testLoadSkippingInvalidKeepsValidManifestsAndReportsTheRest() throws {
        let gamesDir = try makeDirectory("games")
        let valid = """
        {
          "id": "valid-game", "title": "Valid Game", "steamAppId": 42, "executable": "Game.exe",
          "supportTier": "\(SupportTier.allCases[0].rawValue)", "graphicsBackend": "D3DMetal",
          "summary": "ok", "testedHardware": [], "strategy": "legacyScript",
          "legacyInstaller": "install-valid-game.sh", "payloads": [],
          "defaultEnv": {}, "hardwareRules": [], "tips": [], "credits": []
        }
        """
        try valid.write(to: gamesDir.appendingPathComponent("valid-game.json"), atomically: true, encoding: .utf8)
        try "{ not json".write(to: gamesDir.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)

        let result = GameCatalog.loadSkippingInvalid(from: gamesDir)
        XCTAssertEqual(result.catalog.manifests.map(\.id), ["valid-game"])
        XCTAssertEqual(result.issues.map(\.fileName), ["broken.json"])

        // The strict loader still refuses the directory outright.
        XCTAssertThrowsError(try GameCatalog.load(from: gamesDir))
    }

    func testLoadSkippingInvalidReportsAMissingDirectory() {
        let missing = tmpDir.appendingPathComponent("no-such-games", isDirectory: true)
        let result = GameCatalog.loadSkippingInvalid(from: missing)
        XCTAssertTrue(result.catalog.manifests.isEmpty)
        XCTAssertEqual(result.issues.count, 1)
        XCTAssertEqual(result.issues.first?.fileName, missing.path)
    }

    // MARK: - Steam launch options

    private func manifest(
        id: String = "msfs-2024",
        appId: UInt32? = 2537590,
        strategy: FixStrategyKind = .runnerStack,
        defaultEnv: [String: String] = [:],
        crashEngine: String? = nil
    ) -> GameManifest {
        GameManifest(
            id: id,
            title: "Test Game",
            steamAppId: appId,
            executable: "Game.exe",
            supportTier: SupportTier.allCases[0],
            graphicsBackend: "D3DMetal",
            summary: "test",
            strategy: strategy,
            defaultEnv: defaultEnv,
            crashEngine: crashEngine
        )
    }

    func testMinimalLaunchOptionsIncludesNotProtonPluginSwitchOnce() {
        let plugin = NotProtonPluginConfig(
            fileName: "athena-4150720.conf",
            pluginId: "NOTPROTON_ATHENA_4150720",
            label: "Test plugin",
            description: "test",
            patches: ["Game.exe/x86_64: 90 -> 90"]
        )
        func game(defaultEnv: [String: String]) -> GameManifest {
            GameManifest(
                id: "plugin-game",
                title: "Plugin Game",
                steamAppId: 4150720,
                executable: "Game.exe",
                supportTier: SupportTier.allCases[0],
                graphicsBackend: "D3DMetal",
                summary: "test",
                strategy: .notProtonPlugin,
                defaultEnv: defaultEnv,
                notProtonPlugin: plugin
            )
        }
        // The plugin's own switch is enough: Steam has to pass it before Wine starts.
        XCTAssertEqual(
            SteamConfigManager.minimalLaunchOptions(for: game(defaultEnv: [:])),
            "NOTPROTON_ATHENA_4150720=1 %command%"
        )
        // When the plugin id is also the per-game profile switch it must not be listed twice.
        XCTAssertEqual(
            SteamConfigManager.minimalLaunchOptions(for: game(defaultEnv: ["NOTPROTON_ATHENA_4150720": "1"])),
            "NOTPROTON_ATHENA_4150720=1 %command%"
        )
    }

    func testMinimalLaunchOptionsKeepsOnlyPreWineTokens() {
        let env: [String: String] = [
            "STEAM_DYLD_INSERT_LIBRARIES": "",
            "WINEMSYNC": "1",
            "NOTPROTON_MGF_ENGINE": "1",
            "NOTPROTON_ATHENA_2537590": "1",
            "D3DM_SUPPORT_DXR": "0",
            "MTL_HUD_ENABLED": "1",
        ]
        let game = manifest(defaultEnv: env)
        XCTAssertEqual(
            SteamConfigManager.minimalLaunchOptions(for: game, useAthenaHook: false),
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_ATHENA_2537590=1 NOTPROTON_MGF_ENGINE=1 %command%"
        )
        XCTAssertEqual(
            SteamConfigManager.minimalLaunchOptions(for: game, useAthenaHook: true),
            "STEAM_DYLD_INSERT_LIBRARIES=\"\" WINEMSYNC=1 NOTPROTON_ATHENA_2537590=1 NOTPROTON_ATHENA_ENGINE=1 %command%"
        )
        // A game with only in-process variables needs nothing in Steam.
        XCTAssertEqual(
            SteamConfigManager.minimalLaunchOptions(for: manifest(defaultEnv: ["MTL_HUD_ENABLED": "1"])),
            SteamConfigManager.launchCommandPlaceholder
        )
    }

    func testMigrateLaunchOptionsUpdatesSteamProfileAndPluginConfTogether() throws {
        let home = try makeDirectory("home")
        let steamRoot = home.appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
        let userConfigDir = steamRoot.appendingPathComponent("userdata/1/config", isDirectory: true)
        try FileManager.default.createDirectory(at: userConfigDir, withIntermediateDirectories: true)
        let notProton = home.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        try FileManager.default.createDirectory(at: notProton, withIntermediateDirectories: true)
        try Data("host".utf8).write(to: notProton.appendingPathComponent("plugin-host.dylib"))
        try Data("1.3.0\n".utf8).write(to: notProton.appendingPathComponent("dylib.version"))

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
        \t\t\t\t\t"2537590"
        \t\t\t\t\t{
        \t\t\t\t\t\t"LaunchOptions"\t\t"WINEMSYNC=1 MTL_HUD_ENABLED=1 %command%"
        \t\t\t\t\t}
        \t\t\t\t}
        \t\t\t}
        \t\t}
        \t}
        }
        """
        let localConfigURL = userConfigDir.appendingPathComponent("localconfig.vdf")
        try localConfig.write(to: localConfigURL, atomically: true, encoding: .utf8)

        let game = manifest(defaultEnv: ["NOTPROTON_ATHENA_2537590": "1", "WINEMSYNC": "1"])
        let locations = AthenaLocations(
            root: try makeDirectory("root"),
            payloadCacheDirectory: try makeDirectory("cache")
        )
        let wired = AthenaServices(locations: locations, catalog: GameCatalog(manifests: [game]), home: home)
        // Same wiring, but never consult the real machine for a running Steam process.
        let services = AthenaServices(
            locations: wired.locations,
            engine: wired.engine,
            steamConfig: SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { false }),
            hookManager: wired.hookManager,
            payloadRepository: wired.payloadRepository,
            updateAgent: wired.updateAgent,
            runnerStack: wired.runnerStack,
            readinessChecker: wired.readinessChecker
        )
        let hardware = HardwareProfile(
            chipBrand: "Apple M4", chipFamily: .m4, macOSMajor: 15, macOSMinor: 0, logicalCores: 10, memoryGB: 32
        )
        let entry = LibraryEntry(
            manifest: game,
            installation: InstalledGame(steamAppId: 2537590, name: "Test Game", installDirectory: tmpDir),
            fixStatus: .installed,
            activeProfile: nil,
            recommendedProfile: HardwarePresetResolver().resolve(for: game, hardware: hardware)
        )

        let result = try services.migrateLaunchOptions(for: entry)

        // 1. Steam keeps the pre-Wine token and gains the per-game activation token before %command%.
        XCTAssertEqual(result.importedKeys, ["MTL_HUD_ENABLED"])
        XCTAssertEqual(result.trimmedLaunchOptions, "WINEMSYNC=1 NOTPROTON_ATHENA_2537590=1 %command%")
        XCTAssertTrue(try String(contentsOf: localConfigURL, encoding: .utf8).contains("NOTPROTON_ATHENA_2537590=1 %command%"))

        // 2. The in-process variable now lives in the .env profile.
        let profile = try XCTUnwrap(services.engine.profileStore.loadProfile(for: 2537590))
        XCTAssertEqual(profile.values["MTL_HUD_ENABLED"], "1")

        // 3. The NotProton per-game plugin conf was regenerated from that profile in the same call.
        let conf = try String(contentsOf: services.hookManager.installedProfileConfURL(for: 2537590), encoding: .utf8)
        XCTAssertTrue(conf.contains("env = MTL_HUD_ENABLED=1"), conf)
    }

    func testMigrateLaunchOptionsRejectsGamesWithoutASteamAppId() throws {
        let game = manifest(id: "no-steam", appId: nil, strategy: .notProtonPlugin)
        let services = AthenaServices(
            locations: AthenaLocations(root: tmpDir, payloadCacheDirectory: tmpDir),
            catalog: GameCatalog(manifests: [game]),
            home: try makeDirectory("home")
        )
        let hardware = HardwareProfile(
            chipBrand: "Apple M4", chipFamily: .m4, macOSMajor: 15, macOSMinor: 0, logicalCores: 10, memoryGB: 32
        )
        let entry = LibraryEntry(
            manifest: game,
            installation: nil,
            fixStatus: .unowned,
            activeProfile: nil,
            recommendedProfile: HardwarePresetResolver().resolve(for: game, hardware: hardware)
        )
        XCTAssertThrowsError(try services.migrateLaunchOptions(for: entry)) { error in
            XCTAssertEqual(error as? AthenaServicesError, .missingSteamAppId(gameId: "no-steam"))
        }
    }

    func testApplyMinimalLaunchOptionsRejectsGamesWithoutASteamAppId() throws {
        let game = manifest(id: "no-steam", appId: nil, defaultEnv: ["WINEMSYNC": "1"])
        let services = AthenaServices(
            locations: AthenaLocations(root: tmpDir, payloadCacheDirectory: tmpDir),
            catalog: GameCatalog(manifests: [game]),
            home: try makeDirectory("home")
        )
        XCTAssertThrowsError(try services.applyMinimalLaunchOptions(for: game)) { error in
            XCTAssertEqual(error as? AthenaServicesError, .missingSteamAppId(gameId: "no-steam"))
        }
        XCTAssertEqual(
            services.launchOptionsReport(for: game),
            LaunchOptionsReport(status: .notRequired, activatesRuntimeHook: false)
        )
    }

    // MARK: - Crash file diagnosis

    func testDiagnoseFileFallsBackToAnUnmatchedDiagnosisAndThrowsForUnreadableFiles() throws {
        let log = tmpDir.appendingPathComponent("mystery.log")
        try "nothing recognisable in here".write(to: log, atomically: true, encoding: .utf8)
        let engine = CrashDiagnosticEngine.default()

        let diagnosis = try engine.diagnoseFile(at: log, for: manifest(crashEngine: "ForzaTech"))
        XCTAssertEqual(diagnosis.engineName, "ForzaTech")
        XCTAssertTrue(diagnosis.headline.contains("mystery.log"))
        XCTAssertEqual(diagnosis.details["file"], "mystery.log")

        XCTAssertThrowsError(
            try engine.diagnoseFile(at: tmpDir.appendingPathComponent("missing.log"), for: manifest())
        )
    }

    // MARK: - Background update checker

    func testEnableBackgroundUpdateCheckerSchedulesTheGivenExecutableAndRoot() async throws {
        let home = try makeDirectory("home")
        let root = try makeDirectory("root")
        let services = AthenaServices(
            locations: AthenaLocations(root: root, payloadCacheDirectory: tmpDir),
            catalog: GameCatalog(manifests: []),
            home: home
        )
        let cli = URL(fileURLWithPath: "/opt/homebrew/bin/athena-patch")

        let result = try await services.enableBackgroundUpdateChecker(cliExecutable: cli, loadWithLaunchctl: false)
        XCTAssertTrue(result.succeeded, result.message)

        let data = try Data(contentsOf: services.updateAgent.plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["ProgramArguments"] as? [String], [cli.path, "check-updates", "--json"])
        let environment = try XCTUnwrap(plist["EnvironmentVariables"] as? [String: String])
        XCTAssertEqual(environment[AthenaLocations.rootEnvironmentKey], root.path)
    }

    func testUpdateAgentRefusesAppTranslocationPaths() async throws {
        let home = try makeDirectory("home")
        let agent = UpdateAgentManager(home: home)
        let translocated = "/private/var/folders/ab/T/AppTranslocation/1234/d/Athena Patch Client.app/Contents/MacOS/athena-patch"

        let result = try await agent.enable(cliExecutablePath: translocated, loadWithLaunchctl: false)

        XCTAssertFalse(result.succeeded)
        XCTAssertFalse(agent.status().isEnabled, "no LaunchAgent may be written for a translocated path")
    }

    // MARK: - Version single source of truth

    func testLibraryVersionMatchesVERSIONFile() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fileVersion = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(
            AthenaIdentity.version,
            fileVersion,
            "AthenaIdentity.version must be bumped together with the VERSION file"
        )
    }
}
