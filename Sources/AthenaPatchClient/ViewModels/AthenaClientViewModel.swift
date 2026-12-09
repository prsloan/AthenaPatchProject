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

    /// Every service the client talks to, wired once by `AthenaPatchInterface`.
    /// The view model adds presentation state on top; it does not construct or sequence services itself.
    let services: AthenaServices
    private(set) lazy var detailExtensions: GameDetailExtensionRegistry = {
        GameDetailExtensionRegistry.default(host: self, services: services)
    }()

    /// Host hardware summary shown in the sidebar and in "tuned for your Mac" copy.
    var hardware: HardwareProfile { services.engine.hardware }

    /// - Parameters:
    ///   - services: The wired services to present. Inject a scratch-directory instance in tests and previews.
    ///   - startupIssue: A problem found while loading manifests, shown in the error banner on launch.
    init(services: AthenaServices, startupIssue: String? = nil) {
        self.services = services
        self.lastError = startupIssue
    }

    /// Wires the live services, keeping every valid manifest and reporting any that failed to load
    /// rather than silently presenting an empty library.
    convenience init() {
        let locations = AthenaLocations.resolve()
        let loaded = GameCatalog.loadSkippingInvalid(from: locations.gamesDirectory)
        self.init(
            services: AthenaServices(locations: locations, catalog: loaded.catalog),
            startupIssue: Self.describe(loaded.issues, gamesDirectory: locations.gamesDirectory)
        )
    }

    private static func describe(_ issues: [CatalogLoadIssue], gamesDirectory: URL) -> String? {
        guard !issues.isEmpty else { return nil }
        let detail = issues.map { "\($0.fileName): \($0.reason)" }.joined(separator: " · ")
        return "Could not load \(issues.count) game manifest(s) from \(gamesDirectory.path). \(detail)"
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
            let loaded = try await services.engine.loadLibrary(includeUnowned: showUnowned)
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
        services.payloadReadiness(for: entry)
    }

    /// On-disk location of a game's `.env` profile, for "Reveal in Finder".
    func profileURL(for appId: UInt32) -> URL {
        services.engine.profileStore.profileURL(for: appId)
    }

    /// Whether a crash diagnoser is registered for the game's engine, i.e. whether to show the widget.
    func hasCrashDiagnoser(for entry: LibraryEntry) -> Bool {
        guard let engineName = entry.manifest.crashEngine else { return false }
        return services.engine.diagnostics.diagnoser(forEngine: engineName) != nil
    }

    /// The one-time Steam Launch Options line for `entry`, or `nil` when the game needs none.
    func minimalLaunchOptions(for entry: LibraryEntry) -> String? {
        let isAthenaHookActive: Bool
        if case .upToDate = hookStatus { isAthenaHookActive = true } else { isAthenaHookActive = false }
        let line = SteamConfigManager.minimalLaunchOptions(for: entry.manifest, useAthenaHook: isAthenaHookActive)
        return line == SteamConfigManager.launchCommandPlaceholder ? nil : line
    }

    func applyRecommended(for entry: LibraryEntry, resetProfileToDefaults: Bool = false) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try await services.engine.applyRecommended(for: entry, resetProfileToDefaults: resetProfileToDefaults)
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
            let updated = try services.engine.resetProfileToDefaults(for: entry)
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
            let res = try await services.engine.restore(for: entry, deleteProfile: deleteProfile)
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
            let res = try await services.engine.revertManagedPatches()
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
            _ = try services.engine.setProfileValue(value, forKey: key, appId: appId)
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
        readinessChecks = services.readinessChecker.runChecks()
        hookStatus = services.hookManager.status()
        updateAgentStatus = services.updateAgent.status()
    }

    func fetchPayloads(for entry: LibraryEntry? = nil) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let results: [PayloadSyncItem]
            if let entry {
                results = try await services.payloadRepository.syncManifestPayloads(for: entry.manifest)
            } else {
                results = try await services.syncAllPayloads()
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
            let report = try await services.checkForUpdates(entries: entries)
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
                res = try await services.enableBackgroundUpdateChecker()
            } else {
                res = try await services.updateAgent.disable()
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

    func installOrUpdateAthenaHook() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try services.hookManager.installOrUpdate()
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
        services.steamConfig.compatToolStatus(for: entry.manifest)
    }

    func applyRecommendedCompatTool(for entry: LibraryEntry) async {
        isBusy = true
        defer { isBusy = false }
        do {
            if case .mismatch(_, _, let targetTool, _, _) = try services.applyRecommendedCompatTool(for: entry.manifest) {
                statusBanner = "Configured Steam Compatibility Tool for \(entry.manifest.title) → \(targetTool)."
                lastError = nil
                await refreshLibrary()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func launchOptionsInspection(for entry: LibraryEntry) -> LaunchOptionsInspection? {
        guard let appId = entry.manifest.steamAppId else { return nil }
        return services.steamConfig.inspectLaunchOptions(for: appId)
    }

    func migrateLegacyLaunchOptions(for entry: LibraryEntry) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try services.migrateLaunchOptions(for: entry)
            statusBanner = "Migrated \(res.importedKeys.count) setting(s) (\(res.importedKeys.joined(separator: ", "))) from Steam Launch Options into Athena .env."
            lastError = nil
            await refreshLibrary()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func inspectCrashFile(at url: URL, for entry: LibraryEntry) {
        do {
            let diag = try services.engine.diagnostics.diagnoseFile(at: url, for: entry.manifest)
            crashResultsByGame[entry.id] = GameCrashResult(sourcePath: url.path, diagnosis: diag)
            lastError = nil
        } catch {
            lastError = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func perform(_ operation: @MainActor () async throws -> String?) async {
        isBusy = true
        defer { isBusy = false }
        do {
            if let message = try await operation() {
                statusBanner = message
                lastError = nil
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setStatus(_ message: String?) {
        statusBanner = message
    }

    func setError(_ message: String?) {
        lastError = message
    }

    func scanLatestCrash(for entry: LibraryEntry) {
        guard let latest = services.engine.diagnostics.findLatestCrashReport(for: entry) else {
            statusBanner = "No crash reports found for \(entry.manifest.title) (clean sessions!)."
            return
        }
        inspectCrashFile(at: latest, for: entry)
    }
}
