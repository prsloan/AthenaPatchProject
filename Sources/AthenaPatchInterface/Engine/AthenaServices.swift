// AthenaPatchInterface -- Shared composition root for every frontend (CLI, SwiftUI client, third-party tools).
// Resolves where an installation keeps its manifests and payloads, wires the live services once,
// and hosts the use cases that span more than one service.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Where one Athena Patch installation keeps its game manifests, payload binaries, and legacy scripts.
///
/// Every service that needs one of these paths is handed the same `AthenaLocations` value, so a
/// frontend never has to repeat (or risk mismatching) the individual directories.
public struct AthenaLocations: Equatable, Sendable {
    /// Environment variable that overrides automatic root detection.
    public static let rootEnvironmentKey = "ATHENA_PATCH_ROOT"

    /// Homebrew `pkgshare` directories the formula installs `games/` into.
    public static let homebrewShareDirectories: [URL] = [
        URL(fileURLWithPath: "/opt/homebrew/share/\(AthenaIdentity.cliName)", isDirectory: true),
        URL(fileURLWithPath: "/usr/local/share/\(AthenaIdentity.cliName)", isDirectory: true),
    ]

    /// Directory containing `games/` (a source checkout, an app bundle's `Resources`, or Homebrew's `pkgshare`).
    public let root: URL
    /// Cache of SHA-256 verified payloads downloaded from a release.
    public let payloadCacheDirectory: URL

    /// Declarative `*.json` game manifests.
    public var gamesDirectory: URL { root.appendingPathComponent("games", isDirectory: true) }
    /// Locally compiled payloads. Present only in a source checkout; preferred over the cache when it exists.
    public var runtimeBuildDirectory: URL { root.appendingPathComponent("runtime/build", isDirectory: true) }
    /// Legacy bash installers used by `.legacyScript` manifests. Present only in a source checkout.
    public var legacyScriptsDirectory: URL { root.appendingPathComponent("legacy/fixes", isDirectory: true) }

    public init(root: URL, payloadCacheDirectory: URL = AthenaIdentity.payloadsDirectory()) {
        self.root = root
        self.payloadCacheDirectory = payloadCacheDirectory
    }

    /// Resolves the installation root for the current process and wraps it in `AthenaLocations`.
    public static func resolve(home: URL = AthenaIdentity.homeDirectory()) -> AthenaLocations {
        AthenaLocations(root: resolveRoot(), payloadCacheDirectory: AthenaIdentity.payloadsDirectory(home: home))
    }

    /// Finds the directory that contains `games/`, trying in order:
    ///
    /// 1. the `ATHENA_PATCH_ROOT` environment variable (always wins, even if the path is empty of manifests);
    /// 2. the main bundle's resources (a packaged `.app`, or the CLI embedded inside one);
    /// 3. the current working directory (running from a source checkout);
    /// 4. Homebrew's `share/athena-patch`;
    /// 5. in debug builds only, the source checkout this library was compiled from.
    ///
    /// Falls back to the current working directory when nothing matches, so callers get a
    /// predictable path to report in a "no manifests found" message.
    public static func resolveRoot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        sharedDataDirectories: [URL] = AthenaLocations.homebrewShareDirectories,
        fs: FileSystemReading = LocalFileSystem()
    ) -> URL {
        if let override = environment[rootEnvironmentKey], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        var candidates: [URL] = []
        if let bundleResourceURL { candidates.append(bundleResourceURL) }
        candidates.append(currentDirectory)
        candidates.append(contentsOf: sharedDataDirectories)
        #if DEBUG
        // Convenience for `swift run` / Xcode launched outside the checkout. Compiled out of release
        // builds so a shipped binary never embeds the build machine's source path.
        candidates.append(
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent() // Engine
                .deletingLastPathComponent() // AthenaPatchInterface
                .deletingLastPathComponent() // Sources
                .deletingLastPathComponent() // checkout root
        )
        #endif
        for candidate in candidates where fs.directoryExists(at: candidate.appendingPathComponent("games", isDirectory: true)) {
            return candidate
        }
        return currentDirectory
    }

    /// Locates an `athena-patch` executable that a background job can run, or `nil` when none exists.
    ///
    /// Preference order: the running process itself when it *is* the CLI, a copy shipped next to the
    /// running executable (the CLI embedded in the app bundle), a Homebrew install, then a SwiftPM
    /// build inside `root`. Returning `nil` instead of a guessed path lets callers refuse to register
    /// a job that could never start.
    public func locateCLIExecutable(
        mainExecutableURL: URL? = Bundle.main.executableURL,
        auxiliaryExecutableURL: URL? = Bundle.main.url(forAuxiliaryExecutable: AthenaIdentity.cliName),
        searchDirectories: [URL] = [
            URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
        ],
        fs: FileSystemReading = LocalFileSystem()
    ) -> URL? {
        var candidates: [URL] = []
        if let mainExecutableURL, mainExecutableURL.lastPathComponent == AthenaIdentity.cliName {
            candidates.append(mainExecutableURL)
        }
        if let auxiliaryExecutableURL { candidates.append(auxiliaryExecutableURL) }
        candidates.append(contentsOf: searchDirectories.map { $0.appendingPathComponent(AthenaIdentity.cliName) })
        candidates.append(root.appendingPathComponent(".build/release/\(AthenaIdentity.cliName)"))
        candidates.append(root.appendingPathComponent(".build/debug/\(AthenaIdentity.cliName)"))
        return candidates.first { fs.fileExists(at: $0) }
    }
}

