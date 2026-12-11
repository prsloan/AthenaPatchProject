// AthenaPatchClient -- MainActor view model: presentation state on top of AthenaServices.
// Holds no domain logic. Each action is one library call, run off the main thread, plus the wording shown afterwards.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import Foundation
import Observation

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

/// Facts about one game that cost disk or process work to compute (Steam config parsing, hashing
/// every deployed payload). Loaded off the main thread and cached, so a view body never triggers I/O.
struct GameDetailSnapshot: Equatable, Sendable {
    var compatTool: CompatToolStatus = .notApplicable
    var launchOptions: LaunchOptionsInspection?
    /// `nil` until Steam's config has been read, so nothing is reported missing before then.
    var launchOptionsReport: LaunchOptionsReport?
    var payloads: [PayloadAvailability] = []
}

/// A remaining prerequisite that prevents an installed patch from taking effect on launch.
enum GameSetupIssue: Equatable, Identifiable {
    case hookNotInstalled(detail: String)
    case launchOptionsMissing(missingTokens: [String], minimalLine: String)

    var id: String {
        switch self {
        case .hookNotInstalled: return "hook"
        case .launchOptionsMissing: return "launch-options"
        }
    }

    var summary: String {
        switch self {
        case .hookNotInstalled(let detail):
            return detail
        case .launchOptionsMissing(let missingTokens, _):
            return "Steam Launch Options missing \(missingTokens.joined(separator: " ")) — quit Steam and click Finish Setup, or copy the line below into Steam → Properties → Launch Options."
        }
    }
}

/// A library operation that completed but reported failure in its result.
private struct OperationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private extension FixOperationResult {
    /// The success message, or a thrown error carrying the failure message.
    func successMessage() throws -> String {
        guard succeeded else { throw OperationFailure(message: message) }
        return message
    }
}

@MainActor
@Observable
final class AthenaClientViewModel: GameExtensionHost {
    var entries: [LibraryEntry] = []
    var selection: SidebarSelection?
    var showUnowned: Bool = false {
        didSet {
            Task { await refreshLibrary() }
        }
    }
    var searchText: String = ""
    /// `true` while at least one user-initiated operation is running. Counted, so two overlapping
    /// operations cannot re-enable the controls when only the first one finishes.
    private(set) var isBusy: Bool = false
    var statusBanner: String?
    var warningBanner: String?
    var lastError: String?
    private(set) var readinessChecks: [ReadinessCheck] = []
    private(set) var hookStatus: AthenaHookStatus = .notProtonMissing
    private(set) var updateAgentStatus: UpdateAgentStatus = UpdateAgentStatus(
        isEnabled: false,
        plistPath: "",
        intervalSeconds: UpdateAgentManager.defaultIntervalSeconds,
        lastReportPath: "",
        hasLastReport: false
    )
    /// The latest update check, including one the background job ran while the app was closed.
    private(set) var lastUpdateReport: UpdateCheckReport?
    var crashResultsByGame: [String: GameCrashResult] = [:]
    private var detailSnapshots: [String: GameDetailSnapshot] = [:]

    /// Every service the client talks to, wired once by `AthenaPatchInterface`.
    @ObservationIgnored let services: AthenaServices
    /// Not observed: built once, and `lazy` is not allowed on an observed property.
    @ObservationIgnored private(set) lazy var detailExtensions: GameDetailExtensionRegistry = {
        GameDetailExtensionRegistry.default(host: self, services: services)
    }()

    /// Not observed: views read `isBusy`, which only changes when the count crosses zero.
    @ObservationIgnored private var busyCount = 0 {
        didSet {
            let busy = busyCount > 0
            if isBusy != busy { isBusy = busy }
        }
    }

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

    // MARK: - Derived state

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

    /// The cached snapshot for `entry`, or an empty one until `loadDetailSnapshot` has run.
    func detailSnapshot(for entry: LibraryEntry) -> GameDetailSnapshot {
        detailSnapshots[entry.id] ?? GameDetailSnapshot()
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
        let line = SteamConfigManager.minimalLaunchOptions(
            for: entry.manifest,
            useAthenaHook: hookStatus.isInstalled
        )
        return line == SteamConfigManager.launchCommandPlaceholder ? nil : line
    }

    /// The Launch Options token that loads the runtime hook on this Mac.
    var runtimeHookActivationToken: String {
        SteamConfigManager.runtimeHookActivationToken(useAthenaHook: hookStatus.isInstalled)
    }

