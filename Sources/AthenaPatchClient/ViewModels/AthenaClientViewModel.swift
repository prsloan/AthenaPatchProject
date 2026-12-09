// AthenaPatchClient -- MainActor ViewModel mediating between SwiftUI views and AthenaEngine.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import Foundation

enum SidebarSelection: Hashable {
    case game(String)
    case diagnostics
}

struct GameCrashResult: Equatable {
    let sourcePath: String
    let diagnosis: CrashDiagnosis
}

struct GameStallResult: Equatable {
    let sourcePath: String
    let summary: StallLogSummary
}

@MainActor
final class AthenaClientViewModel: ObservableObject, GameExtensionHost {
    @Published var entries: [LibraryEntry] = []
    @Published var selection: SidebarSelection?
    @Published var showUnowned: Bool = false {
        didSet {
            Task { await refreshLibrary() }
        }
    }
    @Published var searchText: String = ""
    @Published var isBusy: Bool = false
    @Published var statusBanner: String?
    @Published var lastError: String?
    @Published var readinessChecks: [ReadinessCheck] = []
    @Published var hookStatus: AthenaHookStatus = .notProtonMissing
    @Published var updateAgentStatus: UpdateAgentStatus = UpdateAgentStatus(
        isEnabled: false,
        plistPath: "",
        intervalSeconds: UpdateAgentManager.defaultIntervalSeconds,
        lastReportPath: "",
        hasLastReport: false
    )
    @Published var lastUpdateReport: UpdateCheckReport?
    @Published var crashResultsByGame: [String: GameCrashResult] = [:]

    let engine: AthenaEngine
    let steamConfig: SteamConfigManager
    let hookManager: AthenaHookManager
    let payloadRepository: PayloadRepository
    let updateAgentManager: UpdateAgentManager
    private(set) lazy var detailExtensions: GameDetailExtensionRegistry = {
        GameDetailExtensionRegistry.default(host: self, runnerStackStrategy: runnerStackStrategy)
    }()
    let repoRoot: URL
    private let runtimeDir: URL
    private let payloadCacheDir: URL
    private let runnerStackStrategy: RunnerStackStrategy

    init(repoRoot: URL? = nil) {
        let resolvedRoot = repoRoot ?? Self.detectRepoRoot()
        self.repoRoot = resolvedRoot
        self.runtimeDir = resolvedRoot.appendingPathComponent("runtime/build", isDirectory: true)
        self.payloadCacheDir = AthenaIdentity.payloadsDirectory()
        let gamesDir = resolvedRoot.appendingPathComponent("games", isDirectory: true)
        let legacyDir = resolvedRoot.appendingPathComponent("legacy/fixes", isDirectory: true)

        let runnerStack = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            fallbackRuntimeDirectory: payloadCacheDir
        )
        self.runnerStackStrategy = runnerStack