/// Raised by `AthenaServices` use cases when a precondition outside any single service is not met.
public enum AthenaServicesError: Error, Equatable, Sendable, LocalizedError {
    /// The game has no Steam AppID, so there is no Steam configuration or `.env` profile to act on.
    case missingSteamAppId(gameId: String)
    /// No `athena-patch` executable could be found to run the background update check.
    case cliExecutableNotFound

    public var errorDescription: String? {
        switch self {
        case .missingSteamAppId(let gameId):
            return "'\(gameId)' has no Steam AppID, so it has no Steam configuration to change."
        case .cliExecutableNotFound:
            return "The \(AthenaIdentity.cliName) command-line tool was not found, so the background update check cannot be scheduled. Install it with Homebrew or build it with `swift build`."
        }
    }
}

/// The set of live services one frontend needs, wired once from a single `AthenaLocations`.
///
/// This is the intended entry point for anything built on `AthenaPatchInterface`:
///
/// ```swift
/// let athena = try AthenaServices.live()
/// let library = try await athena.engine.loadLibrary(includeUnowned: false)
/// ```
///
/// `AthenaEngine` remains the facade for per-game library, profile, and fix operations. Methods
/// declared here are the use cases that need more than one service (for example migrating Steam
/// Launch Options touches Steam's config, the profile store, and the NotProton plugin conf), so no
/// frontend has to re-implement that sequencing.
public struct AthenaServices: Sendable {
    public let locations: AthenaLocations
    public let engine: AthenaEngine
    public let steamConfig: SteamConfigManager
    public let hookManager: AthenaHookManager
    public let payloadRepository: PayloadRepository
    public let updateAgent: UpdateAgentManager
    public let runnerStack: RunnerStackStrategy
    public let readinessChecker: SystemReadinessChecker
    /// Microsoft Flight Simulator 2024 helpers: graphics presets, flight mode, SimConnect, VATSIM Mode, vPilot.
    public let msfs2024: MSFS2024Service

    /// Memberwise initializer for tests and for tools that need to substitute a service.
    ///
    /// - Parameter msfs2024: Defaults to a service built from the other arguments and `home`.
    public init(
        locations: AthenaLocations,
        engine: AthenaEngine,
        steamConfig: SteamConfigManager,
        hookManager: AthenaHookManager,
        payloadRepository: PayloadRepository,
        updateAgent: UpdateAgentManager,
        runnerStack: RunnerStackStrategy,
        readinessChecker: SystemReadinessChecker,
        msfs2024: MSFS2024Service? = nil,
        home: URL = AthenaIdentity.homeDirectory()
    ) {
        self.locations = locations
        self.engine = engine
        self.steamConfig = steamConfig
        self.hookManager = hookManager
        self.payloadRepository = payloadRepository
        self.updateAgent = updateAgent
        self.runnerStack = runnerStack
        self.readinessChecker = readinessChecker
        self.msfs2024 = msfs2024 ?? MSFS2024Service(
            profileStore: engine.profileStore,
            hookManager: hookManager,
            payloadRepository: payloadRepository,
            runnerStack: runnerStack,
            home: home
        )
    }

