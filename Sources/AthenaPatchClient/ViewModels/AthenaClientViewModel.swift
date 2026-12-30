// AthenaPatchClient -- MainActor view model: presentation state on top of AthenaServices.
// Holds no domain logic. Each action is one library call, run off the main thread, plus the wording shown afterwards.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import Foundation
import Observation
import UniformTypeIdentifiers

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

enum UpdateCheckDialogState: Equatable {
    case upToDate(version: String, releaseTag: String)
    case appUpdateAvailable(AvailableAppUpdate)
    case relaunchRequired(runningVersion: String, diskVersion: String)
    case failed(String)
}

/// Pending action blocked because Steam is currently open and locks its VDF config files.
enum SteamRunningAction: Equatable {
    case applyRecommended(entry: LibraryEntry, resetProfileToDefaults: Bool, missingTokens: [String])
    case applyReleasePayloads(entry: LibraryEntry, resetProfileToDefaults: Bool, missingTokens: [String])
    /// `hasOtherSteps`: whether setup also lacks something that needs no Steam file (the runtime
    /// hook, the per-game plugin conf), which can be finished while Steam stays open.
    case finishSetup(entry: LibraryEntry, missingTokens: [String], hasOtherSteps: Bool)
    case applyMinimalLaunchOptions(entry: LibraryEntry)
    case applyRecommendedCompatTool(entry: LibraryEntry)
    case migrateLegacyLaunchOptions(entry: LibraryEntry)

    var gameTitle: String {
        switch self {
        case .applyRecommended(let entry, _, _),
             .applyReleasePayloads(let entry, _, _),
             .finishSetup(let entry, _, _),
             .applyMinimalLaunchOptions(let entry),
             .applyRecommendedCompatTool(let entry),
             .migrateLegacyLaunchOptions(let entry):
            return entry.manifest.title
        }
    }

    /// Whether the action has work that touches none of Steam's files, so the user may go ahead
    /// with that part now and add the Steam settings once Steam is closed.
    var canContinueWithoutSteam: Bool {
        switch self {
        case .applyRecommended, .applyReleasePayloads:
            return true
        case .finishSetup(_, _, let hasOtherSteps):
            return hasOtherSteps
        case .applyMinimalLaunchOptions, .applyRecommendedCompatTool, .migrateLegacyLaunchOptions:
            return false
        }
    }
}

/// Facts about one game that cost disk or process work to compute (Steam config parsing, hashing
/// every deployed payload). Loaded off the main thread and cached, so a view body never triggers I/O.
struct GameDetailSnapshot: Equatable, Sendable {
    /// `false` until `loadDetailSnapshot(for:)` has finished reading Steam configs and payload hashes,
    /// so views do not flash a false-positive "Setup Healthy" state on the first frame.
    var isLoaded: Bool = false
    var compatTool: CompatToolStatus = .notApplicable
    var launchOptions: LaunchOptionsInspection?
    /// `nil` until Steam's config has been read, so nothing is reported missing before then.
    var launchOptionsReport: LaunchOptionsReport?
    var payloads: [PayloadAvailability] = []
    /// What a patched game still lacks before its fix takes effect at launch.
    var setupIssues: [GameSetupIssue] = []
    /// Discovered crash reports, NotProton Wine log, and preferred log-picker directory on disk.
    var diagnosticFiles: GameDiagnosticFiles = GameDiagnosticFiles()
}

/// How the app words each remaining prerequisite. The library decides what is missing.
extension GameSetupIssue {
    /// Stable identity for lists; a game has at most one issue of each kind.
    var id: String {
        switch self {
        case .notProtonNotReady: return "notproton"
        case .hookNotInstalled: return "hook"
        case .gamePluginConfMissing: return "plugin-conf"
        case .launchOptionsMissing: return "launch-options"
        }
    }