    /// Prerequisites still missing for an installed game's patch to actually load at launch
    /// (the Athena runtime hook or required pre-Wine Steam Launch Options).
    func setupIssues(for entry: LibraryEntry) -> [GameSetupIssue] {
        guard entry.isOwnedAndInstalled, entry.fixStatus != .notInstalled else { return [] }
        var issues: [GameSetupIssue] = []

        if entry.manifest.reliesOnNotProtonPlugins && !hookStatus.isInstalled {
            let detail: String
            switch hookStatus {
            case .notProtonMissing:
                detail = "NotProton is missing or incomplete, so Athena's runtime hook cannot load."
            case .notProtonOutdated(let version, _):
                detail = "NotProton \(version) is older than \(NotProtonRequirement.minimumVersion), so Athena's runtime hook cannot load."
            case .notInstalled, .sourceMissing:
                detail = "Athena runtime hook is not installed in NotProton's plugins folder."
            case .upToDate, .updateAvailable:
                detail = ""
            }
            if !detail.isEmpty {
                issues.append(.hookNotInstalled(detail: detail))
            }
        }

        if case .missingTokens(_, let minimalLine, let missing)? = detailSnapshot(for: entry).launchOptionsReport?.status {
            issues.append(.launchOptionsMissing(missingTokens: missing, minimalLine: minimalLine))
        }

        return issues
    }

    // MARK: - Loading

    func bootstrap() async {
        _ = detailExtensions
        await refreshReadiness()
        await refreshLibrary()
        if selection == nil, let first = entries.first {
            selection = .game(first.id)
        }
        await ensureHookInstalledOnLaunch()
    }