    /// Wires the live services against the real filesystem for an already-loaded `catalog`.
    ///
    /// - Parameter home: The user's home directory. Override it to run against a scratch tree.
    public init(
        locations: AthenaLocations,
        catalog: GameCatalog,
        home: URL = AthenaIdentity.homeDirectory()
    ) {
        let runtimeDir = locations.runtimeBuildDirectory
        let cacheDir = locations.payloadCacheDirectory
        let steamRoot = home.appendingPathComponent("Library/Application Support/Steam", isDirectory: true)

        let runnerStack = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            fallbackRuntimeDirectory: cacheDir,
            notProtonLaunchersDirectory: RunnerStackStrategy.defaultNotProtonLaunchersDirectory(home: home),
            darwinUserCacheDirectory: RunnerStackStrategy.defaultDarwinUserCacheDirectory(home: home)
        )
        let coordinator = InstallCoordinator(strategies: [
            .declarative: DeclarativeManifestStrategy(
                runtimeDirectory: runtimeDir,
                fallbackRuntimeDirectory: cacheDir
            ),
            .runnerStack: runnerStack,
            .legacyScript: LegacyScriptStrategy(scriptsDirectory: locations.legacyScriptsDirectory),
            .notProtonPlugin: NotProtonPluginStrategy(home: home),
        ])
        let hookManager = AthenaHookManager(
            runtimeBuildDirectory: runtimeDir,
            fallbackCacheDirectory: cacheDir,
            home: home
        )
        self.init(
            locations: locations,
            engine: AthenaEngine(
                catalog: catalog,
                discovery: SteamLibraryScanner(steamRoots: [steamRoot]),
                profileStore: ProfileStore(profilesDirectory: AthenaIdentity.profilesDirectory(home: home)),
                coordinator: coordinator,
                hookManager: hookManager
            ),
            steamConfig: SteamConfigManager(steamRoot: steamRoot),
            hookManager: hookManager,
            payloadRepository: PayloadRepository(localBuildDirectory: runtimeDir, cacheDirectory: cacheDir),
            updateAgent: UpdateAgentManager(home: home),
            runnerStack: runnerStack,
            readinessChecker: SystemReadinessChecker(
                home: home,
                runtimeBuildDirectory: runtimeDir,
                fallbackCacheDirectory: cacheDir
            ),
            home: home
        )
    }

    /// Resolves locations, loads and validates every manifest, and wires the live services.
    ///
    /// - Throws: When any manifest fails to decode or validate. Use `GameCatalog.loadSkippingInvalid`
    ///   with `init(locations:catalog:home:)` to keep going with the valid manifests instead.
    public static func live(locations: AthenaLocations = .resolve()) throws -> AthenaServices {
        AthenaServices(
            locations: locations,
            catalog: try GameCatalog.load(from: locations.gamesDirectory)
        )
    }

    // MARK: - Cross-service use cases

    /// Source availability and live deployment state for every payload of `entry`'s game.
    ///
    /// Hashes deployed files, so call it off the main thread.
    public func payloadReadiness(for entry: LibraryEntry) -> [PayloadAvailability] {
        engine.payloadReadiness(
            for: entry.manifest,
            installation: entry.installation,
            runtimeDirectory: locations.runtimeBuildDirectory,
            fallbackRuntimeDirectory: locations.payloadCacheDirectory
        )
    }

    /// Downloads the runtime hook and every catalog game's payloads into the verified cache.
    public func syncAllPayloads() async throws -> [PayloadSyncItem] {
        var results = try await payloadRepository.syncPayloads(names: [AthenaHookManager.dylibName])
        for manifest in engine.catalog.manifests where !manifest.payloads.isEmpty {
            results.append(contentsOf: try await payloadRepository.syncManifestPayloads(for: manifest))
        }
        return results
    }

    /// Compares deployed payloads and the installed hook with the latest release index, and records
    /// the result so `UpdateAgentManager.latestReport()` can show it later (including checks the
    /// background job ran while no frontend was open).
    public func checkForUpdates(entries: [LibraryEntry]) async throws -> UpdateCheckReport {
        let report = try await payloadRepository.checkUpdates(entries: entries, hookManager: hookManager)
        // Best effort: failing to write the record must not turn a successful check into an error.
        try? updateAgent.saveLastReport(report)
        return report
    }

    /// Moves in-process variables out of Steam's Launch Options into the game's `.env` profile.
    ///
    /// Keeps three things consistent that must change together: Steam's `localconfig.vdf` (trimmed to
    /// pre-Wine tokens, plus the per-game activation token when the manifest requires one), the saved
    /// profile, and the NotProton per-game plugin conf derived from that profile.
    ///
    /// - Throws: `SteamConfigError.steamIsRunning` if Steam is open (it rewrites the file on exit).
    @discardableResult
    public func migrateLaunchOptions(for entry: LibraryEntry) throws -> LaunchOptionsMigrationResult {
        guard let appId = entry.manifest.steamAppId else {
            throw AthenaServicesError.missingSteamAppId(gameId: entry.id)
        }
        var requiredTokens: [String] = []
        let perGameToken = AthenaHookManager.profileConfToken(for: appId)
        if entry.manifest.defaultEnv[perGameToken] == "1" {
            requiredTokens.append("\(perGameToken)=1")
        }
        let result = try steamConfig.migrateLaunchOptions(
            for: appId,
            into: engine.profileStore,
            requiredTokens: requiredTokens
        )
        if let updatedProfile = try engine.profileStore.loadProfile(for: appId) {
            try hookManager.syncGameProfilePluginConf(for: entry.manifest, profile: updatedProfile)
        }
        return result
    }

    /// Applies `manifest`'s recommended Steam Compatibility Tool when Steam is configured differently.
    ///
    /// - Returns: The status that was acted on. Only `.mismatch` results in a write.
    /// - Throws: `SteamConfigError.steamIsRunning` if Steam is open.
    @discardableResult
    public func applyRecommendedCompatTool(for manifest: GameManifest) throws -> CompatToolStatus {
        let status = steamConfig.compatToolStatus(for: manifest)
        if case .mismatch(_, _, let targetTool, _, _) = status, let appId = manifest.steamAppId {
            try steamConfig.setCompatTool(targetTool, for: appId)
        }
        return status
    }

    private var isAthenaHookInstalled: Bool {
        switch hookManager.status() {
        case .upToDate, .updateAvailable:
            return true
        case .notProtonMissing, .sourceMissing, .notInstalled:
            return false
        }
    }

    /// Checks whether Steam's `LaunchOptions` already satisfy `manifest`'s minimal pre-Wine tokens.
    public func launchOptionsStatus(for manifest: GameManifest) -> LaunchOptionsStatus {
        steamConfig.launchOptionsStatus(for: manifest, useAthenaHook: isAthenaHookInstalled)
    }

    /// Returns `true` when Steam's `LaunchOptions` already activate `athena-engine.dylib` for `manifest`.
    public func hasRuntimeHookActivation(for manifest: GameManifest) -> Bool {
        guard let appId = manifest.steamAppId else { return false }
        return steamConfig.hasRuntimeHookActivation(for: appId)
    }

    /// Writes or merges `manifest`'s minimal Steam Launch Options into `localconfig.vdf`.
    /// - Throws: `SteamConfigError.steamIsRunning` if Steam is open.
    @discardableResult
    public func applyRecommendedLaunchOptions(for manifest: GameManifest) throws -> String {
        try steamConfig.applyMinimalLaunchOptions(for: manifest, useAthenaHook: isAthenaHookInstalled)
    }

    /// Registers the opt-in daily background update check, run by whichever `athena-patch` executable
    /// `AthenaLocations.locateCLIExecutable` finds.
    ///
    /// - Throws: `AthenaServicesError.cliExecutableNotFound` rather than scheduling a job that cannot start.
    public func enableBackgroundUpdateChecker(
        cliExecutable: URL? = nil,
        loadWithLaunchctl: Bool = true
    ) async throws -> FixOperationResult {
        guard let cli = cliExecutable ?? locations.locateCLIExecutable() else {
            throw AthenaServicesError.cliExecutableNotFound
        }
        return try await updateAgent.enable(
            cliExecutablePath: cli.path,
            repoRootPath: locations.root.path,
            loadWithLaunchctl: loadWithLaunchctl
        )
    }
}
