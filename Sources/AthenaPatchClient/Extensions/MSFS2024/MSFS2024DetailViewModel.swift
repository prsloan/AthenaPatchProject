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
    /// Whether a graphics backend switch is currently in flight.
    private(set) var isSwitchingBackend = false
    /// The latest step of a running FSLTL install. `nil` when none is running.
    private(set) var fsltlProgress: String? = nil
    /// Whether an FSLTL install is running. It is tracked here, not through the host's shared busy
    /// state, so the rest of the app stays usable during a download of several gigabytes.
    private(set) var isInstallingFSLTL = false
    @ObservationIgnored private var fsltlInstallTask: Task<Void, Never>?
    private(set) var isLaunchingVPilot = false
    private(set) var isLaunchingBeyondATC = false
    var beyondATCProgress: String? = nil
    /// Live state of the in-process MSFS 2024 Telemetry & EFB Bridge (Navigraph Simlink + UDP).
    private(set) var telemetryState = TelemetryBridgeState()
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?
    @ObservationIgnored private var telemetryRunToken: UUID?
    @ObservationIgnored private var pendingScrollTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var lastActivateRefreshAt: Date?

    @ObservationIgnored private weak var host: (any GameExtensionHost)?
    @ObservationIgnored private let service: MSFS2024Service

    init(host: any GameExtensionHost, service: MSFS2024Service) {
        self.host = host
        self.service = service
        Self.migrateLegacyVATSIMDefaults(into: service)
    }

    deinit {
        fsltlInstallTask?.cancel()
        telemetryTask?.cancel()
        pendingScrollTask?.cancel()
        reloadTask?.cancel()
    }

    var isBusy: Bool { host?.isBusy ?? false }

    /// Resolves a status or progress message through the host's catalog, falling back to the
    /// English compiled into the key if the host has gone away.
    private func text(_ copy: CopyText) -> String {
        host?.copyText(copy) ?? copy.englishText
    }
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
            return text(Copy.msfs2024.status.graphics.presetApplied(
                preset: preset.displayName,
                currentPreset: state.currentPreset ?? preset.userCfgPresetName
            ))
        }
    }

    func restoreUserCfgBackup(for entry: LibraryEntry) async {
        await host?.perform { [self] in
            updateATC(userCfg: try await runOffMain { [service] in try service.restoreUserCfgBackup(for: entry) })
            await host?.refreshLibrary()
            return text(Copy.msfs2024.status.graphics.backupRestored)
        }
    }

    func applyFlightMode(diagnostic: Bool, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            _ = try await runOffMain { [service] in try service.setFlightMode(diagnostic ? .diagnostic : .clean, for: entry) }
            await host?.refreshLibrary()
            return text(diagnostic ? Copy.msfs2024.status.flightMode.diagnostic : Copy.msfs2024.status.flightMode.clean)
        }
    }

    func applyGraphicsBackend(_ backend: MSFSGraphicsBackend, for entry: LibraryEntry) async {
        isSwitchingBackend = true
        defer { isSwitchingBackend = false }
        await host?.perform { [self] in
            // DLSS and its Frame Generation exist on D3DMetal only: back on vkd3d, UserCfg.opt must
            // not go on asking for them.
            let upscalingReset: MSFSUserCfgState?
            do {
                upscalingReset = try await runOffMain { [service] () -> MSFSUserCfgState? in
                    try service.setGraphicsBackend(backend, for: entry)
                    return backend == .vkd3dMoltenVK ? try service.resetD3DMetalOnlyUpscaling(for: entry) : nil
                }
            } catch {
                // `setGraphicsBackend` may already have written `.env` before the `UserCfg.opt`
                // reset failed; refresh so the selected backend pill never disagrees with disk.
                await host?.refreshLibrary()
                throw error
            }
            if let upscalingReset { updateATC(userCfg: upscalingReset) }
            // D3DMetal 4 + MetalFX relies on the BC1 heap-alias & video-sync hooks in the latest
            // `athena-engine.dylib`; refresh it automatically so upgraders never launch with a
            // stale hook from an earlier release.
            let hookOutcome = backend == .d3dMetalFX
                ? await host?.ensureRuntimeHookUpToDate(for: entry.manifest)
                : nil
            await host?.refreshLibrary()
            switch backend {
            case .d3dMetalFX:
                let base = text(Copy.msfs2024.status.backend.d3dmetal)
                if let hookOutcome, !hookOutcome.warnings.isEmpty {
                    return "\(base) \(hookOutcome.warnings.joined(separator: " "))"
                }
                if let hookOutcome, hookOutcome.succeeded {
                    return "\(base) \(hookOutcome.message)"
                }
                return base
            case .vkd3dMoltenVK:
                return text(upscalingReset == nil
                    ? Copy.msfs2024.status.backend.vkd3d
                    : Copy.msfs2024.status.backend.vkd3dUpscalingReset)
            }
        }
    }

    func applyUpscaling(
        antiAliasing: String,
        dlssMode: String?,
        frameGeneration: String,
        for entry: LibraryEntry
    ) async {
        await host?.perform { [self] in
            let state = try await runOffMain { [service] in
                try service.setUpscaling(
                    antiAliasing: antiAliasing,
                    dlssMode: dlssMode,
                    frameGeneration: frameGeneration,
                    for: entry
                )
            }
            updateATC(userCfg: state)
            await host?.refreshLibrary()
            // What the file now says, not what was asked for.
            let savedAA = state.antiAliasing ?? antiAliasing
            let aaSummary = savedAA.uppercased() == "DLSS"
                ? (state.dlssMode.map { "DLSS \($0)" } ?? "DLSS")
                : savedAA
            let fgSummary = text(state.isDLSSFrameGenEnabled
                ? Copy.msfs2024.status.graphics.frameGenOn
                : Copy.msfs2024.status.graphics.frameGenOff)
            return text(Copy.msfs2024.status.graphics.upscalingApplied(summary: "\(aaSummary) · \(fgSummary)"))
        }
    }

    func scanLatestLog(for entry: LibraryEntry) async {
        let url = service.wineLogURL(for: entry)
        guard let summary = await runOffMain({ [service] in service.analyzeWineLog(for: entry) }) else {
            host?.setStatus(text(Copy.msfs2024.status.log.notFound(path: url.path)))
            return
        }
        logResultsByGame[entry.id] = summary
        host?.setStatus(text(Copy.msfs2024.status.log.analyzed(fileName: url.lastPathComponent)))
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
        guard !Task.isCancelled else { return }
        if atcStatus != latestATC { atcStatus = latestATC }
        if !telemetryState.isRunning {
            telemetryState = latestATC.telemetry
        } else {
            telemetryState.simlinkAppInstalled = latestATC.telemetry.simlinkAppInstalled
            telemetryState.config = latestATC.telemetry.config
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
        host?.setStatus(text(Copy.msfs2024.status.telemetry.yieldedToDaemon))
    }

    /// Coalesced fire-and-forget `reload`, for button actions and post-operation refreshes.
    func refreshATCStatus(for entry: LibraryEntry) {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            await self?.reload(for: entry)
        }
    }

    /// Throttled focus-return refresh so rapid Cmd-Tabbing doesn't stack disk scans.
    func refreshATCStatusOnActivate(for entry: LibraryEntry) {
        let now = Date()
        if let last = lastActivateRefreshAt, now.timeIntervalSince(last) < 5 {
            return
        }
        lastActivateRefreshAt = now
        refreshATCStatus(for: entry)
    }

    func setSimConnect(enabled: Bool, allowLAN: Bool, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            let state = try await runOffMain { [service] in
                try service.setSimConnect(enabled: enabled, allowLAN: allowLAN, for: entry)
            }
            updateATC(simConnect: state)
            refreshATCStatus(for: entry)
            guard enabled else { return text(Copy.msfs2024.status.simConnect.disabled) }
            let port = String(state.port)
            return text(state.lanEnabled
                ? Copy.msfs2024.status.simConnect.enabledLAN(port: port)
                : Copy.msfs2024.status.simConnect.enabledLocal(port: port))
        }
    }

    func setSimulatedAirTraffic(enabled: Bool, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            updateATC(userCfg: try await runOffMain { [service] in
                try service.setSimulatedAirTraffic(enabled: enabled, for: entry)
            })
            return text(enabled ? Copy.msfs2024.status.traffic.enabled : Copy.msfs2024.status.traffic.disabled)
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
                return text(Copy.msfs2024.status.externalATC.enabled)
            }
            return text(change.changedSimConnect
                ? Copy.msfs2024.status.externalATC.disabledSimConnectRestored
                : Copy.msfs2024.status.externalATC.disabledSimConnectKept)
        }
    }

    func installVPilot(for entry: LibraryEntry) async {
        vPilotProgress = text(Copy.msfs2024.status.vPilot.preparing)
        defer { vPilotProgress = nil }
        await host?.perform { [self] in
            let state = try await service.installVPilot(for: entry) { [weak self] step in
                Task { @MainActor in self?.vPilotProgress = step }
            }
            updateATC(vPilot: state)
            refreshATCStatus(for: entry)
            await host?.refreshLibrary()
            return text(Copy.msfs2024.status.vPilot.installed(version: state.installedVersion ?? ""))
        }
    }

    func launchVPilot(for entry: LibraryEntry) async {
        guard let host, !isLaunchingVPilot else { return }
        isLaunchingVPilot = true
        defer { isLaunchingVPilot = false }
        do {
            try await runOffMain { [service] in try service.launchVPilot(for: entry) }
            host.setStatus(text(Copy.msfs2024.status.vPilot.launched))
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
            return text(Copy.msfs2024.status.vPilot.stopped)
        }
    }

    // MARK: - FSLTL Traffic Base Models

    /// Starts the FSLTL install on its own task and returns at once. Whether there is anything to
    /// download, and what a cancelled or failed install leaves behind, is decided by
    /// `MSFS2024Service.installFSLTL`; this only shows the steps and the outcome.
    func installFSLTL(for entry: LibraryEntry) {
        guard !isInstallingFSLTL else { return }
        isInstallingFSLTL = true
        fsltlProgress = text(Copy.msfs2024.status.fsltl.checkingRelease)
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
        fsltlProgress = text(Copy.msfs2024.status.fsltl.cancelling)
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
                host?.setStatus(text(Copy.msfs2024.status.fsltl.installed(version: version)))
            case .alreadyUpToDate:
                host?.setStatus(text(Copy.msfs2024.status.fsltl.alreadyUpToDate(version: result.releaseVersion)))
            }
        case .failure(let error) where error is CancellationError:
            refreshATCStatus(for: entry)
            host?.setError(nil)
            host?.setStatus(text(Copy.msfs2024.status.fsltl.cancelled))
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
            return text(Copy.msfs2024.status.fsltl.removed)
        }
    }

    // MARK: - BeyondATC

    func installBeyondATC(fromInstallerURL installerURL: URL, for entry: LibraryEntry) async {
        beyondATCProgress = text(Copy.msfs2024.status.beyondATC.preparing)
        defer { beyondATCProgress = nil }
        await host?.perform { [self] in
            let state = try await service.installBeyondATC(fromInstallerURL: installerURL, for: entry) { [weak self] step in
                Task { @MainActor in self?.beyondATCProgress = step }
            }
            updateATC(beyondATC: state)
            refreshATCStatus(for: entry)
            return text(Copy.msfs2024.status.beyondATC.installed)
        }
    }

    func installBeyondATCToolbar(fromURL sourceURL: URL, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            let state = try await service.installBeyondATCToolbar(fromURL: sourceURL, for: entry)
            updateATC(beyondATC: state)
            refreshATCStatus(for: entry)
            return text(state.toolbarVersion.map { Copy.msfs2024.status.beyondATC.toolbarInstalledVersion(version: $0) }
                ?? Copy.msfs2024.status.beyondATC.toolbarInstalled)
        }
    }

    func launchBeyondATC(for entry: LibraryEntry) async {
        guard let host, !isLaunchingBeyondATC else { return }
        isLaunchingBeyondATC = true
        defer { isLaunchingBeyondATC = false }
        do {
            try await runOffMain { [service] in try service.launchBeyondATC(for: entry) }
            host.setStatus(text(Copy.msfs2024.status.beyondATC.launched))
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
            return text(Copy.msfs2024.status.beyondATC.stopped)
        }
    }

    // MARK: - Telemetry & EFB Bridge

    func startTelemetryBridge(for entry: LibraryEntry) {
        guard !telemetryState.isRunning, !telemetryDaemonStatus.isEnabled else { return }
        host?.setError(nil)
        let runToken = UUID()
        telemetryRunToken = runToken
        telemetryTask = Task { [weak self, service] in
            do {
                try await service.runTelemetryBridge(for: entry) { [weak self] snapshot in
                    Task { @MainActor in
                        guard let self, self.telemetryRunToken == runToken else { return }
                        self.telemetryState = snapshot
                    }
                }
            } catch is CancellationError {
                // Clean user stop.
            } catch {
                if self?.telemetryRunToken == runToken {
                    self?.host?.setError(error.localizedDescription)
                }
            }
            let finalState = await runOffMain { service.telemetryBridge.inspect() }
            guard let self, self.telemetryRunToken == runToken else { return }
            self.telemetryTask = nil
            self.telemetryRunToken = nil
            self.telemetryState = finalState
        }
        host?.setStatus(text(Copy.msfs2024.status.telemetry.started))
    }

    func stopTelemetryBridge() {
        guard let task = telemetryTask else { return }
        telemetryRunToken = nil
        telemetryTask = nil
        task.cancel()
        host?.setStatus(text(Copy.msfs2024.status.telemetry.stopped))
    }

    func updateTelemetryConfig(_ mutate: (inout TelemetryBridgeConfig) -> Void) {
        var cfg = telemetryState.config
        mutate(&cfg)
        let nextConfig = cfg
        Task { @MainActor [weak self, service] in
            do {
                let saved = try await runOffMain { try service.saveTelemetryBridgeConfig(nextConfig) }
                guard let self else { return }
                self.telemetryState.config = saved
                self.updateATC(telemetry: self.telemetryState)
                self.host?.setError(nil)
            } catch {
                self?.host?.setError(error.localizedDescription)
            }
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