    var copyText: CopyText {
        switch self {
        case .notProtonNotReady(let reason):
            return Copy.gamedetail.setup.issueNotProton(reason: reason)
        case .hookNotInstalled:
            return Copy.gamedetail.setup.issueHook
        case .gamePluginConfMissing(let fileName):
            return Copy.gamedetail.setup.issueGamePluginConf(fileName: fileName)
        case .launchOptionsMissing(let missingTokens, _):
            return Copy.gamedetail.setup.issueLaunchOptions(missingTokens: missingTokens.joined(separator: " "))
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
            guard showUnowned != oldValue else { return }
            scheduleLibraryRefresh()
        }
    }
    var searchText: String = ""
    /// `true` while at least one user-initiated operation is running. Counted, so two overlapping
    /// operations cannot re-enable the controls when only the first one finishes.
    private(set) var isBusy: Bool = false
    /// Any newer status or error replaces a warning, so a stale one never covers the message for
    /// what the user just did or comes back once that message is dismissed. What the warning said
    /// stays visible on the game's page as "Setup incomplete".
    var statusBanner: String? {
        didSet {
            if statusBanner != nil, warningBanner != nil { warningBanner = nil }
        }
    }
    /// Something finished but left a step for the user. Set it after clearing the other banners.
    var warningBanner: String?
    var lastError: String? {
        didSet {
            if lastError != nil, warningBanner != nil { warningBanner = nil }
        }
    }
    /// Why `locales/` could not be loaded, shown in the error banner until dismissed. Kept apart
    /// from `lastError` because every successful operation clears that, including the library scan
    /// at launch, and this stays true for the whole session.
    var copyCatalogIssue: String?
    private(set) var readinessChecks: [ReadinessCheck] = []
    private(set) var hookStatus: AthenaHookStatus = .notProtonMissing
    /// Which runtime hooks are installed, which decides the activation token shown and written.
    private(set) var hookPresence = RuntimeHookPresence(athena: false, legacy: false)
    private(set) var updateAgentStatus: UpdateAgentStatus = UpdateAgentStatus(
        isEnabled: false,
        plistPath: "",
        intervalSeconds: UpdateAgentManager.defaultIntervalSeconds,
        lastReportPath: "",
        hasLastReport: false
    )
    /// The latest update check, including one the background job ran while the app was closed.
    private(set) var lastUpdateReport: UpdateCheckReport?
    private(set) var installationReport: AppInstallationReport?
    /// Modal dialog state for explicit menu-bar "Check for Updates…" checks.
    var updateCheckDialog: UpdateCheckDialogState?
    /// Modal dialog shown when the user initiates an action that writes Steam VDF files while Steam is open.
    var steamRunningPrompt: SteamRunningAction?
    /// Live snapshot of whether Steam (`steam_osx`) is currently running.
    private(set) var isSteamRunning: Bool = false
    /// Tracks whether the user dismissed the top app-update banner for a specific release tag.
    var dismissedAppUpdateTag: String?
    /// Modal sheet for preparing a privacy-safe GitHub issue report and revealing local logs.
    var showingReportIssueSheet: Bool = false
    /// Game ID pre-selected inside the Report an Issue sheet (`nil` = General / App issue).
    var reportIssueGameId: String?
    /// `true` while scanning/picking/revealing crash or Wine logs so double-clicks cannot open duplicate panels.
    private(set) var isInspectingDiagnostics: Bool = false
    var crashResultsByGame: [String: GameCrashResult] = [:]
    /// Incrementing scroll request targeting a `.id(...)` anchor inside `GameDetailView`'s `ScrollView`.
    private(set) var scrollRequest: (id: Int, targetId: String)?
    private var detailSnapshots: [String: GameDetailSnapshot] = [:]
    @ObservationIgnored private var hasBootstrapped: Bool = false
    @ObservationIgnored private var lastFocusRefreshAt: Date?
    /// Serializes coalesced library refreshes so toggling `showUnowned` rapidly cannot apply stale results.
    @ObservationIgnored private var libraryRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var libraryRefreshGeneration: Int = 0
    /// Serializes rapid `.env` toggle writes per AppID so concurrent clicks never clobber each other.
    @ObservationIgnored private var profileWriteTasks: [UInt32: Task<Void, Never>] = [:]
    /// The pass that refreshes the games other than the selected one, behind `refreshLibrary()`.
    @ObservationIgnored private var otherSnapshotsRefresh: Task<Void, Never>?
    /// When the latest release was last asked about, by the user or automatically.
    @ObservationIgnored private var lastUpdateCheckAt: Date?
    /// How stale the last check may get before returning to the app asks again.
    private static let automaticUpdateCheckInterval: TimeInterval = 6 * 60 * 60

    deinit {
        libraryRefreshTask?.cancel()
        otherSnapshotsRefresh?.cancel()
    }

    /// Available app update that is still strictly newer than the currently running version.
    var activeAppUpdate: AvailableAppUpdate? {
        guard let candidate = lastUpdateReport?.appUpdate,
              SemanticVersion.isNewer(candidate.latestVersion, than: AthenaIdentity.version) else {
            return nil
        }
        return candidate
    }

    /// Release payload differences reported by `lastUpdateReport` for a specific game.
    func remoteUpdates(for entry: LibraryEntry) -> [AvailableUpdateItem] {
        guard let updates = lastUpdateReport?.updates else { return [] }
        return updates.filter { $0.targetId == entry.id }
    }

    /// Release difference reported by `lastUpdateReport` for `athena-engine.dylib`, if any.
    var remoteHookUpdate: AvailableUpdateItem? {
        lastUpdateReport?.updates.first { $0.targetId == "athena-engine-hook" }
    }

    /// Every service the client talks to, wired once by `AthenaPatchInterface`.
    @ObservationIgnored let services: AthenaServices
    /// Suppresses automatic GitHub release checks at launch/focus (used by debug Dev Scenarios).
    @ObservationIgnored private let skipAutomaticRemoteUpdateCheck: Bool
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
    ///   - skipAutomaticRemoteUpdateCheck: Skip quiet background GitHub checks (for isolated dev scenarios).
    init(
        services: AthenaServices,
        startupIssue: String? = nil,
        skipAutomaticRemoteUpdateCheck: Bool = false
    ) {
        self.services = services
        self.skipAutomaticRemoteUpdateCheck = skipAutomaticRemoteUpdateCheck
        self.lastError = startupIssue
        self.copyCatalogIssue = Self.describeCopyFailure(services)
        if let copyCatalogIssue {
            FileHandle.standardError.write(Data((copyCatalogIssue + "\n").utf8))
        }
    }

    /// Wires the live services, keeping every valid manifest and reporting any that failed to load
    /// rather than silently presenting an empty library.
    convenience init() {
        let locations = AthenaLocations.resolve()
        let loaded = GameCatalog.loadSkippingInvalid(from: locations.gamesDirectory)
        let services = AthenaServices(locations: locations, catalog: loaded.catalog)
        self.init(
            services: services,
            startupIssue: Self.describe(
                loaded.issues,
                gamesDirectory: locations.gamesDirectory,
                copy: services.copyCatalog
            )
        )
    }

    /// A broken `locales/` file does not blank the UI (every key carries its English text), but the
    /// person who edited it needs to know their change was not picked up.
    private static func describeCopyFailure(_ services: AthenaServices) -> String? {
        guard let reason = services.copyCatalog.loadFailure else { return nil }
        // The catalog failed to load, so this renders from the English compiled into the key.
        return services.copyCatalog.text(Copy.app.startup.copyCatalogFailed(
            path: services.locations.localesDirectory.path,
            reason: reason
        ))
    }

