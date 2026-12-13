// AthenaPatchClient -- Presentation state for the MSFS 2024 cards (DI via GameExtensionHost and MSFS2024Service).
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import Observation
import SwiftUI

/// Sections inside `MSFSATCPanelCard` that `MSFSFlightToolsBar` can deep-link open.
enum MSFSAddOnSection: String, Hashable {
    case shared
    case fsltl
    case beyondATC
    case telemetry
    case vatsim

    var scrollAnchorId: String { "msfs-addon-section-\(rawValue)" }
}

/// Presentation state for the MSFS 2024 cards. Every operation is a single call into
/// `MSFS2024Service`; this type only decides what to show while it runs and what to say afterwards.
@MainActor
@Observable
final class MSFS2024DetailViewModel {
    var logResultsByGame: [String: MSFSLogSummary] = [:]
    private(set) var atcStatus = MSFSATCStatus(
        vPilot: VPilotState(isInstalled: false),
        simConnect: SimConnectState(exists: false),
        userCfg: MSFSUserCfgState(exists: false, filePath: "", hasBackup: false),
        isSimConnectListening: false
    )
    /// `nil` until the first `reload`. Inspecting the runner stack lists directories and runs `pgrep`,
    /// so it is loaded off the main thread and never from a view body.
    private(set) var runnerStack: RunnerStackInspection?
    /// Wine `C:\...` and native macOS paths to MSFS 2024's Roaming folder for SimBrief Downloader.
    private(set) var simBriefPaths: MSFSSimBriefPaths?
    /// Controls expansion of `MSFSATCPanelCard` so quick-launch actions can open setup sections directly.
    var isAddOnsPanelExpanded: Bool = false
    /// Incrementing navigation request targeting a specific section inside `MSFSATCPanelCard`.
    private(set) var addOnSectionRequest: (id: Int, section: MSFSAddOnSection)?
    var vPilotProgress: String? = nil
    /// The latest step of a running FSLTL install. `nil` when none is running.
    private(set) var fsltlProgress: String? = nil
    /// Whether an FSLTL install is running. It is tracked here, not through the host's shared busy
    /// state, so the rest of the app stays usable during a download of several gigabytes.
    private(set) var isInstallingFSLTL = false
    @ObservationIgnored private var fsltlInstallTask: Task<Void, Never>?
    var beyondATCProgress: String? = nil
    /// Live state of the in-process MSFS 2024 Telemetry & EFB Bridge (Navigraph Simlink + UDP).
    private(set) var telemetryState = TelemetryBridgeState()
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?
    @ObservationIgnored private var pendingScrollTask: Task<Void, Never>?

    @ObservationIgnored private weak var host: (any GameExtensionHost)?
    @ObservationIgnored private let service: MSFS2024Service

    init(host: any GameExtensionHost, service: MSFS2024Service) {
        self.host = host
        self.service = service
        Self.migrateLegacyVATSIMDefaults(into: service)
    }

    var isBusy: Bool { host?.isBusy ?? false }
    var hostMemoryGB: Int { host?.hardware.memoryGB ?? 0 }

    var vPilotState: VPilotState { atcStatus.vPilot }
    var beyondATCState: BeyondATCState { atcStatus.beyondATC }
    var fsltlState: FSLTLBaseState { atcStatus.fsltl }
    var telemetryDaemonStatus: TelemetryBridgeAgentStatus { atcStatus.telemetryDaemon }
    /// The daemon's state as shown in the Flight Tools tile and the Telemetry section.
    var telemetryDaemonPhase: TelemetryBridgeDaemonPhase {
        TelemetryBridgeDaemonPhase(
            daemon: atcStatus.telemetryDaemon,
            isSimConnectListening: atcStatus.isSimConnectListening,
            hasAnyOutputEnabled: telemetryState.config.hasAnyOutputEnabled
        )
    }
    var simConnectState: SimConnectState { atcStatus.simConnect }
    var userCfgState: MSFSUserCfgState { atcStatus.userCfg }
    var simConnectListening: Bool { atcStatus.isSimConnectListening }

    func copyToClipboard(_ text: String, label: String) {
        host?.copyToClipboard(text, label: label)
    }