    /// Automatically installs or updates the Athena runtime hook on launch whenever NotProton is
    /// ready, so first-time users never have to hunt for the button in System Readiness.
    private func ensureHookInstalledOnLaunch() async {
        guard hookStatus.needsInstallOrUpdate else { return }
        let progress = services.hookManager.needsSourceDownload
            ? "Downloading and installing the Athena runtime hook…"
            : "Installing the Athena runtime hook…"
        busyCount += 1
        defer { busyCount -= 1 }
        do {
            let result = try await showingProgress(progress) {
                try await services.ensureHookInstalledIfReady()
            }
            await refreshReadiness()
            await refreshAllInstalledSnapshots()
            if let result {
                if result.succeeded {
                    statusBanner = result.message
                } else {
                    warningBanner = result.message
                }
            }
        } catch {
            warningBanner = "Could not automatically install the Athena runtime hook: \(error.localizedDescription) You can retry in System Readiness or when applying a patch."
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
        // Anything that refreshes the library may also have changed Steam's config or the deployed
        // payloads, which the entry itself does not reflect. Refresh the selected game first, then
        // any other installed games so sidebar badges accurately flag missing Steam Launch Options.
        if let selectedEntry {
            await loadDetailSnapshot(for: selectedEntry)
        }
        await refreshAllInstalledSnapshots(excluding: selectedEntry?.id)
    }

    private func refreshAllInstalledSnapshots(excluding excludedId: String? = nil) async {
        for entry in entries where entry.isOwnedAndInstalled && entry.id != excludedId {
            await loadDetailSnapshot(for: entry)
        }
    }

    /// Reads Steam's compatibility-tool and launch-option state and verifies deployed payloads for
    /// one game, off the main thread. Views call this from `.task(id:)`.
    func loadDetailSnapshot(for entry: LibraryEntry) async {
        guard entry.isOwnedAndInstalled else { return }
        let snapshot = await runOffMain { [services] in
            GameDetailSnapshot(
                compatTool: services.steamConfig.compatToolStatus(for: entry.manifest),
                launchOptions: entry.manifest.steamAppId.flatMap { services.steamConfig.inspectLaunchOptions(for: $0) },
                launchOptionsReport: services.launchOptionsReport(for: entry.manifest),
                payloads: services.payloadReadiness(for: entry)
            )
        }
        if detailSnapshots[entry.id] != snapshot {
            detailSnapshots[entry.id] = snapshot
        }
    }

    func refreshReadiness() async {
        let (checks, hook, agent, report) = await runOffMain { [services] in
            (
                services.readinessChecker.runChecks(),
                services.hookManager.status(),
                services.updateAgent.status(),
                services.updateAgent.latestReport()
            )
        }
        readinessChecks = checks
        hookStatus = hook
        updateAgentStatus = agent
        if let report {
            lastUpdateReport = report
        }
    }

    // MARK: - Running operations

    /// Runs one user-initiated operation with the busy indicator on.
    /// A returned message replaces the status banner and clears the error banner. A thrown error
    /// goes to the error banner, optionally prefixed with what was being attempted.
    private func run(failurePrefix: String? = nil, _ operation: @MainActor () async throws -> String?) async {
        busyCount += 1
        defer { busyCount -= 1 }
        do {
            if let message = try await operation() {
                statusBanner = message
                warningBanner = nil
                lastError = nil
            }
        } catch {
            lastError = failurePrefix.map { "\($0): \(error.localizedDescription)" } ?? error.localizedDescription
        }
    }

    /// Shows `message` in the status banner while `work` runs. If `work` fails the message is
    /// taken down again, so a stale "Downloading…" never sits beside the error.
    private func showingProgress<T>(_ message: String?, _ work: @MainActor () async throws -> T) async throws -> T {
        guard let message else { return try await work() }
        statusBanner = message
        do {
            return try await work()
        } catch {
            if statusBanner == message { statusBanner = nil }
            throw error
        }
    }

    func perform(_ operation: @MainActor () async throws -> String?) async {
        await run(operation)
    }

    func setStatus(_ message: String?) {
        statusBanner = message
    }

    func setError(_ message: String?) {
        lastError = message
    }

    // MARK: - Fix and profile actions

    func applyRecommended(for entry: LibraryEntry, resetProfileToDefaults: Bool = false) async {
        await run { [self] in
            // Applying downloads whatever the fix (or hook) needs first, so say so while it happens.
            let missingPayloads = entry.isOwnedAndInstalled
                && !services.payloadRepository.missingPayloadSources(for: entry.manifest).isEmpty
            let missingHook = entry.isOwnedAndInstalled
                && entry.manifest.reliesOnNotProtonPlugins
                && services.hookManager.needsSourceDownload
            let progress: String? = if missingPayloads {
                "Downloading the \(entry.manifest.title) patch files…"
            } else if missingHook {
                "Downloading the Athena runtime hook…"
            } else {
                nil
            }
            return try await showingProgress(progress) {
                let result = try await services.applyRecommended(for: entry, resetProfileToDefaults: resetProfileToDefaults)
                await refreshReadiness()
                await refreshLibrary()
                let message = try result.successMessage()
                if !result.warnings.isEmpty {
                    statusBanner = nil
                    lastError = nil
                    warningBanner = "\(message) \(result.warnings.joined(separator: " "))"
                    return nil
                }
                return message
            }
        }
    }

    /// Completes any remaining prerequisites for an already-patched game: installs the Athena
    /// runtime hook if needed and writes minimal Steam Launch Options (or notifies the user if
    /// Steam is still running).
    func finishSetup(for entry: LibraryEntry) async {
        await run { [self] in
            var completed: [String] = []
            var warnings: [String] = []

            if entry.manifest.reliesOnNotProtonPlugins && services.hookManager.status().needsInstallOrUpdate {
                let hookResult = try await showingProgress(
                    services.hookManager.needsSourceDownload ? "Downloading the Athena runtime hook…" : nil
                ) {
                    try await services.installOrUpdateHook()
                }
                if hookResult.succeeded {
                    completed.append("Installed Athena runtime hook.")
                } else {
                    warnings.append(hookResult.message)
                }
            } else if entry.manifest.reliesOnNotProtonPlugins && !services.hookManager.status().isInstalled,
                      let pluginWarning = services.hookManager.notProtonPluginWarning(for: entry.manifest) {
                warnings.append(pluginWarning)
            }

            let report = await runOffMain { [services] in services.launchOptionsReport(for: entry.manifest) }
            if case .missingTokens(_, let minimalLine, let missing) = report.status {
                do {
                    _ = try await runOffMain { [services] in
                        try services.applyMinimalLaunchOptions(for: entry.manifest)
                    }
                    completed.append("Configured Steam Launch Options for \(entry.manifest.title).")
                } catch SteamConfigError.steamIsRunning {
                    warnings.append(
                        "Steam is still running, so Steam Launch Options could not be updated automatically (missing \(missing.joined(separator: " "))). Quit Steam and click Finish Setup again, or paste \(minimalLine) into Steam → Properties → Launch Options."
                    )
                } catch {
                    warnings.append(
                        "Could not update Steam Launch Options automatically (\(error.localizedDescription)). Paste \(minimalLine) into Steam → Properties → Launch Options."
                    )
                }
            }

            await refreshReadiness()
            await refreshLibrary()

            if !warnings.isEmpty {
                statusBanner = nil
                lastError = nil
                warningBanner = (completed + warnings).joined(separator: " ")
                return nil
            }
            return completed.isEmpty ? "\(entry.manifest.title) setup is already complete." : completed.joined(separator: " ")
        }
    }

    func resetProfileToDefaults(for entry: LibraryEntry) async {
        await run { [self] in
            let updated = try await runOffMain { [services] in try services.engine.resetProfileToDefaults(for: entry) }
            await refreshLibrary()
            if let updated {
                return "Reset \(entry.manifest.title) .env profile to standard defaults (\(updated.values.count) settings)."
            }
            return "Cleared custom .env overrides for \(entry.manifest.title)."
        }
    }

    func restore(for entry: LibraryEntry, deleteProfile: Bool) async {
        await run { [self] in
            let result = try await services.engine.restore(for: entry, deleteProfile: deleteProfile)
            await refreshLibrary()
            return try result.successMessage()
        }
    }

    func revertManagedPatches() async {
        await run { [self] in
            let result = try await services.engine.revertManagedPatches()
            await refreshLibrary()
            await refreshReadiness()
            return try result.successMessage()
        }
    }

    /// Not counted as busy: toggles call this in quick succession and must stay responsive.
    func setProfileValue(_ value: String?, forKey key: String, appId: UInt32) async {
        do {
            _ = try await runOffMain { [services] in try services.engine.setProfileValue(value, forKey: key, appId: appId) }
            statusBanner = value.map { "Updated \(key)=\($0) (applies on next launch — no Steam restart needed)." }
                ?? "Removed \(key) from profile."
            lastError = nil
            await refreshLibrary()
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Payloads, updates and the runtime hook

    func fetchPayloads(for entry: LibraryEntry? = nil) async {
        await run(failurePrefix: "Payload download failed") { [self] in
            let results: [PayloadSyncItem]
            if let entry {
                results = try await services.payloadRepository.syncManifestPayloads(for: entry.manifest)
            } else {
                results = try await services.syncAllPayloads()
            }
            await refreshLibrary()
            await refreshReadiness()
            let downloaded = results.filter { $0.action == .downloaded }.count
            let upToDate = results.filter { $0.action == .alreadyUpToDate }.count
            let missing = results.filter { $0.action == .missingFromIndex }.count
            return "Payload sync complete: \(downloaded) downloaded, \(upToDate) already cached\(missing > 0 ? ", \(missing) not in release index" : "")."
        }
    }

    func checkForRemoteUpdates() async {
        await run(failurePrefix: "Update check failed") { [self] in
            let report = try await services.checkForUpdates(entries: entries)
            lastUpdateReport = report
            return report.hasUpdates
                ? "\(report.updates.count) update(s) available in release \(report.releaseTag)."
                : "All installed payloads are up to date with release \(report.releaseTag)."
        }
    }

    func setBackgroundUpdateChecker(enabled: Bool) async {
        await run { [self] in
            let result = enabled
                ? try await services.enableBackgroundUpdateChecker()
                : try await services.updateAgent.disable()
            await refreshReadiness()
            return try result.successMessage()
        }
    }

    func installOrUpdateAthenaHook() async {
        await run { [self] in
            try await showingProgress(services.hookManager.needsSourceDownload ? "Downloading the Athena hook…" : nil) {
                let result = try await services.installOrUpdateHook()
                await refreshReadiness()
                await refreshAllInstalledSnapshots()
                return try result.successMessage()
            }
        }
    }

    // MARK: - Steam configuration

    func applyRecommendedCompatTool(for entry: LibraryEntry) async {
        await run { [self] in
            let status = try await runOffMain { [services] in try services.applyRecommendedCompatTool(for: entry.manifest) }
            guard case .mismatch(_, _, let targetTool, _, _) = status else { return nil }
            await refreshLibrary()
            return "Configured Steam Compatibility Tool for \(entry.manifest.title) → \(targetTool)."
        }
    }

    func migrateLegacyLaunchOptions(for entry: LibraryEntry) async {
        await run { [self] in
            let result = try await runOffMain { [services] in try services.migrateLaunchOptions(for: entry) }
            await refreshLibrary()
            return "Migrated \(result.importedKeys.count) setting(s) (\(result.importedKeys.joined(separator: ", "))) from Steam Launch Options into Athena .env."
        }
    }

    func applyMinimalLaunchOptions(for entry: LibraryEntry) async {
        await run { [self] in
            let line = try await runOffMain { [services] in
                try services.applyMinimalLaunchOptions(for: entry.manifest)
            }
            await refreshLibrary()
            return "Configured Steam Launch Options for \(entry.manifest.title) (\(line))."
        }
    }

    // MARK: - Crash diagnostics

    func inspectCrashFile(at url: URL, for entry: LibraryEntry) async {
        do {
            let diagnosis = try await runOffMain { [services] in
                try services.engine.diagnostics.diagnoseFile(at: url, for: entry.manifest)
            }
            crashResultsByGame[entry.id] = GameCrashResult(sourcePath: url.path, diagnosis: diagnosis)
            lastError = nil
        } catch {
            lastError = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func scanLatestCrash(for entry: LibraryEntry) async {
        let latest = await runOffMain { [services] in services.engine.diagnostics.findLatestCrashReport(for: entry) }
        guard let latest else {
            statusBanner = "No crash reports found for \(entry.manifest.title) (clean sessions!)."
            return
        }
        await inspectCrashFile(at: latest, for: entry)
    }

    // MARK: - System integration

    func copyToClipboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusBanner = "Copied \(label) to clipboard."
    }

    func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