    private static func describe(_ issues: [CatalogLoadIssue], gamesDirectory: URL, copy: CopyCatalog) -> String? {
        guard !issues.isEmpty else { return nil }
        let detail = issues.map { "\($0.fileName): \($0.reason)" }.joined(separator: " · ")
        return copy.text(Copy.app.startup.manifestsFailed(
            count: String(issues.count),
            path: gamesDirectory.path,
            detail: detail
        ))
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
            useAthenaHook: hookPresence.prefersAthenaToken
        )
        return line == SteamConfigManager.launchCommandPlaceholder ? nil : line
    }

    /// The Launch Options token that loads the runtime hook on this Mac.
    var runtimeHookActivationToken: String {
        SteamConfigManager.runtimeHookActivationToken(useAthenaHook: hookPresence.prefersAthenaToken)
    }

    /// What a patched game still lacks before its fix takes effect at launch (a usable NotProton,
    /// the Athena runtime hook, or Steam Launch Options), from the cached snapshot.
    func setupIssues(for entry: LibraryEntry) -> [GameSetupIssue] {
        detailSnapshot(for: entry).setupIssues
    }

    // MARK: - Loading

    func bootstrap() async {
        lastFocusRefreshAt = Date()
        _ = detailExtensions
        await refreshReadiness()
        await refreshLibrary()
        if selection == nil, let first = entries.first {
            selection = .game(first.id)
        }
        hasBootstrapped = true
        await ensureHookInstalledOnLaunch()
        await reportLastUpdateOutcome()
        if !skipAutomaticRemoteUpdateCheck {
            await checkForUpdatesQuietly()
        }
    }

    /// Says once, at the first launch after an in-app update, whether it took. A failure replaces
    /// whatever the banner shows: the user was promised a new version and did not get it.
    private func reportLastUpdateOutcome() async {
        let outcome = await runOffMain { [services] in services.appSelfUpdater.consumeUpdateOutcome() }
        switch outcome {
        case .succeeded(let version):
            if statusBanner == nil, warningBanner == nil, lastError == nil {
                statusBanner = copyText(Copy.app.status.appUpdated(clientName: AthenaIdentity.clientName, version: version))
            }
        case .failed(let targetVersion, _, let reason, let logFilePath):
            statusBanner = nil
            warningBanner = copyText(Copy.app.failure.appUpdateIncomplete(
                targetVersion: targetVersion,
                reason: reason,
                logFilePath: logFilePath
            ))
        case nil:
            break
        }
    }

    /// Asks for the latest release without the busy indicator or any banner of its own: the
    /// app-update bar and System Readiness show the result. A failure (offline at launch) is
    /// silent, and leaves the previous report in place.
    private func checkForUpdatesQuietly() async {
        lastUpdateCheckAt = Date()
        guard let report = try? await services.checkForUpdates(entries: entries) else { return }
        lastUpdateReport = report
    }

    /// Installs the Athena runtime hook on launch when NotProton is ready and no hook is installed
    /// yet, so first-time users never have to hunt for the button in System Readiness. A hook
    /// that is already installed is left alone; System Readiness offers its update.
    private func ensureHookInstalledOnLaunch() async {
        guard hookStatus.needsFirstInstall else { return }
        busyCount += 1
        defer { busyCount -= 1 }
        let needsDownload = await runOffMain { [services] in services.hookManager.needsSourceDownload }
        let progress = copyText(needsDownload
            ? Copy.app.status.hookDownloadingAndInstalling
            : Copy.app.status.hookInstalling)
        do {
            let result = try await showingProgress(progress) {
                try await services.ensureHookInstalledIfReady()
            }
            await refreshReadiness()
            await refreshAllInstalledSnapshots()
            if let result, result.succeeded {
                statusBanner = result.message
            } else {
                // Take the progress text down first, or it would reappear when the warning is dismissed.
                statusBanner = nil
                warningBanner = result?.message
            }
        } catch {
            warningBanner = copyText(Copy.app.failure.hookAutoInstall(reason: error.localizedDescription))
        }
    }

    private func scheduleLibraryRefresh() {
        libraryRefreshTask?.cancel()
        libraryRefreshTask = Task { [weak self] in
            await self?.refreshLibrary()
        }
    }

    func refreshLibrary() async {
        let includeUnowned = showUnowned
        libraryRefreshGeneration += 1
        let generation = libraryRefreshGeneration
        do {
            let loaded = try await services.engine.loadLibrary(includeUnowned: includeUnowned)
            guard !Task.isCancelled,
                  generation == libraryRefreshGeneration,
                  includeUnowned == showUnowned else {
                return
            }
            entries = loaded.sorted { lhs, rhs in
                if lhs.isOwnedAndInstalled != rhs.isOwnedAndInstalled {
                    return lhs.isOwnedAndInstalled && !rhs.isOwnedAndInstalled
                }
                return lhs.manifest.title.localizedCaseInsensitiveCompare(rhs.manifest.title) == .orderedAscending
            }
            if case .game(let selectedId) = selection,
               !entries.contains(where: { $0.id == selectedId }) {
                selection = entries.first.map { .game($0.id) }
            }
            lastError = nil
        } catch {
            guard generation == libraryRefreshGeneration else { return }
            lastError = copyText(Copy.app.failure.libraryScan(reason: error.localizedDescription))
        }
        // Anything that refreshes the library may also have changed Steam's config or the deployed
        // payloads, which the entry itself does not reflect. Refresh the selected game first, then
        // any other installed games so sidebar badges accurately flag missing Steam Launch Options.
        if let selectedEntry {
            await loadDetailSnapshot(for: selectedEntry)
        }
        guard !Task.isCancelled, generation == libraryRefreshGeneration else { return }
        // The other games are refreshed behind this call, so it returns once the selected game is
        // current. One pass at a time: a newer refresh replaces the pass before it, which then
        // stops and writes nothing more, so an older reading never lands on top of a newer one.
        let excludedId = selectedEntry?.id
        otherSnapshotsRefresh?.cancel()
        otherSnapshotsRefresh = Task { [weak self] in
            await self?.refreshAllInstalledSnapshots(excluding: excludedId)
        }
    }

    private func refreshAllInstalledSnapshots(excluding excludedId: String? = nil) async {
        for entry in entries where entry.isOwnedAndInstalled && entry.id != excludedId {
            if Task.isCancelled { return }
            await loadDetailSnapshot(for: entry)
        }
    }

    /// Reads Steam's compatibility-tool and launch-option state and verifies deployed payloads for
    /// one game, off the main thread. Views call this from `.task(id:)`.
    func loadDetailSnapshot(for entry: LibraryEntry) async {
        guard entry.isOwnedAndInstalled else { return }
        let (snapshot, steamRunning) = await runOffMain { [services] in
            let report = services.launchOptionsReport(for: entry.manifest)
            let snap = GameDetailSnapshot(
                isLoaded: true,
                compatTool: services.steamConfig.compatToolStatus(for: entry.manifest),
                launchOptions: entry.manifest.steamAppId.flatMap { services.steamConfig.inspectLaunchOptions(for: $0) },
                launchOptionsReport: report,
                payloads: services.payloadReadiness(for: entry),
                setupIssues: services.setupIssues(for: entry, launchOptions: report),
                diagnosticFiles: services.discoverDiagnosticFiles(for: entry)
            )
            return (snap, services.isSteamRunning)
        }
        // Cancelled while it was read: something newer is on its way, or nobody is looking.
        if Task.isCancelled { return }
        isSteamRunning = steamRunning
        if detailSnapshots[entry.id] != snapshot {
            detailSnapshots[entry.id] = snapshot
        }
    }

    func refreshReadiness() async {
        let (checks, hook, presence, agent, report, installReport, steamRunning) = await runOffMain { [services] in
            (
                services.readinessChecker.runChecks(),
                services.hookManager.status(),
                services.hookManager.hookPresence(),
                services.updateAgent.status(),
                services.updateAgent.latestReport(),
                services.appInspector.inspect(),
                services.isSteamRunning
            )
        }
        readinessChecks = checks
        hookStatus = hook
        hookPresence = presence
        updateAgentStatus = agent
        installationReport = installReport
        isSteamRunning = steamRunning
        if let report {
            lastUpdateReport = report
        }
    }

    func recheckSteamRunning() async {
        let running = await runOffMain { [services] in services.isSteamRunning }
        isSteamRunning = running
        if let selectedEntry {
            await loadDetailSnapshot(for: selectedEntry)
        }
    }

    func rescanLibrary() async {
        busyCount += 1
        defer { busyCount -= 1 }
        await refreshReadiness()
        await refreshLibrary()
    }

    /// Lightweight check when returning focus to the app: immediately detects a newer bundle
    /// replaced on disk (e.g. after `brew upgrade` in Terminal) and gently rescans after a gap.
    func handleAppBecameActive() async {
        guard hasBootstrapped else { return }
        let now = Date()
        let (installReport, steamRunning) = await runOffMain { [services] in
            (services.appInspector.inspect(), services.isSteamRunning)
        }
        installationReport = installReport
        isSteamRunning = steamRunning
        if let last = lastFocusRefreshAt, now.timeIntervalSince(last) < 15 {
            return
        }
        lastFocusRefreshAt = now
        if !isBusy {
            await refreshReadiness()
            await refreshLibrary()
        }
        // An app left open for days still learns about a release. `bootstrap()` makes the first
        // check, so nothing happens here until that one has been started.
        if !skipAutomaticRemoteUpdateCheck,
           let lastCheck = lastUpdateCheckAt,
           now.timeIntervalSince(lastCheck) >= Self.automaticUpdateCheckInterval {
            await checkForUpdatesQuietly()
        }
    }

    // MARK: - Running operations

    /// Runs one user-initiated operation with the busy indicator on.
    /// A returned message replaces the status banner and clears the error banner. A thrown error
    /// goes to the error banner, optionally wrapped by `failure` to say what was being attempted
    /// (pass a generated key that takes the reason, such as `Copy.app.failure.payloadDownload`).
    private func run(
        failure: ((String) -> CopyText)? = nil,
        _ operation: @MainActor () async throws -> String?
    ) async {
        busyCount += 1
        defer { busyCount -= 1 }
        do {
            if let message = try await operation() {
                statusBanner = message
                warningBanner = nil
                lastError = nil
            }
        } catch {
            let reason = error.localizedDescription
            lastError = failure.map { copyText($0(reason)) } ?? reason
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

    func copyText(_ text: CopyText) -> String {
        services.copyCatalog.text(text)
    }

    // MARK: - Fix and profile actions

    func applyRecommended(
        for entry: LibraryEntry,
        resetProfileToDefaults: Bool = false,
        skipSteamCheck: Bool = false
    ) async {
        // Busy before the first suspension, so a second click cannot start this again while the
        // Steam check below is still running.
        busyCount += 1
        defer { busyCount -= 1 }
        if !skipSteamCheck, entry.isOwnedAndInstalled {
            let (steamRunning, missingTokens) = await runOffMain { [services] in
                (services.isSteamRunning, services.missingLaunchOptionsTokens(for: entry.manifest))
            }
            isSteamRunning = steamRunning
            if steamRunning, let missingTokens {
                steamRunningPrompt = .applyRecommended(
                    entry: entry,
                    resetProfileToDefaults: resetProfileToDefaults,
                    missingTokens: missingTokens
                )
                return
            }
        }
        await run { [self] in
            // Applying downloads whatever the fix (or hook) needs first, so say so while it happens.
            let (missingPayloads, missingHook) = await runOffMain { [services] in
                let payloadsMissing = entry.isOwnedAndInstalled
                    && !services.payloadRepository.missingPayloadSources(for: entry.manifest).isEmpty
                let hookMissing = entry.isOwnedAndInstalled
                    && entry.manifest.reliesOnNotProtonPlugins
                    && services.hookManager.needsSourceDownload
                return (payloadsMissing, hookMissing)
            }
            let progress: String? = if missingPayloads {
                copyText(Copy.gamedetail.status.downloadingPatchFiles(title: entry.manifest.title))
            } else if missingHook {
                copyText(Copy.app.status.hookDownloading)
            } else {
                nil
            }
            return try await showingProgress(progress) {
                let result = try await services.applyRecommended(for: entry, resetProfileToDefaults: resetProfileToDefaults)
                let message = try await present(result)
                if !remoteUpdates(for: entry).isEmpty {
                    await checkForUpdatesQuietly()
                }
                return message
            }
        }
    }

    /// Downloads the canonical release payloads for `entry` and installs them directly from the
    /// verified cache (bypassing any local developer build in `runtime/build/`), then re-checks
    /// updates quietly so sidebar and System Readiness clear immediately.
    func applyReleasePayloads(
        for entry: LibraryEntry,
        resetProfileToDefaults: Bool = false,
        skipSteamCheck: Bool = false
    ) async {
        // Busy before the first suspension: see `applyRecommended(for:resetProfileToDefaults:skipSteamCheck:)`.
        busyCount += 1
        defer { busyCount -= 1 }
        if !skipSteamCheck, entry.isOwnedAndInstalled {
            let (steamRunning, missingTokens) = await runOffMain { [services] in
                (services.isSteamRunning, services.missingLaunchOptionsTokens(for: entry.manifest))
            }
            isSteamRunning = steamRunning
            if steamRunning, let missingTokens {
                steamRunningPrompt = .applyReleasePayloads(
                    entry: entry,
                    resetProfileToDefaults: resetProfileToDefaults,
                    missingTokens: missingTokens
                )
                return
            }
        }
        await run(failure: Copy.app.failure.releasePatchUpdate) { [self] in
            try await showingProgress(copyText(Copy.gamedetail.status.downloadingReleasePatch(title: entry.manifest.title))) {
                let result = try await services.applyReleasePayloads(
                    for: entry,
                    resetProfileToDefaults: resetProfileToDefaults
                )
                let message = try await present(result)
                await checkForUpdatesQuietly()
                return message
            }
        }
    }

    /// Completes what a patched game still lacks, without touching its files: installs the Athena
    /// runtime hook if it is missing, regenerates any missing `.runnerStack` plugin conf, and adds
    /// the minimal Steam Launch Options.
    ///
    /// With Steam open and Launch Options missing, this asks the user to quit Steam first. Pass
    /// `skipSteamCheck` to finish the steps that need no Steam file anyway; the Launch Options
    /// then stay reported as missing.
    func finishSetup(for entry: LibraryEntry, skipSteamCheck: Bool = false) async {
        // Busy before the first suspension: see `applyRecommended(for:resetProfileToDefaults:skipSteamCheck:)`.
        busyCount += 1
        defer { busyCount -= 1 }
        if !skipSteamCheck {
            let (steamRunning, missingTokens, issues) = await runOffMain { [services] in
                (
                    services.isSteamRunning,
                    services.missingLaunchOptionsTokens(for: entry.manifest),
                    services.setupIssues(for: entry)
                )
            }
            isSteamRunning = steamRunning
            if steamRunning, let missingTokens {
                let hasOtherSteps = issues.contains { issue in
                    if case .launchOptionsMissing = issue { return false }
                    return issue.canBeFinishedAutomatically
                }
                steamRunningPrompt = .finishSetup(
                    entry: entry,
                    missingTokens: missingTokens,
                    hasOtherSteps: hasOtherSteps
                )
                return
            }
        }
        await run { [self] in
            let progress = entry.manifest.reliesOnNotProtonPlugins && services.hookManager.needsSourceDownload
                ? copyText(Copy.app.status.hookDownloading)
                : nil
            return try await showingProgress(progress) {
                try await present(await services.finishSetup(for: entry))
            }
        }
    }

    /// Runs `pending` again from its Steam check, for the dialog's Retry button.
    ///
    /// Takes the action from the dialog instead of reading `steamRunningPrompt`: dismissing the
    /// dialog clears that property before a task started by one of its buttons gets to run.
    func retrySteamBlockedAction(_ pending: SteamRunningAction) async {
        steamRunningPrompt = nil
        switch pending {
        case .applyRecommended(let entry, let reset, _):
            await applyRecommended(for: entry, resetProfileToDefaults: reset)
        case .applyReleasePayloads(let entry, let reset, _):
            await applyReleasePayloads(for: entry, resetProfileToDefaults: reset)
        case .finishSetup(let entry, _, _):
            await finishSetup(for: entry)
        case .applyMinimalLaunchOptions(let entry):
            await applyMinimalLaunchOptions(for: entry)
        case .applyRecommendedCompatTool(let entry):
            await applyRecommendedCompatTool(for: entry)
        case .migrateLegacyLaunchOptions(let entry):
            await migrateLegacyLaunchOptions(for: entry)
        }
    }

    /// Runs the part of `pending` that touches none of Steam's files, leaving Steam open. The
    /// Launch Options stay missing, so the result warns about them and setup stays incomplete.
    func continueWithoutSteam(_ pending: SteamRunningAction) async {
        steamRunningPrompt = nil
        switch pending {
        case .applyRecommended(let entry, let reset, _):
            await applyRecommended(for: entry, resetProfileToDefaults: reset, skipSteamCheck: true)
        case .applyReleasePayloads(let entry, let reset, _):
            await applyReleasePayloads(for: entry, resetProfileToDefaults: reset, skipSteamCheck: true)
        case .finishSetup(let entry, _, _):
            await finishSetup(for: entry, skipSteamCheck: true)
        case .applyMinimalLaunchOptions, .applyRecommendedCompatTool, .migrateLegacyLaunchOptions:
            break
        }
    }

    /// Refreshes what the operation may have changed, then returns its message for the status
    /// banner, or shows it in the warning banner (and returns `nil`) when a step is left over.
    private func present(_ result: FixOperationResult) async throws -> String? {
        await refreshReadiness()
        await refreshLibrary()
        let message = try result.successMessage()
        guard !result.warnings.isEmpty else { return message }
        statusBanner = nil
        lastError = nil
        warningBanner = ([message] + result.warnings).joined(separator: " ")
        return nil
    }

    func resetProfileToDefaults(for entry: LibraryEntry) async {
        await run { [self] in
            let updated = try await runOffMain { [services] in try services.engine.resetProfileToDefaults(for: entry) }
            await refreshLibrary()
            if let updated {
                return copyText(Copy.gamedetail.status.profileReset(
                    title: entry.manifest.title,
                    count: String(updated.values.count)
                ))
            }
            return copyText(Copy.gamedetail.status.profileOverridesCleared(title: entry.manifest.title))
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
    /// Writes are serialized per `appId` so rapid clicks never race on read-modify-write, and only
    /// the mutated entry's `activeProfile` is updated in-place to avoid rescanning the whole library.
    func setProfileValue(_ value: String?, forKey key: String, appId: UInt32) async {
        let previous = profileWriteTasks[appId]
        let task = Task { @MainActor [weak self] in
            if let previous {
                await previous.value
            }
            guard let self else { return }
            do {
                let updatedProfile = try await runOffMain { [services] in
                    try services.engine.setProfileValue(value, forKey: key, appId: appId)
                }
                if let idx = self.entries.firstIndex(where: { $0.manifest.steamAppId == appId }) {
                    let persistedProfile: GameProfile? = updatedProfile.values.isEmpty ? nil : updatedProfile
                    self.entries[idx] = self.entries[idx].withActiveProfile(persistedProfile)
                }
                self.statusBanner = self.copyText(value.map { Copy.gamedetail.status.profileValueUpdated(key: key, value: $0) }
                    ?? Copy.gamedetail.status.profileValueRemoved(key: key))
                self.lastError = nil
            } catch {
                self.lastError = error.localizedDescription
            }
        }
        profileWriteTasks[appId] = task
        await task.value
    }

    func ensureRuntimeHookUpToDate(for manifest: GameManifest) async -> FixOperationResult? {
        let result = await services.ensureRuntimeHookUpToDate(for: manifest)
        if result != nil {
            await refreshReadiness()
            if remoteHookUpdate != nil {
                await checkForUpdatesQuietly()
            }
        }
        return result
    }

    // MARK: - Payloads, updates and the runtime hook

    func fetchPayloads(for entry: LibraryEntry? = nil) async {
        await run(failure: Copy.app.failure.payloadDownload) { [self] in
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
            return copyText(missing > 0
                ? Copy.app.status.payloadSyncCompleteWithMissing(
                    downloaded: String(downloaded),
                    upToDate: String(upToDate),
                    missing: String(missing)
                )
                : Copy.app.status.payloadSyncComplete(downloaded: String(downloaded), upToDate: String(upToDate)))
        }
    }

    func checkForRemoteUpdates(presentDialog: Bool = false) async {
        let installReport = await runOffMain { [services] in services.appInspector.inspect() }
        installationReport = installReport
        if presentDialog, installReport.needsRelaunchForDiskUpdate, let diskVer = installReport.diskVersionAtRunningBundle {
            updateCheckDialog = .relaunchRequired(runningVersion: installReport.runningVersion, diskVersion: diskVer)
            return
        }

        busyCount += 1
        defer { busyCount -= 1 }
        lastUpdateCheckAt = Date()
        do {
            let report = try await services.checkForUpdates(entries: entries)
            lastUpdateReport = report
            if let appUpdate = activeAppUpdate {
                dismissedAppUpdateTag = nil
                if presentDialog {
                    updateCheckDialog = .appUpdateAvailable(appUpdate)
                }
                statusBanner = copyText(Copy.app.status.appUpdateAvailable(
                    clientName: AthenaIdentity.clientName,
                    latestVersion: appUpdate.latestVersion,
                    currentVersion: appUpdate.currentVersion
                ))
                warningBanner = nil
                lastError = nil
            } else {
                if presentDialog {
                    updateCheckDialog = .upToDate(version: AthenaIdentity.version, releaseTag: report.releaseTag)
                }
                statusBanner = copyText(report.updates.isEmpty
                    ? Copy.app.status.upToDate(
                        clientName: AthenaIdentity.clientName,
                        version: AthenaIdentity.version,
                        releaseTag: report.releaseTag
                    )
                    : Copy.app.status.upToDateWithPatchUpdates(
                        clientName: AthenaIdentity.clientName,
                        releaseTag: report.releaseTag,
                        count: String(report.updates.count)
                    ))
                warningBanner = nil
                lastError = nil
            }
        } catch {
            lastError = copyText(Copy.app.failure.updateCheck(reason: error.localizedDescription))
            if presentDialog {
                updateCheckDialog = .failed(error.localizedDescription)
            }
        }
    }

    func installAppUpdate(_ update: AvailableAppUpdate) async {
        await run(failure: Copy.app.failure.appUpdate) { [self] in
            try await showingProgress(copyText(Copy.app.status.preparingAppUpdate(
                clientName: AthenaIdentity.clientName,
                version: update.latestVersion
            ))) {
                let currentInstall = await runOffMain { [services] in services.appInspector.inspect() }
                installationReport = currentInstall
                let plan = try await services.appSelfUpdater.scheduleUpdate(to: update, inspection: currentInstall)
                statusBanner = plan.summary
                // Give SwiftUI one beat to paint the progress message, then quit cleanly so the
                // detached updater helper can swap/upgrade the bundle and relaunch.
                try? await Task.sleep(nanoseconds: 250_000_000)
                NSApplication.shared.terminate(nil)
                return plan.summary
            }
        }
    }

    func relaunchForDiskUpdate() async {
        await run(failure: Copy.app.failure.relaunch) { [self] in
            let currentInstall = await runOffMain { [services] in services.appInspector.inspect() }
            installationReport = currentInstall
            guard let appPath = currentInstall.runningBundlePath else {
                throw OperationFailure(message: copyText(Copy.app.failure.relaunchBundleNotFound))
            }
            let targetVer = currentInstall.diskVersionAtRunningBundle ?? currentInstall.runningVersion
            let plan = try await runOffMain { [services] in
                try services.appSelfUpdater.scheduleRelaunch(appBundlePath: appPath, targetVersion: targetVer)
            }
            statusBanner = plan.summary
            try? await Task.sleep(nanoseconds: 200_000_000)
            NSApplication.shared.terminate(nil)
            return plan.summary
        }
    }

    func cleanupDuplicateBundle(_ bundle: DiscoveredAppBundle) async {
        await run(failure: Copy.app.failure.cleanup) { [self] in
            let result = try await services.appSelfUpdater.cleanupDuplicateBundle(bundle)
            await refreshReadiness()
            return try result.successMessage()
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

    func installOrUpdateAthenaHook(preferReleaseOverLocalBuild: Bool = false) async {
        await run { [self] in
            let hasRemoteHookUpdate = remoteHookUpdate != nil
            let shouldRefresh: Bool
            switch hookStatus {
            case .updateAvailable:
                shouldRefresh = true
            default:
                shouldRefresh = hasRemoteHookUpdate || preferReleaseOverLocalBuild
            }
            let needsSourceDownload = await runOffMain { [services] in services.hookManager.needsSourceDownload }
            return try await showingProgress(
                (needsSourceDownload || shouldRefresh)
                    ? copyText(Copy.app.status.hookDownloadingForUpdate)
                    : nil
            ) {
                let result = try await services.installOrUpdateHook(
                    refreshFromRelease: shouldRefresh,
                    preferReleaseOverLocalBuild: preferReleaseOverLocalBuild
                )
                if hasRemoteHookUpdate || preferReleaseOverLocalBuild {
                    // The saved report still lists the hook; ask again so it stops offering an
                    // update that has just been installed.
                    await checkForUpdatesQuietly()
                }
                await refreshReadiness()
                await refreshAllInstalledSnapshots()
                let message = try result.successMessage()
                guard !result.warnings.isEmpty else { return message }
                statusBanner = nil
                lastError = nil
                warningBanner = ([message] + result.warnings).joined(separator: " ")
                return nil
            }
        }
    }

    // MARK: - Steam configuration

    func applyRecommendedCompatTool(for entry: LibraryEntry) async {
        // Busy before the first suspension: see `applyRecommended(for:resetProfileToDefaults:skipSteamCheck:)`.
        busyCount += 1
        defer { busyCount -= 1 }
        let steamRunning = await runOffMain { [services] in services.isSteamRunning }
        isSteamRunning = steamRunning
        if steamRunning {
            steamRunningPrompt = .applyRecommendedCompatTool(entry: entry)
            return
        }
        await run { [self] in
            let status = try await runOffMain { [services] in try services.applyRecommendedCompatTool(for: entry.manifest) }
            guard case .mismatch(_, _, let targetTool, _, _) = status else { return nil }
            await refreshLibrary()
            return copyText(Copy.gamedetail.status.compatToolConfigured(
                title: entry.manifest.title,
                targetTool: targetTool
            ))
        }
    }

    func migrateLegacyLaunchOptions(for entry: LibraryEntry) async {
        // Busy before the first suspension: see `applyRecommended(for:resetProfileToDefaults:skipSteamCheck:)`.
        busyCount += 1
        defer { busyCount -= 1 }
        let steamRunning = await runOffMain { [services] in services.isSteamRunning }
        isSteamRunning = steamRunning
        if steamRunning {
            steamRunningPrompt = .migrateLegacyLaunchOptions(entry: entry)
            return
        }
        await run { [self] in
            let result = try await runOffMain { [services] in try services.migrateLaunchOptions(for: entry) }
            await refreshLibrary()
            return copyText(Copy.gamedetail.status.launchOptionsMigrated(
                count: String(result.importedKeys.count),
                keys: result.importedKeys.joined(separator: ", ")
            ))
        }
    }

    func applyMinimalLaunchOptions(for entry: LibraryEntry) async {
        // Busy before the first suspension: see `applyRecommended(for:resetProfileToDefaults:skipSteamCheck:)`.
        busyCount += 1
        defer { busyCount -= 1 }
        let steamRunning = await runOffMain { [services] in services.isSteamRunning }
        isSteamRunning = steamRunning
        if steamRunning {
            steamRunningPrompt = .applyMinimalLaunchOptions(entry: entry)
            return
        }
        await run { [self] in
            let line = try await runOffMain { [services] in
                try services.applyMinimalLaunchOptions(for: entry.manifest)
            }
            await refreshLibrary()
            return copyText(Copy.gamedetail.status.launchOptionsConfigured(title: entry.manifest.title, line: line))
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
            lastError = copyText(Copy.common.error.readFailed(
                fileName: url.lastPathComponent,
                reason: error.localizedDescription
            ))
        }
    }

    private func refreshDiagnosticFiles(for entry: LibraryEntry) async -> GameDiagnosticFiles {
        let files = await runOffMain { [services] in services.discoverDiagnosticFiles(for: entry) }
        if var snap = detailSnapshots[entry.id], snap.diagnosticFiles != files {
            snap.diagnosticFiles = files
            detailSnapshots[entry.id] = snap
        }
        return files
    }

    func scanLatestCrash(for entry: LibraryEntry) async {
        guard !isInspectingDiagnostics else { return }
        isInspectingDiagnostics = true
        defer { isInspectingDiagnostics = false }
        let files = await refreshDiagnosticFiles(for: entry)
        guard let latest = files.latestCrashReport else {
            statusBanner = copyText(Copy.gamedetail.status.noCrashReports(title: entry.manifest.title))
            return
        }
        await inspectCrashFile(at: latest, for: entry)
    }

    /// Opens an `NSOpenPanel` positioned directly inside the game's crash-report or NotProton log
    /// folder so users don't have to hunt through hidden `~/Library/Application Support` paths.
    func pickAndInspectCrashLog(for entry: LibraryEntry) async {
        guard !isInspectingDiagnostics else { return }
        isInspectingDiagnostics = true
        defer { isInspectingDiagnostics = false }
        let files = await refreshDiagnosticFiles(for: entry)
        let panel = NSOpenPanel()
        panel.title = copyText(Copy.gamedetail.crash.inspectLogPanelTitle)
        panel.message = copyText(Copy.gamedetail.crash.inspectLogPanelMessage(title: entry.manifest.title))
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = false
        var allowed: [UTType] = [.xml, .plainText, .log, .json]
        if let ipsType = UTType(filenameExtension: "ips") {
            allowed.append(ipsType)
        }
        panel.allowedContentTypes = allowed
        if let startDir = files.preferredPickerDirectory {
            panel.directoryURL = startDir
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await inspectCrashFile(at: url, for: entry)
    }

    /// Reveals the best available crash report or Wine log folder for `entry` in Finder.
    func revealPrimaryLogs(for entry: LibraryEntry) async {
        guard !isInspectingDiagnostics else { return }
        isInspectingDiagnostics = true
        defer { isInspectingDiagnostics = false }
        let files = await refreshDiagnosticFiles(for: entry)
        if let crash = files.latestCrashReport {
            Finder.reveal(crash)
        } else if let dir = files.crashReportDirectory {
            Finder.openDirectory(dir)
        } else if let wineLog = files.wineLog {
            Finder.reveal(wineLog)
        } else if let dir = files.wineLogDirectory {
            Finder.openDirectory(dir)
        } else {
            statusBanner = copyText(Copy.gamedetail.status.noLogsFound(title: entry.manifest.title))
        }
    }

    // MARK: - Issue reporting

    func openReportIssueSheet(for entry: LibraryEntry? = nil) {
        if let entry {
            reportIssueGameId = entry.isOwnedAndInstalled ? entry.id : nil
        } else if case .game(let id) = selection,
                  entries.first(where: { $0.id == id })?.isOwnedAndInstalled == true {
            reportIssueGameId = id
        } else {
            reportIssueGameId = nil
        }
        showingReportIssueSheet = true
    }

    func buildIssueReportDraft(
        gameId: String?,
        options: IssueReportOptions
    ) async -> IssueReportDraft {
        let entry = gameId.flatMap { id in entries.first(where: { $0.id == id && $0.isOwnedAndInstalled }) }
        let cachedSnap = entry.flatMap { detailSnapshots[$0.id] }
        let crashResult = entry.flatMap { crashResultsByGame[$0.id] }
        let checks = readinessChecks
        let crashFileName = crashResult.map { URL(fileURLWithPath: $0.sourcePath).lastPathComponent }
        return await runOffMain { [services] in
            let compatStatus: CompatToolStatus? = entry.map { e in
                if let snap = cachedSnap, snap.isLoaded {
                    return snap.compatTool
                }
                return services.steamConfig.compatToolStatus(for: e.manifest)
            }
            let compatSummary: String? = compatStatus.flatMap { status in
                switch status {
                case .configured(let activeTool, _, _): return activeTool
                case .mismatch(let activeTool, _, _, _, _): return activeTool
                case .toolMissing, .notApplicable: return nil
                }
            }
            return services.buildIssueReportDraft(
                readinessChecks: checks,
                entry: entry,
                compatToolSummary: compatSummary,
                latestCrashDiagnosis: crashResult?.diagnosis,
                latestCrashFileName: crashFileName,
                options: options
            )
        }
    }

    // MARK: - System integration

    func copyToClipboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusBanner = copyText(Copy.app.status.copiedToClipboard(label: label))
    }

    func scrollToSection(_ sectionId: String) {
        let nextId = (scrollRequest?.id ?? 0) + 1
        scrollRequest = (id: nextId, targetId: sectionId)
    }

    func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
