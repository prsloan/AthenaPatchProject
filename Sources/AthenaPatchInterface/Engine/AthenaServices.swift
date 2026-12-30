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
    /// Centralized copy catalogs (`locales/<lang>/*.json`).
    public var localesDirectory: URL { root.appendingPathComponent("locales", isDirectory: true) }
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
        executableURL: URL? = Bundle.main.executableURL,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        sharedDataDirectories: [URL] = AthenaLocations.homebrewShareDirectories,
        fs: FileSystemReading = LocalFileSystem()
    ) -> URL {
        if let override = environment[rootEnvironmentKey], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        var candidates: [URL] = []
        if let bundleResourceURL { candidates.append(bundleResourceURL) }
        // When `athena-patch` inside `Athena Patch Client.app/Contents/MacOS/` is invoked via a
        // symlink (e.g. `/opt/homebrew/bin/athena-patch`), `Bundle.main.resourceURL` may point to
        // the symlink directory rather than the real `.app/Contents/Resources`. Resolve symlinks
        // so the CLI always reads the exact `games/` shipped inside its parent app bundle.
        if let executableURL {
            let realExec = executableURL.resolvingSymlinksInPath()
            let macOSDir = realExec.deletingLastPathComponent()
            if macOSDir.lastPathComponent == "MacOS" {
                let contentsDir = macOSDir.deletingLastPathComponent()
                candidates.append(contentsDir.appendingPathComponent("Resources", isDirectory: true))
            }
        }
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
    /// Payloads that `subject` needs are not on this Mac, and downloading them failed.
    case payloadDownloadFailed(subject: String, payloads: [String], reason: String)
    /// Payloads that `subject` needs are not on this Mac, and the latest release does not carry them.
    case payloadsNotInRelease(subject: String, payloads: [String])

    public var errorDescription: String? {
        switch self {
        case .payloadDownloadFailed(let subject, let payloads, let reason):
            return "\(subject) needs \(payloads.joined(separator: ", ")), which \(payloads.count == 1 ? "is" : "are") not on this Mac yet, and the download failed: \(reason) Check your internet connection and try again."
        case .payloadsNotInRelease(let subject, let payloads):
            return "\(subject) needs \(payloads.joined(separator: ", ")), which the latest \(AthenaIdentity.productName) release does not include. Update \(AthenaIdentity.productName) and try again, or build \(payloads.count == 1 ? "it" : "them") from a source checkout."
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
    public let appInspector: AppInstallationInspector
    public let appSelfUpdater: AppSelfUpdater
    /// Centralized copy catalog loaded from `locations.localesDirectory`.
    public let copyCatalog: CopyCatalog
    /// Microsoft Flight Simulator 2024 helpers: graphics presets, flight mode, SimConnect, VATSIM Mode, vPilot.
    public let msfs2024: MSFS2024Service
    private let home: URL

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
        appInspector: AppInstallationInspector? = nil,
        appSelfUpdater: AppSelfUpdater? = nil,
        copyCatalog: CopyCatalog? = nil,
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
        let resolvedInspector = appInspector ?? AppInstallationInspector(home: home)
        self.appInspector = resolvedInspector
        self.appSelfUpdater = appSelfUpdater ?? AppSelfUpdater(
            home: home,
            payloadRepository: payloadRepository,
            inspector: resolvedInspector
        )
        self.copyCatalog = copyCatalog ?? CopyCatalog.loadBestEffort(from: locations.localesDirectory)
        self.msfs2024 = msfs2024 ?? MSFS2024Service(
            profileStore: engine.profileStore,
            hookManager: hookManager,
            payloadRepository: payloadRepository,
            runnerStack: runnerStack,
            home: home,
            cliExecutableProvider: { locations.locateCLIExecutable() },
            repoRootPath: locations.root.path
        )
        self.home = home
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
            .notProtonPlugin: NotProtonPluginStrategy(
                home: home,
                runtimeDirectory: runtimeDir,
                fallbackRuntimeDirectory: cacheDir
            ),
        ])
        let hookManager = AthenaHookManager(
            runtimeBuildDirectory: runtimeDir,
            fallbackCacheDirectory: cacheDir,
            home: home
        )
        let appInspector = AppInstallationInspector(home: home)
        let payloadRepository = PayloadRepository(localBuildDirectory: runtimeDir, cacheDirectory: cacheDir)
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
            payloadRepository: payloadRepository,
            updateAgent: UpdateAgentManager(home: home),
            runnerStack: runnerStack,
            readinessChecker: SystemReadinessChecker(
                home: home,
                runtimeBuildDirectory: runtimeDir,
                fallbackCacheDirectory: cacheDir,
                appInspector: appInspector
            ),
            appInspector: appInspector,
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
            fallbackRuntimeDirectory: locations.payloadCacheDirectory,
            notProtonLaunchersDirectory: RunnerStackStrategy.defaultNotProtonLaunchersDirectory(home: home),
            notProtonPluginsDirectory: NotProtonRequirement.pluginsDirectory(home: home)
        )
    }

    /// Downloads the payloads `manifest` needs that are not on this Mac yet, and nothing else.
    ///
    /// Does nothing, and needs no network, when they are all here. Unlike
    /// `PayloadRepository.fetchMissingPayloads`, a failure names the game and the files.
    ///
    /// - Returns: The files that were downloaded.
    /// - Throws: `AthenaServicesError.payloadDownloadFailed` or `.payloadsNotInRelease`.
    @discardableResult
    public func fetchMissingPayloads(for manifest: GameManifest) async throws -> [PayloadSyncItem] {
        try await fetchMissing(subject: manifest.title, names: payloadRepository.missingPayloadSources(for: manifest)) {
            try await payloadRepository.fetchMissingPayloads(for: manifest)
        }
    }

    /// The one-click action every frontend should use: downloads any missing game payloads,
    /// installs or updates the Athena runtime hook when the game relies on NotProton plugins,
    /// applies the fix and writes its profile (`AthenaEngine.applyRecommended`), and configures
    /// minimal Steam Launch Options whenever Steam is closed.
    ///
    /// Only the game's own files decide whether this succeeds. Anything that goes wrong around
    /// them (the hook cannot be downloaded, NotProton is missing or outdated, Steam is open) leaves
    /// the game patched and comes back in `result.warnings`, so a frontend can say what is left
    /// to do instead of claiming the game is ready to launch.
    public func applyRecommended(
        for entry: LibraryEntry,
        resetProfileToDefaults: Bool = false
    ) async throws -> FixOperationResult {
        guard entry.installation != nil else {
            return try await engine.applyRecommended(for: entry, resetProfileToDefaults: resetProfileToDefaults)
        }

        let fetched = try await fetchMissingPayloads(for: entry.manifest)
        var followUp = await prepareRuntimeHook(for: entry.manifest)

        let result = try await engine.applyRecommended(for: entry, resetProfileToDefaults: resetProfileToDefaults)
        followUp.warnings.append(contentsOf: result.warnings)
        if result.succeeded {
            followUp.append(configureLaunchOptions(for: entry.manifest))
        }

        let merged = FixOperationResult(
            succeeded: result.succeeded,
            message: ([result.message] + followUp.notes).joined(separator: " "),
            warnings: followUp.warnings
        )
        return Self.prefixing(merged, withDownloadsFrom: fetched)
    }

    /// Downloads the canonical release payloads for `entry` into the verified cache and deploys
    /// them directly from that cache — bypassing any locally modified `runtime/build/` binaries.
    ///
    /// Used both for end-user game patch updates and for developers reverting a local build back
    /// to the canonical release version.
    public func applyReleasePayloads(
        for entry: LibraryEntry,
        resetProfileToDefaults: Bool = false
    ) async throws -> FixOperationResult {
        guard entry.installation != nil else {
            return try await engine.applyRecommended(for: entry, resetProfileToDefaults: resetProfileToDefaults)
        }

        let names = Array(Set(entry.manifest.allPayloads.map(\.source))).sorted()
        let fetched = try await fetchMissing(subject: entry.manifest.title, names: names) {
            try await payloadRepository.syncManifestPayloads(for: entry.manifest)
        }
        var followUp = await prepareRuntimeHook(for: entry.manifest)

        let cacheDir = locations.payloadCacheDirectory
        let releaseRunnerStack = RunnerStackStrategy(
            runtimeDirectory: cacheDir,
            fallbackRuntimeDirectory: cacheDir,
            notProtonLaunchersDirectory: RunnerStackStrategy.defaultNotProtonLaunchersDirectory(home: home),
            darwinUserCacheDirectory: RunnerStackStrategy.defaultDarwinUserCacheDirectory(home: home)
        )
        let releaseCoordinator = InstallCoordinator(strategies: [
            .declarative: DeclarativeManifestStrategy(
                runtimeDirectory: cacheDir,
                fallbackRuntimeDirectory: cacheDir
            ),
            .runnerStack: releaseRunnerStack,
            .legacyScript: LegacyScriptStrategy(scriptsDirectory: locations.legacyScriptsDirectory),
            .notProtonPlugin: NotProtonPluginStrategy(
                home: home,
                runtimeDirectory: cacheDir,
                fallbackRuntimeDirectory: cacheDir
            ),
        ])
        let releaseEngine = AthenaEngine(
            catalog: engine.catalog,
            discovery: engine.discovery,
            profileStore: engine.profileStore,
            coordinator: releaseCoordinator,
            hardware: engine.hardware,
            presetResolver: engine.presetResolver,
            diagnostics: engine.diagnostics,
            hookManager: engine.hookManager
        )

        let result = try await releaseEngine.applyRecommended(for: entry, resetProfileToDefaults: resetProfileToDefaults)
        followUp.warnings.append(contentsOf: result.warnings)
        if result.succeeded {
            followUp.append(configureLaunchOptions(for: entry.manifest))
        }

        let merged = FixOperationResult(
            succeeded: result.succeeded,
            message: ([result.message] + followUp.notes).joined(separator: " "),
            warnings: followUp.warnings
        )
        return Self.prefixing(merged, withDownloadsFrom: fetched)
    }

    /// What a patched game still lacks before its fix takes effect at launch: a usable NotProton,
    /// the Athena runtime hook, a `.runnerStack` game's NotProton plugin conf, or Steam Launch Options
    /// that switch the hook on. Empty for a game that is not patched, since there is nothing to finish yet.
    ///
    /// Reads NotProton's folder and `localconfig.vdf`, so call it off the main thread.
    ///
    /// - Parameter launchOptions: The game's report when the caller already has it, to save
    ///   reading Steam's config twice.
    public func setupIssues(for entry: LibraryEntry, launchOptions: LaunchOptionsReport? = nil) -> [GameSetupIssue] {
        guard entry.isOwnedAndInstalled, entry.fixStatus != .notInstalled else { return [] }
        var issues: [GameSetupIssue] = []

        if entry.manifest.reliesOnNotProtonPlugins {
            if let reason = hookManager.notProtonFailureMessage {
                issues.append(.notProtonNotReady(reason: reason))
            } else {
                if !hookManager.hookPresence().athena {
                    issues.append(.hookNotInstalled)
                }
                if entry.manifest.strategy == .runnerStack,
                   let appId = entry.manifest.steamAppId,
                   !hookManager.hasGameProfilePluginConf(for: entry.manifest) {
                    issues.append(.gamePluginConfMissing(fileName: AthenaHookManager.profileConfFileName(for: appId)))
                }
            }
        }

        let report = launchOptions ?? launchOptionsReport(for: entry.manifest)
        if case .missingTokens(_, let minimalLine, let missing) = report.status {
            issues.append(.launchOptionsMissing(missingTokens: missing, minimalLine: minimalLine))
        }
        return issues
    }

    /// Whether Steam is currently running on this Mac (which locks `config.vdf` / `localconfig.vdf`).
    public var isSteamRunning: Bool {
        steamConfig.isSteamCurrentlyRunning()
    }

    /// Returns the required Steam Launch Options tokens that are currently missing for `manifest`,
    /// or `nil` when Steam Launch Options are already configured (or none are required).
    public func missingLaunchOptionsTokens(for manifest: GameManifest) -> [String]? {
        if case .missingTokens(_, _, let missing) = launchOptionsReport(for: manifest).status, !missing.isEmpty {
            return missing
        }
        return nil
    }

    /// Completes what `setupIssues(for:)` reports for an already patched game, without touching
    /// the game's files: installs the Athena runtime hook if it is missing, regenerates any missing
    /// `.runnerStack` plugin descriptor (`athena-<appId>.conf`), and adds the minimal Steam Launch
    /// Options. `applyRecommended(for:)` does the same after patching.
    ///
    /// - Returns: A result that always succeeded; `warnings` holds what could not be finished
    ///   (Steam is open, NotProton needs updating, the hook could not be downloaded).
    public func finishSetup(for entry: LibraryEntry) async -> FixOperationResult {
        var outcome = await prepareRuntimeHook(for: entry.manifest)
        outcome.append(syncRunnerStackPluginConfIfMissing(for: entry))
        outcome.append(configureLaunchOptions(for: entry.manifest))

        let message: String
        if !outcome.notes.isEmpty {
            message = outcome.notes.joined(separator: " ")
        } else if outcome.warnings.isEmpty {
            message = "\(entry.manifest.title) is already set up."
        } else {
            message = "\(entry.manifest.title) is not fully set up yet."
        }
        return FixOperationResult(succeeded: true, message: message, warnings: outcome.warnings)
    }

    private func syncRunnerStackPluginConfIfMissing(for entry: LibraryEntry) -> SetupOutcome {
        guard entry.manifest.strategy == .runnerStack,
              let appId = entry.manifest.steamAppId,
              !hookManager.hasGameProfilePluginConf(for: entry.manifest),
              hookManager.notProtonFailureMessage == nil else {
            return SetupOutcome()
        }
        let profile = (try? engine.profileStore.loadProfile(for: appId)) ?? entry.recommendedProfile.profile
        do {
            try hookManager.syncGameProfilePluginConf(for: entry.manifest, profile: profile)
            return SetupOutcome(notes: ["Registered \(AthenaHookManager.profileConfFileName(for: appId)) in NotProton."])
        } catch {
            return SetupOutcome(warnings: [
                "Could not write \(AthenaHookManager.profileConfFileName(for: appId)): \(error.localizedDescription)"
            ])
        }
    }

    /// What a setup step did (`notes`, appended to the success message) and what it could not do
    /// (`warnings`).
    private struct SetupOutcome {
        var notes: [String] = []
        var warnings: [String] = []

        mutating func append(_ other: SetupOutcome) {
            notes.append(contentsOf: other.notes)
            warnings.append(contentsOf: other.warnings)
        }
    }

    /// Refreshes the Athena runtime hook from this app version's release manifest when no local
    /// developer build is present, and installs or updates it into NotProton's plugins folder if
    /// missing or out of date.
    ///
    /// Returns `nil` when `manifest` does not rely on NotProton plugins or when the installed hook
    /// already matches the available build. Never throws: network or install issues come back in
    /// `warnings` so patching, Finish Setup, and backend switches stay resilient offline.
    public func ensureRuntimeHookUpToDate(for manifest: GameManifest) async -> FixOperationResult? {
        guard manifest.reliesOnNotProtonPlugins else { return nil }
        // Whenever NotProton cannot load plugins, say so, whether or not a hook file is in place.
        if let notReady = hookManager.notProtonPluginWarning(for: manifest) {
            return FixOperationResult(succeeded: false, message: notReady, warnings: [notReady])
        }

        let before = hookManager.status()
        let hasLocalDevHook = FileManager.default.fileExists(
            atPath: locations.runtimeBuildDirectory.appendingPathComponent(AthenaHookManager.dylibName).path
        )

        if !hasLocalDevHook,
           !hookManager.needsSourceDownload,
           !payloadRepository.isCachedPayloadVerifiedForCurrentVersion(AthenaHookManager.dylibName) {
            do {
                _ = try await payloadRepository.syncPayloads(names: [AthenaHookManager.dylibName])
            } catch {
                // Offline or release unreachable. If a hook is already installed, keep it as-is
                // rather than risking a downgrade to a stale cached copy from an earlier version.
                if before.isInstalled {
                    if case .updateAvailable = before {
                        let warning = "The release could not be checked for a newer Athena runtime hook (\(error.localizedDescription)), so your currently installed hook was kept."
                        return FixOperationResult(succeeded: true, message: warning, warnings: [warning])
                    }
                    return nil
                }
            }
        }

        let current = hookManager.status()
        guard current.needsInstallOrUpdate else { return nil }
        do {
            let hookResult = try await installOrUpdateHook(refreshFromRelease: false)
            guard hookResult.succeeded else {
                return FixOperationResult(succeeded: false, message: hookResult.message, warnings: [hookResult.message])
            }
            return FixOperationResult(
                succeeded: true,
                message: before.isInstalled ? "Updated Athena runtime hook." : "Installed Athena runtime hook.",
                warnings: hookResult.warnings
            )
        } catch {
            let warning = "The Athena runtime hook was not installed, so \(manifest.title)'s profile will not load in game yet. \(error.localizedDescription)"
            return FixOperationResult(succeeded: false, message: warning, warnings: [warning])
        }
    }

    /// Installs or updates the Athena runtime hook for a game that relies on NotProton plugins.
    /// Never throws: a hook that cannot be installed must not stop the game being patched.
    private func prepareRuntimeHook(for manifest: GameManifest) async -> SetupOutcome {
        guard let result = await ensureRuntimeHookUpToDate(for: manifest) else { return SetupOutcome() }
        if result.succeeded && result.warnings.isEmpty {
            return SetupOutcome(notes: [result.message])
        }
        return SetupOutcome(warnings: result.warnings.isEmpty ? [result.message] : result.warnings)
    }

    /// Adds the minimal Launch Options `manifest` needs when Steam's are missing any, creating the
    /// game's entry in Steam's config if it has none. Never throws: the wording is for any
    /// frontend, so it names no button.
    private func configureLaunchOptions(for manifest: GameManifest) -> SetupOutcome {
        guard case .missingTokens(_, let minimalLine, _) = launchOptionsReport(for: manifest).status else {
            return SetupOutcome()
        }
        let manualStep = "paste \(minimalLine) into the game's Properties → Launch Options in Steam before launching"
        do {
            _ = try applyMinimalLaunchOptions(for: manifest)
            return SetupOutcome(notes: ["Configured Steam Launch Options."])
        } catch SteamConfigError.steamIsRunning {
            return SetupOutcome(warnings: [
                "Steam is running, so its Launch Options for \(manifest.title) were not changed. Quit Steam and repeat this step, or \(manualStep)."
            ])
        } catch {
            return SetupOutcome(warnings: [
                "Steam Launch Options for \(manifest.title) could not be updated: \(error.localizedDescription) To set them by hand, \(manualStep)."
            ])
        }
    }

    /// Installs the Athena runtime hook when NotProton is ready and no hook is installed yet, as
    /// the app does on launch so a first-time user never has to find the button. Returns `nil`
    /// without touching disk or network otherwise.
    ///
    /// An installed hook is left alone even when it differs from the build on this Mac: that is
    /// not proof the build is newer, and nobody asked for a change. `installOrUpdateHook()` and
    /// `applyRecommended(for:)` update it on request.
    @discardableResult
    public func ensureHookInstalledIfReady() async throws -> FixOperationResult? {
        guard hookManager.status().needsFirstInstall else { return nil }
        return try await installOrUpdateHook()
    }

    /// Installs or updates the Athena hook in NotProton's plugins folder, downloading
    /// `athena-engine.dylib` first when it is not on this Mac yet (or when `refreshFromRelease`
    /// is requested and no local developer build is present).
    ///
    /// When `preferReleaseOverLocalBuild` is `true`, downloads and installs the canonical release
    /// dylib from the verified cache even if a local developer build exists in `runtime/build/`.
    ///
    /// Nothing is downloaded when NotProton could not load the hook anyway; the result then
    /// explains what is wrong with NotProton.
    ///
    /// A refresh is best effort: when a copy of the hook is already on this Mac and the release
    /// cannot be reached, that copy is installed and the result carries a warning saying so.
    public func installOrUpdateHook(
        refreshFromRelease: Bool = false,
        preferReleaseOverLocalBuild: Bool = false
    ) async throws -> FixOperationResult {
        var fetched: [PayloadSyncItem] = []
        var refreshWarnings: [String] = []
        let hasLocalDevHook = FileManager.default.fileExists(
            atPath: locations.runtimeBuildDirectory.appendingPathComponent(AthenaHookManager.dylibName).path
        )
        let hookStatus = hookManager.status()
        let notProtonReady: Bool
        switch hookStatus {
        case .notProtonMissing, .notProtonOutdated:
            notProtonReady = false
        default:
            notProtonReady = true
        }
        let names = [AthenaHookManager.dylibName]
        let effectiveHookManager: AthenaHookManager
        if preferReleaseOverLocalBuild && notProtonReady {
            let cacheDir = locations.payloadCacheDirectory
            fetched = try await fetchMissing(subject: "The Athena hook", names: names) {
                try await payloadRepository.syncPayloads(names: names)
            }
            effectiveHookManager = AthenaHookManager(
                runtimeBuildDirectory: cacheDir,
                fallbackCacheDirectory: cacheDir,
                home: home
            )
        } else {
            effectiveHookManager = hookManager
            if hookManager.needsSourceDownload {
                fetched = try await fetchMissing(subject: "The Athena hook", names: names) {
                    try await payloadRepository.syncPayloads(names: names)
                }
            } else if refreshFromRelease && !hasLocalDevHook && notProtonReady {
                do {
                    fetched = try await payloadRepository.syncPayloads(names: names).filter { $0.action == .downloaded }
                } catch {
                    refreshWarnings.append(
                        "The release could not be checked for a newer hook (\(error.localizedDescription)), so the copy already on this Mac was used."
                    )
                }
            }
        }
        let result = Self.prefixing(try effectiveHookManager.installOrUpdate(), withDownloadsFrom: fetched)
        guard !refreshWarnings.isEmpty else { return result }
        return FixOperationResult(
            succeeded: result.succeeded,
            message: result.message,
            warnings: result.warnings + refreshWarnings
        )
    }

    /// Runs `download` for `names` and turns its failures into errors that say who needed what.
    private func fetchMissing(
        subject: String,
        names: [String],
        download: () async throws -> [PayloadSyncItem]
    ) async throws -> [PayloadSyncItem] {
        guard !names.isEmpty else { return [] }
        let items: [PayloadSyncItem]
        do {
            items = try await download()
        } catch {
            throw AthenaServicesError.payloadDownloadFailed(
                subject: subject,
                payloads: names,
                reason: error.localizedDescription
            )
        }
        let unavailable = items.filter { $0.action == .missingFromIndex }.map(\.fileName)
        if !unavailable.isEmpty {
            throw AthenaServicesError.payloadsNotInRelease(subject: subject, payloads: unavailable.sorted())
        }
        return items.filter { $0.action == .downloaded }
    }

    private static func prefixing(
        _ result: FixOperationResult,
        withDownloadsFrom fetched: [PayloadSyncItem]
    ) -> FixOperationResult {
        guard !fetched.isEmpty else { return result }
        let names = fetched.map(\.fileName).sorted()
        let summary = names.count <= 3
            ? names.joined(separator: ", ")
            : "\(names.count) payloads"
        return FixOperationResult(
            succeeded: result.succeeded,
            message: "Downloaded \(summary). \(result.message)",
            warnings: result.warnings
        )
    }

    /// Downloads the runtime hook and every catalog game's payloads into the verified cache.
    public func syncAllPayloads() async throws -> [PayloadSyncItem] {
        let index = try await payloadRepository.fetchPayloadIndex()
        var results = try await payloadRepository.syncPayloads(names: [AthenaHookManager.dylibName], using: index)
        for manifest in engine.catalog.manifests where !manifest.allPayloads.isEmpty {
            results.append(contentsOf: try await payloadRepository.syncManifestPayloads(for: manifest, using: index))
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

    /// Whether Steam's Launch Options hold `manifest`'s minimal pre-Wine tokens and activate the
    /// runtime hook.
    ///
    /// Reads `localconfig.vdf`, so call it off the main thread.
    public func launchOptionsReport(for manifest: GameManifest) -> LaunchOptionsReport {
        let hooks = hookManager.hookPresence()
        return steamConfig.launchOptionsReport(
            for: manifest,
            useAthenaHook: hooks.prefersAthenaToken,
            legacyHookInstalled: hooks.legacy
        )
    }

    /// Adds `manifest`'s minimal pre-Wine tokens to Steam's Launch Options, keeping the user's own
    /// tokens and arguments, and creating the game's entry when Steam has not recorded one yet.
    ///
    /// - Returns: The line Steam now holds.
    /// - Throws: `SteamConfigError.steamIsRunning` if Steam is open.
    @discardableResult
    public func applyMinimalLaunchOptions(for manifest: GameManifest) throws -> String {
        guard let appId = manifest.steamAppId else {
            throw AthenaServicesError.missingSteamAppId(gameId: manifest.id)
        }
        let hooks = hookManager.hookPresence()
        let minimalLine = SteamConfigManager.minimalLaunchOptions(
            for: manifest,
            useAthenaHook: hooks.prefersAthenaToken
        )
        return try steamConfig.applyMinimalLaunchOptions(minimalLine, for: appId, legacyHookInstalled: hooks.legacy)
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

    // MARK: - Crash Logs & Issue Reporting

    /// Discovers existing crash reports, NotProton Wine logs, and the preferred file-picker
    /// directory for `entry`. Performs filesystem checks, so call off the main thread.
    public func discoverDiagnosticFiles(for entry: LibraryEntry) -> GameDiagnosticFiles {
        engine.diagnostics.discoverDiagnosticFiles(
            for: entry,
            launchersDirectory: RunnerStackStrategy.defaultNotProtonLaunchersDirectory(home: home),
            profilesDirectory: AthenaIdentity.profilesDirectory(home: home)
        )
    }

    /// Assembles a privacy-safe issue report draft and pre-filled GitHub Issue Form URL for the
    /// current host environment and optional `entry`. Performs disk I/O for log discovery/reading,
    /// so call off the main thread.
    public func buildIssueReportDraft(
        readinessChecks: [ReadinessCheck],
        entry: LibraryEntry? = nil,
        compatToolSummary: String? = nil,
        latestCrashDiagnosis: CrashDiagnosis? = nil,
        latestCrashFileName: String? = nil,
        options: IssueReportOptions = IssueReportOptions()
    ) -> IssueReportDraft {
        let gameContext: GameIssueContext? = entry.map { entry in
            let files = discoverDiagnosticFiles(for: entry)
            let wineLogTail: String? = if options.includeWineLogTail, let wineLog = files.wineLog {
                IssueReportBuilder.readSanitizedLogTail(at: wineLog, homePath: home.path)
            } else {
                nil
            }
            return GameIssueContext(
                id: entry.id,
                title: entry.manifest.title,
                steamAppId: entry.manifest.steamAppId,
                fixStatus: entry.fixStatus,
                graphicsBackend: entry.manifest.graphicsBackend,
                compatToolSummary: compatToolSummary,
                activeProfile: entry.activeProfile?.values ?? [:],
                latestCrashDiagnosis: latestCrashDiagnosis,
                latestCrashFileName: latestCrashFileName ?? files.latestCrashReport?.lastPathComponent,
                diagnosticFiles: files,
                wineLogTail: wineLogTail
            )
        }

        let context = IssueReportContext(
            appVersion: AthenaIdentity.version,
            hardware: engine.hardware,
            readinessChecks: readinessChecks,
            selectedGame: gameContext,
            homePath: home.path
        )
        return IssueReportBuilder.buildDraft(context: context, options: options)
    }
}