        let catalog = (try? GameCatalog.load(from: gamesDir)) ?? GameCatalog(manifests: [])
        let coordinator = InstallCoordinator(strategies: [
            .declarative: DeclarativeManifestStrategy(
                runtimeDirectory: runtimeDir,
                fallbackRuntimeDirectory: payloadCacheDir
            ),
            .runnerStack: runnerStack,
            .legacyScript: LegacyScriptStrategy(scriptsDirectory: legacyDir),
            .notProtonPlugin: NotProtonPluginStrategy(),
        ])
        let hookMgr = AthenaHookManager(
            runtimeBuildDirectory: runtimeDir,
            fallbackCacheDirectory: payloadCacheDir
        )
        self.hookManager = hookMgr
        self.engine = AthenaEngine(
            catalog: catalog,
            discovery: SteamLibraryScanner(),
            profileStore: ProfileStore(),
            coordinator: coordinator,
            hookManager: hookMgr
        )
        self.steamConfig = SteamConfigManager()
        self.payloadRepository = PayloadRepository(
            localBuildDirectory: runtimeDir,
            cacheDirectory: payloadCacheDir
        )
        self.updateAgentManager = UpdateAgentManager()
    }

    var filteredEntries: [LibraryEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.manifest.title.localizedCaseInsensitiveContains(query)
                || $0.manifest.id.localizedCaseInsensitiveContains(query)
                || $0.manifest.graphicsBackend.localizedCaseInsensitiveContains(query)
        }
    }

    var selectedEntry: LibraryEntry? {
        guard case .game(let id) = selection else { return nil }
        return entries.first { $0.id == id }
    }

    func bootstrap() async {
        _ = detailExtensions
        refreshReadiness()
        await refreshLibrary()
        if selection == nil, let first = entries.first {
            selection = .game(first.id)
        }
    }

    func refreshLibrary() async {
        do {
            let loaded = try await engine.loadLibrary(includeUnowned: showUnowned)
            entries = loaded.sorted { lhs, rhs in
                if lhs.isOwnedAndInstalled != rhs.isOwnedAndInstalled {
                    return lhs.isOwnedAndInstalled && !rhs.isOwnedAndInstalled
                }
                return lhs.manifest.title.localizedCaseInsensitiveCompare(rhs.manifest.title) == .orderedAscending
            }
            lastError = nil
        } catch {
            lastError = "Failed to scan Steam library: \(error.localizedDescription)"
        }
    }

    func payloadReadiness(for entry: LibraryEntry) -> [PayloadAvailability] {
        engine.payloadReadiness(
            for: entry.manifest,
            installation: entry.installation,
            runtimeDirectory: runtimeDir,
            fallbackRuntimeDirectory: payloadCacheDir
        )
    }

    func applyRecommended(for entry: LibraryEntry, resetProfileToDefaults: Bool = false) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try await engine.applyRecommended(for: entry, resetProfileToDefaults: resetProfileToDefaults)
            if res.succeeded {
                statusBanner = res.message
                lastError = nil
            } else {
                lastError = res.message
            }
            await refreshLibrary()
            refreshReadiness()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func resetProfileToDefaults(for entry: LibraryEntry) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let updated = try engine.resetProfileToDefaults(for: entry)
            if let updated {
                statusBanner = "Reset \(entry.manifest.title) .env profile to standard defaults (\(updated.values.count) settings)."
            } else {
                statusBanner = "Cleared custom .env overrides for \(entry.manifest.title)."
            }
            lastError = nil
            await refreshLibrary()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func restore(for entry: LibraryEntry, deleteProfile: Bool) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try await engine.restore(for: entry, deleteProfile: deleteProfile)
            if res.succeeded {
                statusBanner = res.message
                lastError = nil
            } else {
                lastError = res.message
            }
            await refreshLibrary()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func revertManagedPatches() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try await engine.revertManagedPatches()
            if res.succeeded {
                statusBanner = res.message
                lastError = nil
            } else {
                lastError = res.message
            }
            await refreshLibrary()
            refreshReadiness()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setProfileValue(_ value: String?, forKey key: String, appId: UInt32) async {
        do {
            _ = try engine.setProfileValue(value, forKey: key, appId: appId)
            statusBanner = value.map { "Updated \(key)=\($0) (applies on next launch — no Steam restart needed)." }
                ?? "Removed \(key) from profile."
            lastError = nil
            await refreshLibrary()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func copyToClipboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusBanner = "Copied \(label) to clipboard."
    }

    func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func refreshReadiness() {
        let checker = SystemReadinessChecker(
            runtimeBuildDirectory: runtimeDir,
            fallbackCacheDirectory: payloadCacheDir
        )
        readinessChecks = checker.runChecks()
        hookStatus = hookManager.status()
        updateAgentStatus = updateAgentManager.status()
    }

    func fetchPayloads(for entry: LibraryEntry? = nil) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let results: [PayloadSyncItem]
            if let entry {
                results = try await payloadRepository.syncManifestPayloads(for: entry.manifest)
            } else {
                var allResults = try await payloadRepository.syncPayloads(names: [AthenaHookManager.dylibName])
                for manifest in engine.catalog.manifests where !manifest.payloads.isEmpty {
                    let manifestResults = try await payloadRepository.syncManifestPayloads(for: manifest)
                    allResults.append(contentsOf: manifestResults)
                }
                results = allResults
            }
            let downloaded = results.filter { $0.action == .downloaded }.count
            let upToDate = results.filter { $0.action == .alreadyUpToDate }.count
            let missing = results.filter { $0.action == .missingFromIndex }.count
            statusBanner = "Payload sync complete: \(downloaded) downloaded, \(upToDate) already cached\(missing > 0 ? ", \(missing) not in release index" : "")."
            lastError = nil
            await refreshLibrary()
            refreshReadiness()
        } catch {
            lastError = "Payload download failed: \(error.localizedDescription)"
        }
    }

    func checkForRemoteUpdates() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let report = try await payloadRepository.checkUpdates(entries: entries, hookManager: hookManager)
            lastUpdateReport = report
            if report.hasUpdates {
                statusBanner = "\(report.updates.count) update(s) available in release \(report.releaseTag)."
            } else {
                statusBanner = "All installed payloads are up to date with release \(report.releaseTag)."
            }
            lastError = nil
        } catch {
            lastError = "Update check failed: \(error.localizedDescription)"
        }
    }

    func setBackgroundUpdateChecker(enabled: Bool) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res: FixOperationResult
            if enabled {
                let cliPath = Self.detectCLIExecutablePath(repoRoot: repoRoot)
                res = try await updateAgentManager.enable(cliExecutablePath: cliPath, repoRootPath: repoRoot.path)
            } else {
                res = try await updateAgentManager.disable()
            }
            if res.succeeded {
                statusBanner = res.message
                lastError = nil
            } else {
                lastError = res.message
            }
            refreshReadiness()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static func detectCLIExecutablePath(repoRoot: URL) -> String {
        let candidates = [
            "/opt/homebrew/bin/\(AthenaIdentity.cliName)",
            "/usr/local/bin/\(AthenaIdentity.cliName)",
            repoRoot.appendingPathComponent(".build/release/\(AthenaIdentity.cliName)").path,
            repoRoot.appendingPathComponent(".build/debug/\(AthenaIdentity.cliName)").path,
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return candidates[0]
    }

    func installOrUpdateAthenaHook() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try hookManager.installOrUpdate()
            if res.succeeded {
                statusBanner = res.message
                lastError = nil
            } else {
                lastError = res.message
            }
            refreshReadiness()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func compatToolStatus(for entry: LibraryEntry) -> CompatToolStatus {
        steamConfig.compatToolStatus(for: entry.manifest)
    }

    func applyRecommendedCompatTool(for entry: LibraryEntry) async {
        guard let appId = entry.manifest.steamAppId else { return }
        guard case .mismatch(_, _, let targetTool, _, _) = steamConfig.compatToolStatus(for: entry.manifest) else {
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            try steamConfig.setCompatTool(targetTool, for: appId)
            statusBanner = "Configured Steam Compatibility Tool for \(entry.manifest.title) → \(targetTool)."
            lastError = nil
            await refreshLibrary()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func launchOptionsInspection(for entry: LibraryEntry) -> LaunchOptionsInspection? {
        guard let appId = entry.manifest.steamAppId else { return nil }
        return steamConfig.inspectLaunchOptions(for: appId)
    }

    func migrateLegacyLaunchOptions(for entry: LibraryEntry) async {
        guard let appId = entry.manifest.steamAppId else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            var required: [String] = []
            let perGameToken = AthenaHookManager.profileConfToken(for: appId)
            if entry.manifest.defaultEnv[perGameToken] == "1" {
                required.append("\(perGameToken)=1")
            }
            let res = try steamConfig.migrateLaunchOptions(
                for: appId,
                into: engine.profileStore,
                requiredTokens: required
            )
            if let updatedProfile = try engine.profileStore.loadProfile(for: appId) {
                try hookManager.syncGameProfilePluginConf(for: entry.manifest, profile: updatedProfile)
            }
            statusBanner = "Migrated \(res.importedKeys.count) setting(s) (\(res.importedKeys.joined(separator: ", "))) from Steam Launch Options into Athena .env."
            lastError = nil
            await refreshLibrary()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func inspectCrashFile(at url: URL, for entry: LibraryEntry) {
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            let diag: CrashDiagnosis
            if let engineName = entry.manifest.crashEngine,
               let specific = engine.diagnostics.diagnoser(forEngine: engineName),
               specific.canDiagnose(fileName: url.lastPathComponent, content: content) {
                diag = specific.diagnose(content)
            } else if let matched = engine.diagnostics.diagnose(fileName: url.lastPathComponent, content: content) {
                diag = matched
            } else {
                diag = CrashDiagnosis(
                    engineName: entry.manifest.crashEngine ?? "Unknown",
                    headline: "No known crash signature matched \(url.lastPathComponent).",
                    details: ["file": url.lastPathComponent]
                )
            }
            crashResultsByGame[entry.id] = GameCrashResult(sourcePath: url.path, diagnosis: diag)
            lastError = nil
        } catch {
            lastError = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func setStatus(_ message: String?) {
        statusBanner = message
    }

    func setError(_ message: String?) {
        lastError = message
    }

    func scanLatestCrash(for entry: LibraryEntry) {
        guard let latest = engine.diagnostics.findLatestCrashReport(for: entry) else {
            statusBanner = "No crash reports found for \(entry.manifest.title) (clean sessions!)."
            return
        }
        inspectCrashFile(at: latest, for: entry)
    }

    static func minimalSteamLaunchOptions(for manifest: GameManifest, useAthenaHook: Bool = false) -> String {
        var tokens: [String] = []
        if manifest.defaultEnv["STEAM_DYLD_INSERT_LIBRARIES"] == "" {
            tokens.append("STEAM_DYLD_INSERT_LIBRARIES=\"\"")
        }
        if manifest.defaultEnv["WINEMSYNC"] == "1" {
            tokens.append("WINEMSYNC=1")
        }
        if let winedebug = manifest.defaultEnv["NOTPROTON_ENV_WINEDEBUG"], !winedebug.isEmpty {
            tokens.append("NOTPROTON_ENV_WINEDEBUG=\(winedebug)")
        }
        if let plugin = manifest.notProtonPlugin {
            let token = "\(plugin.pluginId)=1"
            if !tokens.contains(token) {
                tokens.append(token)
            }
        }
        if let appId = manifest.steamAppId {
            let perGameToken = AthenaHookManager.profileConfToken(for: appId)
            if manifest.defaultEnv[perGameToken] == "1", !tokens.contains("\(perGameToken)=1") {
                tokens.append("\(perGameToken)=1")
            }
        }
        if manifest.defaultEnv["NOTPROTON_MGF_ENGINE"] == "1" || manifest.defaultEnv["NOTPROTON_ATHENA_ENGINE"] == "1" {
            tokens.append(useAthenaHook ? "\(AthenaHookManager.envToken)=1" : "NOTPROTON_MGF_ENGINE=1")
        }
        if manifest.defaultEnv["NOTPROTON_ROSETTA_TRAP_BOOST"] == "1" {
            tokens.append("NOTPROTON_ROSETTA_TRAP_BOOST=1")
        }
        tokens.append("%command%")
        return tokens.joined(separator: " ")
    }

    private static func detectRepoRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["ATHENA_PATCH_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if let bundleRes = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: bundleRes.appendingPathComponent("games").path) {
            return bundleRes
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        if FileManager.default.fileExists(atPath: cwd.appendingPathComponent("games").path) {
            return cwd
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