    /// Expands the Add-ons setup card, opens a specific sub-section, and smoothly scrolls the detail
    /// view straight to it once the newly expanded section is laid out.
    func openAddOnSetup(_ section: MSFSAddOnSection, for entry: LibraryEntry) {
        isAddOnsPanelExpanded = true
        let nextId = (addOnSectionRequest?.id ?? 0) + 1
        addOnSectionRequest = (id: nextId, section: section)
        refreshATCStatus(for: entry)
        let anchorId = section.scrollAnchorId
        pendingScrollTask?.cancel()
        pendingScrollTask = Task { @MainActor [weak self] in
            // Wait a brief beat so SwiftUI mounts the expanded card and sub-section before scrolling.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            self?.host?.scrollToSection(anchorId)
        }
    }

    private func updateATC(
        vPilot: VPilotState? = nil,
        beyondATC: BeyondATCState? = nil,
        fsltl: FSLTLBaseState? = nil,
        telemetry: TelemetryBridgeState? = nil,
        telemetryDaemon: TelemetryBridgeAgentStatus? = nil,
        simConnect: SimConnectState? = nil,
        userCfg: MSFSUserCfgState? = nil
    ) {
        atcStatus = MSFSATCStatus(
            vPilot: vPilot ?? atcStatus.vPilot,
            beyondATC: beyondATC ?? atcStatus.beyondATC,
            fsltl: fsltl ?? atcStatus.fsltl,
            telemetry: telemetry ?? atcStatus.telemetry,
            telemetryDaemon: telemetryDaemon ?? atcStatus.telemetryDaemon,
            simConnect: simConnect ?? atcStatus.simConnect,
            userCfg: userCfg ?? atcStatus.userCfg,
            isSimConnectListening: atcStatus.isSimConnectListening
        )
    }

    func setProfileValue(_ value: String?, forKey key: String, appId: UInt32) async {
        await host?.setProfileValue(value, forKey: key, appId: appId)
    }

    // MARK: - Graphics preset and flight mode

