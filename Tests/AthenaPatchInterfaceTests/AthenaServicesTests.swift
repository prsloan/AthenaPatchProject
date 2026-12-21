// AthenaPatchInterfaceTests -- Shared composition root: location resolution, lenient catalog loading,
// and the cross-service use cases every frontend relies on.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

/// Serves canned responses and records every URL it is asked for.
private final class RecordingHTTPFetcher: HTTPFetching, @unchecked Sendable {
    private let lock = NSLock()
    private let responses: [String: Data]
    private var recorded: [String] = []

    init(responses: [String: Data] = [:]) {
        self.responses = responses
    }

    var requestedURLs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func fetchData(from url: URL) async throws -> Data {
        lock.withLock { recorded.append(url.absoluteString) }
        guard let data = responses[url.absoluteString] else {
            throw PayloadRepositoryError.httpStatus(statusCode: 404, url: url.absoluteString)
        }
        return data
    }
}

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

    // MARK: - Downloading what an operation needs

    private static let releaseBase = "https://example.test/releases/"
    private static let releaseIndexURL = URL(string: releaseBase + "payloads-manifest.json")!

    /// A release that carries `files`, as the responses a `RecordingHTTPFetcher` should serve.
    private func releaseResponses(_ files: [String: Data]) throws -> [String: Data] {
        let index = PayloadIndex(
            version: "0.2.1",
            releaseTag: "v0.2.1",
            artifacts: files.reduce(into: [:]) { artifacts, file in
                artifacts[file.key] = PayloadArtifact(
                    fileName: file.key,
                    url: Self.releaseBase + file.key,
                    sha256: PayloadRepository.sha256Hex(of: file.value),
                    sizeBytes: file.value.count
                )
            }
        )
        var responses = [Self.releaseIndexURL.absoluteString: try JSONEncoder().encode(index)]
        for (name, data) in files { responses[Self.releaseBase + name] = data }
        return responses
    }

    /// The live wiring against a scratch home, downloading through `http` instead of the network.
    private func services(
        catalog: [GameManifest],
        home: URL,
        http: RecordingHTTPFetcher,
        isSteamRunning: @escaping @Sendable () -> Bool = { false }
    ) throws -> AthenaServices {
        let locations = AthenaLocations(
            root: try makeDirectory("root"),
            payloadCacheDirectory: try makeDirectory("cache")
        )
        let wired = AthenaServices(locations: locations, catalog: GameCatalog(manifests: catalog), home: home)
        let steamRoot = home.appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
        return AthenaServices(
            locations: wired.locations,
            engine: wired.engine,
            steamConfig: SteamConfigManager(steamRoot: steamRoot, isSteamRunning: isSteamRunning),
            hookManager: wired.hookManager,
            payloadRepository: PayloadRepository(
                localBuildDirectory: locations.runtimeBuildDirectory,
                cacheDirectory: locations.payloadCacheDirectory,
                indexURL: Self.releaseIndexURL,
                http: http
            ),
            updateAgent: wired.updateAgent,
            runnerStack: wired.runnerStack,
            readinessChecker: wired.readinessChecker,
            home: home
        )
    }

    private func writeLocalConfig(in home: URL, appId: UInt32, launchOptions: String) throws -> URL {
        let configDir = home.appendingPathComponent("Library/Application Support/Steam/userdata/12345/config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let url = configDir.appendingPathComponent("localconfig.vdf")
        let escaped = launchOptions.replacingOccurrences(of: "\"", with: "\\\"")
        let vdf = """
        "UserLocalConfigStore"
        {
            "Software"
            {
                "Valve"
                {
                    "Steam"
                    {
                        "apps"
                        {
                            "\(appId)"
                            {
                                "LaunchOptions"\t\t"\(escaped)"
                            }
                        }
                    }
                }
            }
        }
        """
        try Data(vdf.utf8).write(to: url)
        return url
    }

    private func declarativeGame(payloadSource: String = "proxy.dll") -> GameManifest {
        GameManifest(
            id: "test-game",
            title: "Test Game",
            steamAppId: nil,
            executable: "game.exe",
            supportTier: .testing,
            graphicsBackend: "D3DMetal",
            summary: "Fixture",
            strategy: .declarative,
            payloads: [FilePayload(source: payloadSource, destination: "d3d12.dll")]
        )
    }

    private func entry(for game: GameManifest, installedAt directory: URL?) -> LibraryEntry {
        let hardware = HardwareProfile(
            chipBrand: "Apple M4", chipFamily: .m4, macOSMajor: 15, macOSMinor: 0, logicalCores: 10, memoryGB: 32
        )
        return LibraryEntry(
            manifest: game,
            installation: directory.map { InstalledGame(steamAppId: 1, name: game.title, installDirectory: $0) },
            fixStatus: directory == nil ? .unowned : .notInstalled,
            activeProfile: nil,
            recommendedProfile: HardwarePresetResolver().resolve(for: game, hardware: hardware)
        )
    }

    /// A NotProton that can load plugins, at `version`.
    private func makeNotProton(in home: URL, version: String) throws -> URL {
        let notProton = home.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        try FileManager.default.createDirectory(at: notProton, withIntermediateDirectories: true)
        try Data("host".utf8).write(to: notProton.appendingPathComponent("plugin-host.dylib"))
        try Data("\(version)\n".utf8).write(to: notProton.appendingPathComponent("dylib.version"))
        return notProton
    }

    func testApplyRecommendedDownloadsAMissingPayloadThenInstallsAndWorksOfflineAfterwards() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        let payload = Data("RELEASE-PROXY".utf8)
        let game = declarativeGame()
        let http = RecordingHTTPFetcher(responses: try releaseResponses(["proxy.dll": payload]))
        let services = try services(catalog: [game], home: home, http: http)
        let entry = entry(for: game, installedAt: gameDir)

        let first = try await services.applyRecommended(for: entry)
        XCTAssertTrue(first.succeeded, first.message)
        XCTAssertTrue(first.message.hasPrefix("Downloaded proxy.dll. "), first.message)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll")), payload)
        XCTAssertEqual(http.requestedURLs, [Self.releaseIndexURL.absoluteString, Self.releaseBase + "proxy.dll"])

        // The payload is here now: applying again asks the network for nothing.
        let second = try await services.applyRecommended(for: entry)
        XCTAssertTrue(second.succeeded, second.message)
        XCTAssertFalse(second.message.contains("Downloaded"), second.message)
        XCTAssertEqual(http.requestedURLs.count, 2)
    }

    func testApplyRecommendedExplainsAFailedDownloadAndLeavesTheGameAlone() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        let game = declarativeGame()
        // Nothing is served, as when the Mac is offline.
        let services = try services(catalog: [game], home: home, http: RecordingHTTPFetcher())

        do {
            _ = try await services.applyRecommended(for: entry(for: game, installedAt: gameDir))
            XCTFail("Expected the download failure to be thrown")
        } catch let error as AthenaServicesError {
            guard case .payloadDownloadFailed(let subject, let payloads, let reason) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(subject, "Test Game")
            XCTAssertEqual(payloads, ["proxy.dll"])
            XCTAssertTrue(reason.contains("404"), reason)
            XCTAssertEqual(
                error.errorDescription,
                "Test Game needs proxy.dll, which is not on this Mac yet, and the download failed: \(reason) Check your internet connection and try again."
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: gameDir.appendingPathComponent("d3d12.dll").path))
    }

    func testApplyRecommendedSaysWhenTheReleaseDoesNotCarryThePayload() async throws {
        let home = try makeDirectory("home")
        let game = declarativeGame(payloadSource: "newer-than-the-release.dll")
        let http = RecordingHTTPFetcher(responses: try releaseResponses(["proxy.dll": Data("X".utf8)]))
        let services = try services(catalog: [game], home: home, http: http)

        do {
            _ = try await services.applyRecommended(for: entry(for: game, installedAt: try makeDirectory("game")))
            XCTFail("Expected an error")
        } catch let error as AthenaServicesError {
            XCTAssertEqual(
                error,
                .payloadsNotInRelease(subject: "Test Game", payloads: ["newer-than-the-release.dll"])
            )
            XCTAssertEqual(
                error.errorDescription,
                "Test Game needs newer-than-the-release.dll, which the latest Athena Patch release does not include. Update Athena Patch and try again, or build it from a source checkout."
            )
        }
    }

    func testApplyRecommendedDownloadsNothingForAGameThatIsNotInstalled() async throws {
        let game = declarativeGame()
        let http = RecordingHTTPFetcher()
        let services = try services(catalog: [game], home: try makeDirectory("home"), http: http)

        let result = try await services.applyRecommended(for: entry(for: game, installedAt: nil))
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.message, "Test Game is not installed.")
        XCTAssertEqual(http.requestedURLs, [])
    }

    func testInstallOrUpdateHookDownloadsTheHookWhenItIsNotOnThisMac() async throws {
        let home = try makeDirectory("home")
        let notProton = try makeNotProton(in: home, version: "1.3.0")
        let hook = Data("RELEASE-HOOK".utf8)
        let http = RecordingHTTPFetcher(responses: try releaseResponses([AthenaHookManager.dylibName: hook]))
        let services = try services(catalog: [], home: home, http: http)
        XCTAssertTrue(services.hookManager.needsSourceDownload)

        let result = try await services.installOrUpdateHook()
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertTrue(result.message.hasPrefix("Downloaded \(AthenaHookManager.dylibName). "), result.message)
        XCTAssertEqual(
            try Data(contentsOf: notProton.appendingPathComponent("plugins/\(AthenaHookManager.dylibName)")),
            hook
        )

        // Installed from the cached copy from now on.
        XCTAssertFalse(services.hookManager.needsSourceDownload)
        let again = try await services.installOrUpdateHook()
        XCTAssertTrue(again.succeeded, again.message)
        XCTAssertEqual(http.requestedURLs.count, 2)
    }

    func testInstallOrUpdateHookDownloadsNothingWhenNotProtonCannotLoadIt() async throws {
        let home = try makeDirectory("home")
        _ = try makeNotProton(in: home, version: "1.2.9")
        let http = RecordingHTTPFetcher(
            responses: try releaseResponses([AthenaHookManager.dylibName: Data("RELEASE-HOOK".utf8)])
        )
        let services = try services(catalog: [], home: home, http: http)
        XCTAssertFalse(services.hookManager.needsSourceDownload)

        let result = try await services.installOrUpdateHook()
        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.message.contains("1.3.0"), result.message)
        XCTAssertEqual(http.requestedURLs, [])
    }

    func testInstallOrUpdateHookExplainsAFailedDownload() async throws {
        let home = try makeDirectory("home")
        _ = try makeNotProton(in: home, version: "1.3.0")
        let services = try services(catalog: [], home: home, http: RecordingHTTPFetcher())

        do {
            _ = try await services.installOrUpdateHook()
            XCTFail("Expected the download failure to be thrown")
        } catch let error as AthenaServicesError {
            guard case .payloadDownloadFailed(let subject, let payloads, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(subject, "The Athena hook")
            XCTAssertEqual(payloads, [AthenaHookManager.dylibName])
        }
    }

    func testEnsureHookInstalledIfReadyInstallsMissingHookAndNoOpsWhenCurrent() async throws {
        let home = try makeDirectory("home")
        let notProton = try makeNotProton(in: home, version: "1.3.0")
        let hook = Data("RELEASE-HOOK".utf8)
        let http = RecordingHTTPFetcher(responses: try releaseResponses([AthenaHookManager.dylibName: hook]))
        let services = try services(catalog: [], home: home, http: http)

        let first = try await services.ensureHookInstalledIfReady()
        XCTAssertNotNil(first)
        XCTAssertTrue(first?.succeeded == true)
        XCTAssertEqual(
            try Data(contentsOf: notProton.appendingPathComponent("plugins/\(AthenaHookManager.dylibName)")),
            hook
        )
        XCTAssertEqual(http.requestedURLs.count, 2)

        // Already up to date: no disk writes, no network requests.
        let second = try await services.ensureHookInstalledIfReady()
        XCTAssertNil(second)
        XCTAssertEqual(http.requestedURLs.count, 2)
    }

    func testEnsureHookInstalledIfReadyReturnsNilWhenNotProtonCannotLoadIt() async throws {
        let home = try makeDirectory("home")
        _ = try makeNotProton(in: home, version: "1.2.9")
        let http = RecordingHTTPFetcher(
            responses: try releaseResponses([AthenaHookManager.dylibName: Data("RELEASE-HOOK".utf8)])
        )
        let services = try services(catalog: [], home: home, http: http)

        let result = try await services.ensureHookInstalledIfReady()
        XCTAssertNil(result)
        XCTAssertEqual(http.requestedURLs, [])
    }

    func testApplyRecommendedInstallsHookAndConfiguresLaunchOptionsWhenSteamClosed() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        let notProton = try makeNotProton(in: home, version: "1.3.0")
        let vdfURL = try writeLocalConfig(in: home, appId: 4517540, launchOptions: "")

        let proxy = Data("RELEASE-PROXY".utf8)
        let hook = Data("RELEASE-HOOK".utf8)
        let game = GameManifest(
            id: "aot3-test",
            title: "AOT3 Test",
            steamAppId: 4517540,
            executable: "game.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal",
            summary: "Fixture",
            strategy: .declarative,
            payloads: [FilePayload(source: "proxy.dll", destination: "d3d12.dll")],
            defaultEnv: [
                "WINEMSYNC": "1",
                "NOTPROTON_ATHENA_ENGINE": "1",
                "D3DM_ENABLE_METALFX": "1",
            ]
        )
        let http = RecordingHTTPFetcher(responses: try releaseResponses([
            "proxy.dll": proxy,
            AthenaHookManager.dylibName: hook,
        ]))
        let services = try services(catalog: [game], home: home, http: http, isSteamRunning: { false })
        let entry = entry(for: game, installedAt: gameDir)

        let result = try await services.applyRecommended(for: entry)
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertTrue(result.warnings.isEmpty, "Unexpected warnings: \(result.warnings)")
        XCTAssertTrue(result.message.contains("Installed Athena runtime hook."), result.message)
        XCTAssertTrue(result.message.contains("Configured Steam Launch Options."), result.message)

        // Hook, game payload, and minimal Steam Launch Options are all in place.
        XCTAssertEqual(try Data(contentsOf: notProton.appendingPathComponent("plugins/\(AthenaHookManager.dylibName)")), hook)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll")), proxy)
        let updatedVDF = try String(contentsOf: vdfURL, encoding: .utf8)
        let expectedLine = "WINEMSYNC=1 NOTPROTON_ATHENA_ENGINE=1 %command%"
        XCTAssertTrue(updatedVDF.contains(expectedLine), updatedVDF)
        XCTAssertEqual(
            services.launchOptionsReport(for: game).status,
            .configured(current: expectedLine, recommended: expectedLine)
        )
    }

    func testApplyRecommendedWarnsWhenSteamIsRunningAndLaunchOptionsAreMissing() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        let notProton = try makeNotProton(in: home, version: "1.3.0")
        let vdfURL = try writeLocalConfig(in: home, appId: 4517540, launchOptions: "")

        let proxy = Data("RELEASE-PROXY".utf8)
        let hook = Data("RELEASE-HOOK".utf8)
        let game = GameManifest(
            id: "aot3-test",
            title: "AOT3 Test",
            steamAppId: 4517540,
            executable: "game.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal",
            summary: "Fixture",
            strategy: .declarative,
            payloads: [FilePayload(source: "proxy.dll", destination: "d3d12.dll")],
            defaultEnv: [
                "WINEMSYNC": "1",
                "NOTPROTON_ATHENA_ENGINE": "1",
            ]
        )
        let http = RecordingHTTPFetcher(responses: try releaseResponses([
            "proxy.dll": proxy,
            AthenaHookManager.dylibName: hook,
        ]))
        let services = try services(catalog: [game], home: home, http: http, isSteamRunning: { true })
        let entry = entry(for: game, installedAt: gameDir)

        let result = try await services.applyRecommended(for: entry)
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertEqual(try Data(contentsOf: notProton.appendingPathComponent("plugins/\(AthenaHookManager.dylibName)")), hook)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll")), proxy)

        // Steam is open: localconfig.vdf stays untouched and a clear warning is surfaced.
        XCTAssertEqual(result.warnings.count, 1, "Expected 1 warning, got \(result.warnings)")
        XCTAssertTrue(result.warnings[0].contains("Steam is running"), result.warnings[0])
        XCTAssertTrue(result.warnings[0].contains("NOTPROTON_ATHENA_ENGINE=1"), result.warnings[0])
        let vdfAfter = try String(contentsOf: vdfURL, encoding: .utf8)
        XCTAssertFalse(vdfAfter.contains("NOTPROTON_ATHENA_ENGINE=1"), vdfAfter)
    }

    func testApplyRecommendedDoesNotWarnWhenSteamIsRunningAndLaunchOptionsAlreadySet() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        _ = try makeNotProton(in: home, version: "1.3.0")
        _ = try writeLocalConfig(in: home, appId: 4517540, launchOptions: "WINEMSYNC=1 NOTPROTON_ATHENA_ENGINE=1 %command%")

        let proxy = Data("RELEASE-PROXY".utf8)
        let hook = Data("RELEASE-HOOK".utf8)
        let game = GameManifest(
            id: "aot3-test",
            title: "AOT3 Test",
            steamAppId: 4517540,
            executable: "game.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal",
            summary: "Fixture",
            strategy: .declarative,
            payloads: [FilePayload(source: "proxy.dll", destination: "d3d12.dll")],
            defaultEnv: [
                "WINEMSYNC": "1",
                "NOTPROTON_ATHENA_ENGINE": "1",
            ]
        )
        let http = RecordingHTTPFetcher(responses: try releaseResponses([
            "proxy.dll": proxy,
            AthenaHookManager.dylibName: hook,
        ]))
        let services = try services(catalog: [game], home: home, http: http, isSteamRunning: { true })
        let entry = entry(for: game, installedAt: gameDir)

        let result = try await services.applyRecommended(for: entry)
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertTrue(result.warnings.isEmpty, "Unexpected warnings when Launch Options already set: \(result.warnings)")
    }

    // MARK: - Setup around the game's files (hook, NotProton, Steam Launch Options)

    private static let hookGameAppId: UInt32 = 4517540
    private static let hookGameLine = "WINEMSYNC=1 NOTPROTON_ATHENA_ENGINE=1 %command%"

    /// A game whose profile only loads through the runtime hook.
    private func hookGame() -> GameManifest {
        GameManifest(
            id: "hook-game",
            title: "Hook Game",
            steamAppId: Self.hookGameAppId,
            executable: "game.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal",
            summary: "Fixture",
            strategy: .declarative,
            payloads: [FilePayload(source: "proxy.dll", destination: "d3d12.dll")],
            defaultEnv: ["WINEMSYNC": "1", "NOTPROTON_ATHENA_ENGINE": "1"]
        )
    }

    /// The entry as the library reports it once the game's files are patched.
    private func patchedEntry(for game: GameManifest, installedAt directory: URL) -> LibraryEntry {
        let unpatched = entry(for: game, installedAt: directory)
        return LibraryEntry(
            manifest: unpatched.manifest,
            installation: unpatched.installation,
            fixStatus: .installed,
            activeProfile: unpatched.activeProfile,
            recommendedProfile: unpatched.recommendedProfile
        )
    }

    private func launchOptionsLine(in vdfURL: URL) throws -> String {
        let text = try String(contentsOf: vdfURL, encoding: .utf8)
        return text.split(separator: "\n").first { $0.contains("\"LaunchOptions\"") }
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    func testApplyRecommendedStillPatchesTheGameWhenTheHookCannotBeDownloaded() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        let notProton = try makeNotProton(in: home, version: "1.3.0")
        let vdfURL = try writeLocalConfig(in: home, appId: Self.hookGameAppId, launchOptions: "")
        let game = hookGame()
        // The release serves the game's payload but not the hook.
        let http = RecordingHTTPFetcher(responses: try releaseResponses(["proxy.dll": Data("PROXY".utf8)]))
        let services = try services(catalog: [game], home: home, http: http)

        let result = try await services.applyRecommended(for: entry(for: game, installedAt: gameDir))

        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll")), Data("PROXY".utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: notProton.appendingPathComponent("plugins/\(AthenaHookManager.dylibName)").path)
        )
        XCTAssertEqual(result.warnings.count, 1, "\(result.warnings)")
        XCTAssertTrue(result.warnings[0].contains("The Athena runtime hook was not installed"), result.warnings[0])
        XCTAssertFalse(result.message.contains("Athena runtime hook"), result.message)

        // Launch Options still get Athena's token, so nothing is left to redo once the hook arrives.
        let line = try launchOptionsLine(in: vdfURL)
        XCTAssertTrue(line.contains(Self.hookGameLine), line)
        XCTAssertEqual(services.setupIssues(for: patchedEntry(for: game, installedAt: gameDir)), [.hookNotInstalled])
    }

    func testEnsureHookInstalledIfReadyLeavesADifferentInstalledHookAlone() async throws {
        let home = try makeDirectory("home")
        let notProton = try makeNotProton(in: home, version: "1.3.0")
        let plugins = notProton.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
        let http = RecordingHTTPFetcher()
        let services = try services(catalog: [], home: home, http: http)
        // A locally built hook is installed; the download cache holds a different, older build.
        let installed = plugins.appendingPathComponent(AthenaHookManager.dylibName)
        try Data("NEWER-LOCAL-BUILD".utf8).write(to: installed)
        try Data(AthenaHookManager.renderPluginConf().utf8)
            .write(to: plugins.appendingPathComponent(AthenaHookManager.confName))
        try Data("OLDER-RELEASE-BUILD".utf8)
            .write(to: services.locations.payloadCacheDirectory.appendingPathComponent(AthenaHookManager.dylibName))
        guard case .updateAvailable = services.hookManager.status() else {
            return XCTFail("Expected updateAvailable, got \(services.hookManager.status())")
        }

        // Nobody asked for a change, so launch must not swap the hook.
        let unasked = try await services.ensureHookInstalledIfReady()
        XCTAssertNil(unasked)
        XCTAssertEqual(try Data(contentsOf: installed), Data("NEWER-LOCAL-BUILD".utf8))
        XCTAssertEqual(http.requestedURLs, [])

        // Asking for it still works.
        let asked = try await services.installOrUpdateHook()
        XCTAssertTrue(asked.succeeded, asked.message)
        XCTAssertEqual(try Data(contentsOf: installed), Data("OLDER-RELEASE-BUILD".utf8))
    }

    /// A hook with an older build installed and a different build in the download cache.
    private func servicesWithCachedHookUpdate(
        http: RecordingHTTPFetcher
    ) throws -> (services: AthenaServices, installed: URL) {
        let home = try makeDirectory("home")
        let notProton = try makeNotProton(in: home, version: "1.3.0")
        let plugins = notProton.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
        let services = try services(catalog: [], home: home, http: http)
        let installed = plugins.appendingPathComponent(AthenaHookManager.dylibName)
        try Data("INSTALLED-HOOK".utf8).write(to: installed)
        try Data(AthenaHookManager.renderPluginConf().utf8)
            .write(to: plugins.appendingPathComponent(AthenaHookManager.confName))
        try Data("CACHED-HOOK".utf8)
            .write(to: services.locations.payloadCacheDirectory.appendingPathComponent(AthenaHookManager.dylibName))
        return (services, installed)
    }

    func testRefreshingTheHookFallsBackToTheCopyOnThisMacWhenTheReleaseIsUnreachable() async throws {
        // Every request fails, as it does offline.
        let http = RecordingHTTPFetcher()
        let (services, installed) = try servicesWithCachedHookUpdate(http: http)

        let result = try await services.installOrUpdateHook(refreshFromRelease: true)
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertEqual(try Data(contentsOf: installed), Data("CACHED-HOOK".utf8))
        XCTAssertFalse(http.requestedURLs.isEmpty, "The release should have been asked first")
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(result.warnings[0].contains("copy already on this Mac"), result.warnings[0])
    }

    func testRefreshingTheHookInstallsTheReleaseBuildWhenItCanBeReached() async throws {
        let releaseHook = Data("RELEASE-HOOK".utf8)
        let http = RecordingHTTPFetcher(responses: try releaseResponses([AthenaHookManager.dylibName: releaseHook]))
        let (services, installed) = try servicesWithCachedHookUpdate(http: http)

        let result = try await services.installOrUpdateHook(refreshFromRelease: true)
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertEqual(try Data(contentsOf: installed), releaseHook)
        XCTAssertEqual(result.warnings, [])
    }

    func testOutdatedNotProtonIsReportedEvenWithAHookFileInPlace() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        let notProton = try makeNotProton(in: home, version: "1.2.9")
        let plugins = notProton.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
        try Data("HOOK".utf8).write(to: plugins.appendingPathComponent(AthenaHookManager.dylibName))
        let vdfURL = try writeLocalConfig(in: home, appId: Self.hookGameAppId, launchOptions: "")
        let game = hookGame()
        let http = RecordingHTTPFetcher(responses: try releaseResponses(["proxy.dll": Data("PROXY".utf8)]))
        let services = try services(catalog: [game], home: home, http: http)
        XCTAssertEqual(services.hookManager.status(), .notProtonOutdated(installedVersion: "1.2.9", hookInstalled: true))

        let result = try await services.applyRecommended(for: entry(for: game, installedAt: gameDir))

        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertEqual(result.warnings.count, 1, "\(result.warnings)")
        XCTAssertTrue(result.warnings[0].contains("NotProton 1.2.9 is installed"), result.warnings[0])
        XCTAssertTrue(try launchOptionsLine(in: vdfURL).contains(Self.hookGameLine))

        let issues = services.setupIssues(for: patchedEntry(for: game, installedAt: gameDir))
        guard issues.count == 1, case .notProtonNotReady(let reason) = issues[0] else {
            return XCTFail("Expected only notProtonNotReady, got \(issues)")
        }
        XCTAssertTrue(reason.contains("Update NotProton"), reason)
        XCTAssertFalse(issues[0].canBeFinishedAutomatically)
        // Nothing to finish for a game that is not patched yet.
        XCTAssertEqual(services.setupIssues(for: entry(for: game, installedAt: gameDir)), [])
    }

    func testLaunchOptionsCarryTheLegacyTokenOnlyWhereMacGameFixIsTheInstalledHook() async throws {
        let game = hookGame()
        for (label, legacyInstalled, expectedToken) in [
            ("no hook at all", false, "NOTPROTON_ATHENA_ENGINE=1"),
            ("MacGameFix only", true, "NOTPROTON_MGF_ENGINE=1"),
        ] {
            let home = try makeDirectory("home-\(legacyInstalled)")
            let gameDir = try makeDirectory("game-\(legacyInstalled)")
            // NotProton is too old for Athena's hook, so Apply cannot install it first.
            let notProton = try makeNotProton(in: home, version: "1.2.9")
            if legacyInstalled {
                let plugins = notProton.appendingPathComponent("plugins", isDirectory: true)
                try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
                try Data("MGF".utf8).write(to: plugins.appendingPathComponent(AthenaHookManager.legacyDylibName))
            }
            let vdfURL = try writeLocalConfig(in: home, appId: Self.hookGameAppId, launchOptions: "")
            let http = RecordingHTTPFetcher(responses: try releaseResponses(["proxy.dll": Data("PROXY".utf8)]))
            let services = try services(catalog: [game], home: home, http: http)

            let result = try await services.applyRecommended(for: entry(for: game, installedAt: gameDir))

            XCTAssertTrue(result.succeeded, label)
            let line = try launchOptionsLine(in: vdfURL)
            XCTAssertTrue(line.contains("WINEMSYNC=1 \(expectedToken) %command%"), "\(label): \(line)")
        }
    }

    func testAStaleLegacyTokenIsNotTakenForAWorkingSetup() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        _ = try makeNotProton(in: home, version: "1.3.0")
        // Written by an older Athena Patch before any hook was installed; MacGameFix is not here.
        let vdfURL = try writeLocalConfig(
            in: home,
            appId: Self.hookGameAppId,
            launchOptions: "WINEMSYNC=1 NOTPROTON_MGF_ENGINE=1 %command%"
        )
        let game = hookGame()
        let http = RecordingHTTPFetcher(responses: try releaseResponses([
            "proxy.dll": Data("PROXY".utf8),
            AthenaHookManager.dylibName: Data("HOOK".utf8),
        ]))
        let services = try services(catalog: [game], home: home, http: http)
        XCTAssertFalse(services.launchOptionsReport(for: game).activatesRuntimeHook)

        let result = try await services.applyRecommended(for: entry(for: game, installedAt: gameDir))

        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let line = try launchOptionsLine(in: vdfURL)
        XCTAssertTrue(line.contains("WINEMSYNC=1 NOTPROTON_MGF_ENGINE=1 NOTPROTON_ATHENA_ENGINE=1 %command%"), line)
        XCTAssertTrue(services.launchOptionsReport(for: game).activatesRuntimeHook)
        XCTAssertEqual(services.setupIssues(for: patchedEntry(for: game, installedAt: gameDir)), [])
    }

    func testApplyRecommendedCreatesTheSteamEntryForAGameThatWasNeverLaunched() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        _ = try makeNotProton(in: home, version: "1.3.0")
        // Steam knows another game, but has no block for this one yet.
        let vdfURL = try writeLocalConfig(in: home, appId: 730, launchOptions: "-novid %command%")
        let game = hookGame()
        let http = RecordingHTTPFetcher(responses: try releaseResponses([
            "proxy.dll": Data("PROXY".utf8),
            AthenaHookManager.dylibName: Data("HOOK".utf8),
        ]))
        let services = try services(catalog: [game], home: home, http: http)

        let result = try await services.applyRecommended(for: entry(for: game, installedAt: gameDir))

        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        XCTAssertTrue(result.message.contains("Configured Steam Launch Options."), result.message)
        XCTAssertEqual(
            services.launchOptionsReport(for: game),
            LaunchOptionsReport(
                status: .configured(current: Self.hookGameLine, recommended: Self.hookGameLine),
                activatesRuntimeHook: true
            )
        )
        let text = try String(contentsOf: vdfURL, encoding: .utf8)
        XCTAssertTrue(text.contains("-novid %command%"), text)
        XCTAssertEqual(services.setupIssues(for: patchedEntry(for: game, installedAt: gameDir)), [])
    }

    func testFinishSetupCompletesWhatApplyHadToLeaveWhileSteamWasOpen() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        _ = try makeNotProton(in: home, version: "1.3.0")
        let vdfURL = try writeLocalConfig(in: home, appId: Self.hookGameAppId, launchOptions: "")
        let game = hookGame()
        let http = RecordingHTTPFetcher(responses: try releaseResponses([
            "proxy.dll": Data("PROXY".utf8),
            AthenaHookManager.dylibName: Data("HOOK".utf8),
        ]))
        let steamOpen = try services(catalog: [game], home: home, http: http, isSteamRunning: { true })
        let patched = patchedEntry(for: game, installedAt: gameDir)

        let applied = try await steamOpen.applyRecommended(for: entry(for: game, installedAt: gameDir))
        XCTAssertEqual(applied.warnings.count, 1, "\(applied.warnings)")
        // The wording is for any frontend: it names no button.
        XCTAssertFalse(applied.warnings[0].localizedCaseInsensitiveContains("click"), applied.warnings[0])
        XCTAssertEqual(
            steamOpen.setupIssues(for: patched),
            [.launchOptionsMissing(missingTokens: ["WINEMSYNC=1", "NOTPROTON_ATHENA_ENGINE=1"], minimalLine: Self.hookGameLine)]
        )

        // Still open: nothing changes and the same step is reported again.
        let blocked = await steamOpen.finishSetup(for: patched)
        XCTAssertTrue(blocked.succeeded)
        XCTAssertEqual(blocked.warnings.count, 1, "\(blocked.warnings)")
        XCTAssertFalse(try launchOptionsLine(in: vdfURL).contains("NOTPROTON_ATHENA_ENGINE"))

        // Steam closed: the options are written and nothing is left.
        let steamClosed = try services(catalog: [game], home: home, http: http, isSteamRunning: { false })
        let requestsBefore = http.requestedURLs.count
        let finished = await steamClosed.finishSetup(for: patched)
        XCTAssertEqual(finished.message, "Configured Steam Launch Options.")
        XCTAssertTrue(finished.warnings.isEmpty, "\(finished.warnings)")
        XCTAssertTrue(try launchOptionsLine(in: vdfURL).contains(Self.hookGameLine))
        XCTAssertEqual(steamClosed.setupIssues(for: patched), [])
        XCTAssertEqual(http.requestedURLs.count, requestsBefore)

        let again = await steamClosed.finishSetup(for: patched)
        XCTAssertEqual(again.message, "Hook Game is already set up.")
        XCTAssertTrue(again.warnings.isEmpty)
    }

    func testFinishSetupInstallsAMissingHookWithoutTouchingTheGame() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        let notProton = try makeNotProton(in: home, version: "1.3.0")
        _ = try writeLocalConfig(in: home, appId: Self.hookGameAppId, launchOptions: Self.hookGameLine)
        let game = hookGame()
        let http = RecordingHTTPFetcher(responses: try releaseResponses([AthenaHookManager.dylibName: Data("HOOK".utf8)]))
        let services = try services(catalog: [game], home: home, http: http)
        let patched = patchedEntry(for: game, installedAt: gameDir)
        XCTAssertEqual(services.setupIssues(for: patched), [.hookNotInstalled])

        let finished = await services.finishSetup(for: patched)

        XCTAssertEqual(finished.message, "Installed Athena runtime hook.")
        XCTAssertTrue(finished.warnings.isEmpty, "\(finished.warnings)")
        XCTAssertEqual(
            try Data(contentsOf: notProton.appendingPathComponent("plugins/\(AthenaHookManager.dylibName)")),
            Data("HOOK".utf8)
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: gameDir.path), [])
        XCTAssertEqual(services.setupIssues(for: patched), [])
    }

    func testSetupIssuesDetectsMissingRunnerStackPluginConfAndFinishSetupRestoresIt() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        let notProton = try makeNotProton(in: home, version: "1.3.1")
        let pluginsDir = notProton.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try Data("HOOK".utf8).write(to: pluginsDir.appendingPathComponent(AthenaHookManager.dylibName))
        try Data(AthenaHookManager.renderPluginConf().utf8).write(to: pluginsDir.appendingPathComponent(AthenaHookManager.confName))
        let appId: UInt32 = 2537590
        let expectedLine = "WINEMSYNC=1 NOTPROTON_ATHENA_\(appId)=1 %command%"
        _ = try writeLocalConfig(in: home, appId: appId, launchOptions: expectedLine)

        let manifest = GameManifest(
            id: "msfs-test",
            title: "MSFS Test",
            steamAppId: appId,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "vkd3d-proton + MoltenVK",
            summary: "Runner stack setup test",
            strategy: .runnerStack,
            defaultEnv: [
                "WINEMSYNC": "1",
                "NOTPROTON_ATHENA_\(appId)": "1",
                "DXVK_RELAX_FEATURES": "1",
            ]
        )
        let http = RecordingHTTPFetcher(responses: [:])
        let services = try services(catalog: [manifest], home: home, http: http, isSteamRunning: { true })
        let patched = patchedEntry(for: manifest, installedAt: gameDir)

        // Steam is running, but Launch Options are already configured: only the per-game plugin conf is missing.
        XCTAssertTrue(services.isSteamRunning)
        XCTAssertNil(services.missingLaunchOptionsTokens(for: manifest))
        XCTAssertEqual(
            services.setupIssues(for: patched),
            [.gamePluginConfMissing(fileName: "athena-\(appId).conf")]
        )

        let finished = await services.finishSetup(for: patched)
        XCTAssertTrue(finished.succeeded)
        XCTAssertTrue(finished.warnings.isEmpty, "\(finished.warnings)")
        XCTAssertEqual(services.setupIssues(for: patched), [])
        XCTAssertTrue(services.hookManager.hasGameProfilePluginConf(for: manifest))
        let confText = try String(contentsOf: services.hookManager.installedProfileConfURL(for: appId), encoding: .utf8)
        XCTAssertTrue(confText.contains("env = DXVK_RELAX_FEATURES=1"), confText)
    }

    func testMissingLaunchOptionsTokensReportsMissingAndClearsWhenConfigured() async throws {
        let home = try makeDirectory("home")
        _ = try makeNotProton(in: home, version: "1.3.1")
        let vdfURL = try writeLocalConfig(in: home, appId: Self.hookGameAppId, launchOptions: "")
        let game = hookGame()
        let http = RecordingHTTPFetcher(responses: [:])
        let services = try services(catalog: [game], home: home, http: http, isSteamRunning: { false })

        XCTAssertFalse(services.isSteamRunning)
        XCTAssertEqual(
            services.missingLaunchOptionsTokens(for: game),
            ["WINEMSYNC=1", "NOTPROTON_ATHENA_ENGINE=1"]
        )

        _ = try services.applyMinimalLaunchOptions(for: game)
        XCTAssertNil(services.missingLaunchOptionsTokens(for: game))
        XCTAssertTrue(try launchOptionsLine(in: vdfURL).contains("NOTPROTON_ATHENA_ENGINE=1"))
    }

    func testEnsureRuntimeHookUpToDateRefreshesStaleCachedHookFromRelease() async throws {
        let home = try makeDirectory("home")
        let gameDir = try makeDirectory("game")
        let notProton = try makeNotProton(in: home, version: "1.3.2")
        let plugins = notProton.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
        _ = try writeLocalConfig(in: home, appId: Self.hookGameAppId, launchOptions: Self.hookGameLine)

        let staleHook = Data("V043-STALE-HOOK".utf8)
        let releaseHook = Data("V051-RELEASE-HOOK".utf8)
        let game = hookGame()
        let http = RecordingHTTPFetcher(responses: try releaseResponses([AthenaHookManager.dylibName: releaseHook]))
        let services = try services(catalog: [game], home: home, http: http, isSteamRunning: { false })

        // Simulate an upgrader whose plugins/ and payloads/ cache both still carry v0.4.3's hook.
        let installed = plugins.appendingPathComponent(AthenaHookManager.dylibName)
        let cached = services.locations.payloadCacheDirectory.appendingPathComponent(AthenaHookManager.dylibName)
        try staleHook.write(to: installed)
        try Data(AthenaHookManager.renderPluginConf().utf8)
            .write(to: plugins.appendingPathComponent(AthenaHookManager.confName))
        try staleHook.write(to: cached)
        if case .upToDate = services.hookManager.status() {} else {
            return XCTFail("Expected .upToDate before release refresh, got \(services.hookManager.status())")
        }

        // Calling finishSetup (or ensureRuntimeHookUpToDate during backend switch) must fetch the
        // running release's hook rather than trusting the stale cache.
        let finished = await services.finishSetup(for: patchedEntry(for: game, installedAt: gameDir))
        XCTAssertTrue(finished.succeeded, finished.message)
        XCTAssertTrue(finished.warnings.isEmpty, "\(finished.warnings)")
        XCTAssertTrue(finished.message.contains("Updated Athena runtime hook."), finished.message)
        XCTAssertEqual(try Data(contentsOf: installed), releaseHook)
        XCTAssertEqual(try Data(contentsOf: cached), releaseHook)

        // Second check sees the hook is already verified for this app version and makes no HTTP calls.
        let requestsAfterFirstSync = http.requestedURLs.count
        let second = await services.ensureRuntimeHookUpToDate(for: game)
        XCTAssertNil(second)
        XCTAssertEqual(http.requestedURLs.count, requestsAfterFirstSync)
    }

    func testEnsureRuntimeHookUpToDateNeverDowngradesInstalledHookToStaleCacheWhenOffline() async throws {
        let home = try makeDirectory("home")
        let notProton = try makeNotProton(in: home, version: "1.3.2")
        let plugins = notProton.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)

        let game = hookGame()
        let http = RecordingHTTPFetcher() // offline
        let services = try services(catalog: [game], home: home, http: http, isSteamRunning: { false })

        let installed = plugins.appendingPathComponent(AthenaHookManager.dylibName)
        let cached = services.locations.payloadCacheDirectory.appendingPathComponent(AthenaHookManager.dylibName)
        try Data("NEWER-INSTALLED-HOOK".utf8).write(to: installed)
        try Data(AthenaHookManager.renderPluginConf().utf8)
            .write(to: plugins.appendingPathComponent(AthenaHookManager.confName))
        try Data("STALE-V043-CACHE".utf8).write(to: cached)

        let rawResult = await services.ensureRuntimeHookUpToDate(for: game)
        let result = try XCTUnwrap(rawResult)
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(result.warnings[0].contains("currently installed hook was kept"), result.warnings[0])
        XCTAssertEqual(try Data(contentsOf: installed), Data("NEWER-INSTALLED-HOOK".utf8))
    }

    func testEnsureRuntimeHookUpToDateReplacesStaleCacheWithReleaseInsteadOfDowngrading() async throws {
        let home = try makeDirectory("home")
        let notProton = try makeNotProton(in: home, version: "1.3.2")
        let plugins = notProton.appendingPathComponent("plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)

        let releaseHook = Data("V051-RELEASE-HOOK".utf8)
        let game = hookGame()
        let http = RecordingHTTPFetcher(responses: try releaseResponses([AthenaHookManager.dylibName: releaseHook]))
        let services = try services(catalog: [game], home: home, http: http, isSteamRunning: { false })

        let installed = plugins.appendingPathComponent(AthenaHookManager.dylibName)
        let cached = services.locations.payloadCacheDirectory.appendingPathComponent(AthenaHookManager.dylibName)
        try Data("LOCAL-DEV-HOOK".utf8).write(to: installed)
        try Data(AthenaHookManager.renderPluginConf().utf8)
            .write(to: plugins.appendingPathComponent(AthenaHookManager.confName))
        try Data("STALE-V043-CACHE".utf8).write(to: cached)

        let rawResult = await services.ensureRuntimeHookUpToDate(for: game)
        let result = try XCTUnwrap(rawResult)
        XCTAssertTrue(result.succeeded)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        XCTAssertEqual(try Data(contentsOf: installed), releaseHook)
        XCTAssertEqual(try Data(contentsOf: cached), releaseHook)
    }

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