    func applyGraphicsPreset(_ preset: MSFSGraphicsPreset, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            let state = try await runOffMain { [service] in try service.applyGraphicsPreset(preset, for: entry) }
            updateATC(userCfg: state)
            await host?.refreshLibrary()
            return "Applied \(preset.displayName) preset to UserCfg.opt (original preserved at UserCfg.opt.athena-backup; Preset=\(state.currentPreset ?? preset.userCfgPresetName))."
        }
    }

    func restoreUserCfgBackup(for entry: LibraryEntry) async {
        await host?.perform { [self] in
            updateATC(userCfg: try await runOffMain { [service] in try service.restoreUserCfgBackup(for: entry) })
            await host?.refreshLibrary()
            return "Restored your original UserCfg.opt settings."
        }
    }

    func applyFlightMode(diagnostic: Bool, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            _ = try await runOffMain { [service] in try service.setFlightMode(diagnostic ? .diagnostic : .clean, for: entry) }
            await host?.refreshLibrary()
            return diagnostic
                ? "Enabled MSFS 2024 Diagnostic Counters (Metal HUD + 1s FPS/Memory + Fault stats)."
                : "Switched MSFS 2024 to Clean Flying Mode (diagnostic HUD & counters off)."
        }
    }

    func scanLatestLog(for entry: LibraryEntry) async {
        let url = service.wineLogURL(for: entry)
        guard let summary = await runOffMain({ [service] in service.analyzeWineLog(for: entry) }) else {
            host?.setStatus("No notproton-wine.log found yet at \(url.path).")
            return
        }
        logResultsByGame[entry.id] = summary
        host?.setStatus("Analyzed \(url.lastPathComponent).")
        host?.setError(nil)
    }

    // MARK: - ATC / SimConnect / VATSIM (vPilot)

    /// Re-reads the runner stack, vPilot, SimConnect, SimBrief paths, and UserCfg.opt off the main thread
    /// (the SimConnect port probe can block briefly).
    func reload(for entry: LibraryEntry) async {
        let (latestATC, latestRunnerStack, latestSimBrief) = await runOffMain(priority: .utility) { [service] in
            (
                service.atcStatus(for: entry),
                service.runnerStackInspection(for: entry),
                service.simBriefExportPaths(for: entry)
            )
        }
        if atcStatus != latestATC { atcStatus = latestATC }
        if !telemetryState.isRunning || telemetryState.simlinkAppInstalled != latestATC.telemetry.simlinkAppInstalled {
            telemetryState = latestATC.telemetry
        }
        if runnerStack != latestRunnerStack { runnerStack = latestRunnerStack }
        if simBriefPaths != latestSimBrief { simBriefPaths = latestSimBrief }
        yieldTelemetryToDaemonIfEnabled()
    }

    /// Lightweight off-main poll for volatile live states (BeyondATC/vPilot running, daemon liveness,
    /// SimConnect TCP reachability) without re-parsing `UserCfg.opt` or scanning FSLTL/runner directories.
    ///
    /// Only the live fields are merged, and into whatever `atcStatus` holds once the poll returns:
    /// an action or a full reload can finish while `pgrep` is still running, and writing the
    /// snapshot taken before it back would undo what that action just showed.
    func pollLiveATCStatus() async {
        let snapshot = atcStatus
        let live = await runOffMain(priority: .utility) { [service] in
            service.liveATCState(for: snapshot)
        }
        let merged = atcStatus.applying(live)
        if atcStatus != merged { atcStatus = merged }
        yieldTelemetryToDaemonIfEnabled()
    }

    /// The daemon can be enabled outside this app (`athena-patch msfs telemetry daemon enable`).
    /// Once it is, an in-app bridge would send every packet a second time, so it steps aside.
    private func yieldTelemetryToDaemonIfEnabled() {
        guard telemetryDaemonStatus.isEnabled, telemetryTask != nil else { return }
        stopTelemetryBridge()
        host?.setStatus("Stopped the in-app Telemetry Bridge: the background daemon is enabled and bridges telemetry itself.")
    }

    /// Fire-and-forget `reload`, for button actions and for use after an operation completes.
    func refreshATCStatus(for entry: LibraryEntry) {
        Task { await reload(for: entry) }
    }

    func setSimConnect(enabled: Bool, allowLAN: Bool, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            let state = try await runOffMain { [service] in
                try service.setSimConnect(enabled: enabled, allowLAN: allowLAN, for: entry)
            }
            updateATC(simConnect: state)
            refreshATCStatus(for: entry)
            guard enabled else { return "Disabled Athena SimConnect.xml configuration." }
            let scope = state.lanEnabled ? "127.0.0.1 + LAN 0.0.0.0:\(state.port)" : "127.0.0.1:\(state.port)"
            return "Enabled MSFS 2024 SimConnect TCP (\(scope)). Restart MSFS 2024 if it was already running."
        }
    }

    func setSimulatedAirTraffic(enabled: Bool, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            updateATC(userCfg: try await runOffMain { [service] in
                try service.setSimulatedAirTraffic(enabled: enabled, for: entry)
            })
            return enabled
                ? "Enabled MSFS 2024 simulated air & parked traffic in UserCfg.opt."
                : "Disabled MSFS 2024 simulated air & parked traffic in UserCfg.opt (recommended for VATSIM)."
        }
    }

    /// One-button External ATC Mode (shared by BeyondATC and VATSIM). What it changes, and how switching
    /// it off undoes that, is defined by `MSFS2024Service.setVATSIMMode` so the CLI behaves identically.
    func setVATSIMMode(enabled: Bool, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            let change = try await runOffMain { [service] in try service.setVATSIMMode(enabled: enabled, for: entry) }
            updateATC(simConnect: change.simConnect, userCfg: change.userCfg)
            refreshATCStatus(for: entry)
            if enabled {
                return "External ATC Mode (BeyondATC / VATSIM) enabled: SimConnect TCP ON and simulated traffic OFF. Set Character Volume to 0% once in MSFS Sound settings."
            }
            return change.changedSimConnect
                ? "External ATC Mode off: simulated traffic re-enabled and SimConnect.xml restored."
                : "External ATC Mode off: simulated traffic re-enabled (SimConnect TCP kept ON as configured)."
        }
    }

    func installVPilot(for entry: LibraryEntry) async {
        vPilotProgress = "Preparing vPilot installation..."
        defer { vPilotProgress = nil }
        await host?.perform { [self] in
            let state = try await service.installVPilot(for: entry) { [weak self] step in
                Task { @MainActor in self?.vPilotProgress = step }
            }
            updateATC(vPilot: state)
            refreshATCStatus(for: entry)
            await host?.refreshLibrary()
            return "Installed vPilot \(state.installedVersion ?? "") with Audio for VATSIM resampler proxy."
        }
    }

    func launchVPilot(for entry: LibraryEntry) async {
        guard let host else { return }
        do {
            try await runOffMain { [service] in try service.launchVPilot(for: entry) }
            host.setStatus("Launched vPilot (VATSIM). Connect after loading into your aircraft in MSFS 2024.")
            host.setError(nil)
            try? await Task.sleep(nanoseconds: 500_000_000)
            refreshATCStatus(for: entry)
        } catch {
            host.setError(error.localizedDescription)
        }
    }

    func stopVPilot(for entry: LibraryEntry) async {
        await host?.perform { [self] in
            await service.stopVPilot()
            refreshATCStatus(for: entry)
            return "Stopped vPilot cleanly."
        }
    }

    // MARK: - FSLTL Traffic Base Models

    /// Starts the FSLTL install on its own task and returns at once. Whether there is anything to
    /// download, and what a cancelled or failed install leaves behind, is decided by
    /// `MSFS2024Service.installFSLTL`; this only shows the steps and the outcome.
    func installFSLTL(for entry: LibraryEntry) {
        guard !isInstallingFSLTL else { return }
        isInstallingFSLTL = true
        fsltlProgress = "Checking the latest FSLTL Base Models release..."
        fsltlInstallTask = Task { [weak self, service] in
            let outcome: Result<FSLTLInstallResult, Error>
            do {
                outcome = .success(try await service.installFSLTL(for: entry) { step in
                    Task { @MainActor in self?.noteFSLTLProgress(step) }
                })
            } catch {
                outcome = .failure(error)
            }
            self?.finishFSLTLInstall(outcome, for: entry)
        }
    }

    /// Stops a running FSLTL install. The library removes what it downloaded and leaves any installed
    /// package untouched; `finishFSLTLInstall` reports that once the task has wound down.
    func cancelFSLTLInstall() {
        guard isInstallingFSLTL, let task = fsltlInstallTask, !task.isCancelled else { return }
        task.cancel()
        fsltlProgress = "Cancelling..."
    }

    /// Progress steps hop to the main actor one by one, so a late one can arrive after the install
    /// ended or was cancelled. Those are dropped rather than shown.
    private func noteFSLTLProgress(_ step: String) {
        guard isInstallingFSLTL, fsltlInstallTask?.isCancelled == false else { return }
        fsltlProgress = step
    }

    private func finishFSLTLInstall(_ outcome: Result<FSLTLInstallResult, Error>, for entry: LibraryEntry) {
        isInstallingFSLTL = false
        fsltlProgress = nil
        fsltlInstallTask = nil
        switch outcome {
        case .success(let result):
            updateATC(fsltl: result.state)
            refreshATCStatus(for: entry)
            host?.setError(nil)
            switch result.outcome {
            case .installed:
                let version = result.state.installedVersion ?? result.releaseVersion
                host?.setStatus("Installed FSLTL Traffic Base Models \(version) into MSFS 2024 Community folder.")
            case .alreadyUpToDate:
                host?.setStatus("FSLTL Traffic Base Models \(result.releaseVersion) is installed and is the latest release. Nothing was downloaded.")
            }
        case .failure(let error) where error is CancellationError:
            refreshATCStatus(for: entry)
            host?.setError(nil)
            host?.setStatus("Cancelled the FSLTL Base Models install. The MSFS 2024 Community folder was left as it was.")
        case .failure(let error):
            refreshATCStatus(for: entry)
            host?.setError(error.localizedDescription)
        }
    }

    func removeFSLTL(for entry: LibraryEntry) async {
        await host?.perform { [self] in
            let state = try await runOffMain { [service] in try service.removeFSLTL(for: entry) }
            updateATC(fsltl: state)
            refreshATCStatus(for: entry)
            return "Removed FSLTL Traffic Base Models from MSFS 2024 Community folder."
        }
    }

    // MARK: - BeyondATC

    func installBeyondATC(fromInstallerURL installerURL: URL, for entry: LibraryEntry) async {
        beyondATCProgress = "Preparing BeyondATC installation..."
        defer { beyondATCProgress = nil }
        await host?.perform { [self] in
            let state = try await service.installBeyondATC(fromInstallerURL: installerURL, for: entry) { [weak self] step in
                Task { @MainActor in self?.beyondATCProgress = step }
            }
            updateATC(beyondATC: state)
            refreshATCStatus(for: entry)
            return "Installed BeyondATC in an isolated Rosetta 2 Wine prefix with SimConnect TCP wired."
        }
    }

    func installBeyondATCToolbar(fromURL sourceURL: URL, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            let state = try await service.installBeyondATCToolbar(fromURL: sourceURL, for: entry)
            updateATC(beyondATC: state)
            refreshATCStatus(for: entry)
            let ver = state.toolbarVersion.map { "v\($0) " } ?? ""
            return "Installed BeyondATC Toolbar \(ver)into MSFS 2024 Community folder."
        }
    }

    func launchBeyondATC(for entry: LibraryEntry) async {
        guard let host else { return }
        do {
            try await runOffMain { [service] in try service.launchBeyondATC(for: entry) }
            host.setStatus("Launched BeyondATC (-force-d3d11). Start a flight in MSFS 2024 and click Fly in BeyondATC.")
            host.setError(nil)
            try? await Task.sleep(nanoseconds: 500_000_000)
            refreshATCStatus(for: entry)
        } catch {
            host.setError(error.localizedDescription)
        }
    }

    func stopBeyondATC(for entry: LibraryEntry) async {
        await host?.perform { [self] in
            await service.stopBeyondATC()
            refreshATCStatus(for: entry)
            return "Stopped BeyondATC cleanly."
        }
    }

    // MARK: - Telemetry & EFB Bridge

    func startTelemetryBridge(for entry: LibraryEntry) {
        guard !telemetryState.isRunning, !telemetryDaemonStatus.isEnabled else { return }
        host?.setError(nil)
        telemetryTask = Task { [weak self, service] in
            do {
                try await service.runTelemetryBridge(for: entry) { [weak self] snapshot in
                    Task { @MainActor in
                        self?.telemetryState = snapshot
                    }
                }
            } catch is CancellationError {
                // Clean user stop.
            } catch {
                self?.host?.setError(error.localizedDescription)
            }
            self?.telemetryTask = nil
            self?.telemetryState = service.telemetryBridge.inspect()
        }
        host?.setStatus("Started MSFS 2024 Telemetry & EFB Bridge (native Simlink + LAN EFB UDP).")
    }

    func stopTelemetryBridge() {
        guard let task = telemetryTask else { return }
        task.cancel()
        telemetryTask = nil
        host?.setStatus("Stopped MSFS 2024 Telemetry & EFB Bridge.")
    }

    func updateTelemetryConfig(_ mutate: (inout TelemetryBridgeConfig) -> Void) {
        var cfg = telemetryState.config
        mutate(&cfg)
        do {
            let saved = try service.saveTelemetryBridgeConfig(cfg)
            telemetryState.config = saved
            updateATC(telemetry: telemetryState)
            host?.setError(nil)
        } catch {
            host?.setError(error.localizedDescription)
        }
    }

    /// Enables or disables the opt-in macOS LaunchAgent that automatically bridges telemetry
    /// whenever MSFS 2024's SimConnect TCP port goes live.
    func setTelemetryDaemon(enabled: Bool, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            let result: FixOperationResult
            if enabled {
                result = try await service.enableTelemetryDaemon(for: entry)
            } else {
                result = try await service.disableTelemetryDaemon()
            }
            let updatedStatus = await runOffMain { [service] in service.telemetryDaemonStatus() }
            updateATC(telemetryDaemon: updatedStatus)
            refreshATCStatus(for: entry)
            if !result.succeeded {
                throw TelemetryDaemonError.failed(result.message)
            }
            // Only stop a running in-app bridge after the background daemon is confirmed enabled,
            // so a failed enable never kills a working in-app telemetry session.
            if enabled && telemetryTask != nil {
                stopTelemetryBridge()
            }
            return result.message
        }
    }

    private enum TelemetryDaemonError: LocalizedError {
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .failed(let msg): return msg
            }
        }
    }

    // MARK: - One-time migration

    /// Earlier builds kept VATSIM Mode's undo state in this app's `UserDefaults`, where the CLI could
    /// not see it. Carry it over to the library's shared record once, then drop the old keys.
    private static func migrateLegacyVATSIMDefaults(
        into service: MSFS2024Service,
        defaults: UserDefaults = .standard
    ) {
        let airKey = "athena.msfs2024.vatsim.savedAirTrafficQty"
        let parkedKey = "athena.msfs2024.vatsim.savedParkedTrafficQty"
        let ownedSimConnectKey = "athena.msfs2024.vatsim.enabledSimConnect"
        let legacyKeys = [airKey, parkedKey, ownedSimConnectKey]
        guard legacyKeys.contains(where: { defaults.object(forKey: $0) != nil }) else { return }
        if service.vatsimModeRecord() == nil {
            let record = MSFSVATSIMModeRecord(
                savedAirTrafficQuantity: defaults.object(forKey: airKey) as? Int,
                savedParkedAircraftQuantity: defaults.object(forKey: parkedKey) as? Int,
                enabledSimConnect: defaults.bool(forKey: ownedSimConnectKey)
            )
            // Keep the old keys if the record cannot be written, so nothing is lost.
            guard (try? service.saveVATSIMModeRecord(record)) != nil else { return }
        }
        legacyKeys.forEach { defaults.removeObject(forKey: $0) }
    }
}
