// AthenaPatchClient -- Feature-scoped MSFS 2024 ViewModel & UI extension (DI via GameExtensionHost).
//   1. Runner Stack, MoltenVK hb5 Cache & Dev Mode card (diagnostic counters live behind Dev Mode)
//   2. Strictly opt-in Graphics Preset helper (High / Medium / Low on UserCfg.opt with backup & restore)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import SwiftUI

/// Presentation state for the MSFS 2024 cards. Every operation is a single call into
/// `MSFS2024Service`; this type only decides what to show while it runs and what to say afterwards.
@MainActor
final class MSFS2024DetailViewModel: ObservableObject {
    @Published var logResultsByGame: [String: MSFSLogSummary] = [:]
    @Published private(set) var atcStatus = MSFSATCStatus(
        vPilot: VPilotState(isInstalled: false),
        simConnect: SimConnectState(exists: false),
        userCfg: MSFSUserCfgState(exists: false, filePath: "", hasBackup: false),
        isSimConnectListening: false
    )
    /// `nil` until the first `reload`. Inspecting the runner stack lists directories and runs `pgrep`,
    /// so it is loaded off the main thread and never from a view body.
    @Published private(set) var runnerStack: RunnerStackInspection?
    @Published var vPilotProgress: String? = nil

    private weak var host: (any GameExtensionHost)?
    private let service: MSFS2024Service

    init(host: any GameExtensionHost, service: MSFS2024Service) {
        self.host = host
        self.service = service
        Self.migrateLegacyVATSIMDefaults(into: service)
    }

    var isBusy: Bool { host?.isBusy ?? false }
    var hostMemoryGB: Int { host?.hardware.memoryGB ?? 0 }

    var vPilotState: VPilotState { atcStatus.vPilot }
    var simConnectState: SimConnectState { atcStatus.simConnect }
    var userCfgState: MSFSUserCfgState { atcStatus.userCfg }
    var simConnectListening: Bool { atcStatus.isSimConnectListening }

    private func updateATC(
        vPilot: VPilotState? = nil,
        simConnect: SimConnectState? = nil,
        userCfg: MSFSUserCfgState? = nil
    ) {
        atcStatus = MSFSATCStatus(
            vPilot: vPilot ?? atcStatus.vPilot,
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

    /// Re-reads the runner stack, vPilot, SimConnect, and UserCfg.opt off the main thread
    /// (the SimConnect port probe can block briefly).
    func reload(for entry: LibraryEntry) async {
        let (latestATC, latestRunnerStack) = await runOffMain(priority: .utility) { [service] in
            (service.atcStatus(for: entry), service.runnerStackInspection(for: entry))
        }
        if atcStatus != latestATC { atcStatus = latestATC }
        if runnerStack != latestRunnerStack { runnerStack = latestRunnerStack }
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

    /// One-button VATSIM Mode. What it changes, and how switching it off undoes that, is defined by
    /// `MSFS2024Service.setVATSIMMode` so the CLI behaves identically.
    func setVATSIMMode(enabled: Bool, for entry: LibraryEntry) async {
        await host?.perform { [self] in
            let change = try await runOffMain { [service] in try service.setVATSIMMode(enabled: enabled, for: entry) }
            updateATC(simConnect: change.simConnect, userCfg: change.userCfg)
            refreshATCStatus(for: entry)
            if enabled {
                return "VATSIM Mode enabled: SimConnect TCP ON and simulated traffic OFF. Set Character Volume to 0% once in MSFS Sound settings."
            }
            return change.changedSimConnect
                ? "VATSIM Mode off: simulated traffic re-enabled and SimConnect.xml restored."
                : "VATSIM Mode off: simulated traffic re-enabled (SimConnect TCP kept ON as configured)."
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

@MainActor
struct MSFS2024DetailExtension: GameDetailExtension {
    let extensionId = "msfs-2024"
    let viewModel: MSFS2024DetailViewModel

    func detailSections(for entry: LibraryEntry) -> AnyView? {
        AnyView(
            VStack(alignment: .leading, spacing: 18) {
                MSFSRunnerAndDevModeCard(entry: entry, viewModel: viewModel)
                MSFSGraphicsPresetCard(entry: entry, viewModel: viewModel)
                MSFSATCPanelCard(entry: entry, viewModel: viewModel)
            }
            // One load for all three cards. `entry` changes whenever the library is refreshed
            // (for example after a profile edit), which re-runs it.
            .task(id: entry) { [viewModel] in
                await viewModel.reload(for: entry)
            }
        )
    }

    func diagnosticActions(for entry: LibraryEntry) -> AnyView? {
        AnyView(
            Button("Analyze Wine Log") {
                Task { await viewModel.scanLatestLog(for: entry) }
            }
            .buttonStyle(.bordered)
        )
    }

    func diagnosticResultView(for entry: LibraryEntry) -> AnyView? {
        AnyView(MSFSLogResultContainer(entryId: entry.id, viewModel: viewModel))
    }
}

private struct MSFSLogResultContainer: View {
    let entryId: String
    @ObservedObject var viewModel: MSFS2024DetailViewModel

    var body: some View {
        if let summary = viewModel.logResultsByGame[entryId] {
            MSFSLogSummaryView(summary: summary)
        }
    }
}

// MARK: - Runner Stack Health & Dev Mode Card

private struct MSFSRunnerAndDevModeCard: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: MSFS2024DetailViewModel
    @AppStorage("athena.msfs2024.devMode") private var devModeEnabled: Bool = false

    private static let unloadedInspection = RunnerStackInspection(
        runnerCloneExists: false,
        runnerClonePath: "",
        sharedRunnerPath: nil,
        materializedDirectories: [:],
        moltenVKCacheFormat: nil,
        moltenVKCacheDirectory: nil,
        activeCacheFileCount: 0,
        savedCacheFileCount: 0,
        isGameRunning: false
    )

    var body: some View {
        // Placeholder values are only on screen (redacted) until the first load finishes.
        let isLoaded = viewModel.runnerStack != nil
        let inspection = viewModel.runnerStack ?? Self.unloadedInspection
        let appId = entry.manifest.steamAppId ?? MSFS2024.steamAppId
        let env = entry.activeProfile?.values ?? [:]
        let diagActive = entry.activeProfile.map(MSFSFlightMode.current(in:)) == .diagnostic

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("MSFS 2024 Runner Stack & Diagnostics", systemImage: "airplane.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Toggle("Dev Mode", isOn: $devModeEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(devModeEnabled ? AthenaTheme.gold : AthenaTheme.muted)
                    .help("Show MoltenVK/Wine diagnostic switches and frame/memory log analyzers.")
            }

            HStack(spacing: 10) {
                statusPill(
                    title: "Runner Clone",
                    value: inspection.runnerCloneExists ? "Ready" : "Launch once in Steam",
                    tint: inspection.runnerCloneExists ? AthenaTheme.emerald : AthenaTheme.amber
                )

                let aarch64Mat = inspection.materializedDirectories["lib/aarch64"] ?? false
                statusPill(
                    title: "lib/aarch64",
                    value: aarch64Mat ? "APFS Isolated" : "Auto-clones on Apply",
                    tint: aarch64Mat ? AthenaTheme.emerald : AthenaTheme.muted
                )

                let cacheFmt = inspection.moltenVKCacheFormat ?? "hb5"
                statusPill(
                    title: "MoltenVK \(cacheFmt) Cache",
                    value: "\(inspection.activeCacheFileCount) active / \(inspection.savedCacheFileCount) saved",
                    tint: inspection.activeCacheFileCount > 0 ? AthenaTheme.emerald : AthenaTheme.muted
                )

                statusPill(
                    title: "Flight Mode",
                    value: diagActive ? "Diagnostic" : "Clean Flying",
                    tint: diagActive ? AthenaTheme.amber : AthenaTheme.violet
                )
            }
            .redacted(reason: isLoaded ? [] : .placeholder)

            if inspection.isGameRunning {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AthenaTheme.amber)
                    Text("FlightSimulator2024.exe is currently running. Quit the simulator before applying or restoring runner stack files.")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.amber)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.amber.opacity(0.12))
                )
            }

            if devModeEnabled {
                Divider().overlay(AthenaTheme.border)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Developer & Telemetry Switches")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AthenaTheme.gold)
                        Spacer()
                        Button("Clean Flying Mode") {
                            Task { await viewModel.applyFlightMode(diagnostic: false, for: entry) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(viewModel.isBusy)

                        Button("Enable Diagnostic Counters") {
                            Task { await viewModel.applyFlightMode(diagnostic: true, for: entry) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AthenaTheme.gold)
                        .foregroundStyle(.black)
                        .controlSize(.small)
                        .disabled(viewModel.isBusy)
                    }

                    HStack(spacing: 16) {
                        devToggle("Metal HUD", key: "MTL_HUD_ENABLED", onVal: "1", offVal: nil, appId: appId, env: env)
                        devToggle("1s FPS/Mem Stats", key: "HB_MVK_BARRIERSTAT", onVal: "1", offVal: nil, appId: appId, env: env)
                        devToggle("Fault Counters", key: "HB_FAULTSTAT", onVal: "1", offVal: nil, appId: appId, env: env)
                        devToggle("Verbose MVK Log", key: "MVK_CONFIG_LOG_LEVEL", onVal: "2", offVal: "1", appId: appId, env: env)
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task { await viewModel.scanLatestLog(for: entry) }
                        } label: {
                            Label("Read Latest Wine Log", systemImage: "doc.text.magnifyingglass")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)

                        if let cacheDir = inspection.moltenVKCacheDirectory {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cacheDir)])
                            } label: {
                                Label("Reveal MVK Cache", systemImage: "folder")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if let summary = viewModel.logResultsByGame[entry.id] {
                        MSFSLogSummaryView(summary: summary)
                    }
                }
            }
        }
        .athenaCard()
    }

    private func devToggle(
        _ title: String,
        key: String,
        onVal: String,
        offVal: String?,
        appId: UInt32,
        env: [String: String]
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { env[key] == onVal },
            set: { enabled in
                Task { await viewModel.setProfileValue(enabled ? onVal : offVal, forKey: key, appId: appId) }
            }
        ))
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(.caption.weight(.medium))
        .foregroundStyle(.white)
    }

    private func statusPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
            Text(value)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.canvas.opacity(0.65))
        )
    }
}

// MARK: - Optional Graphics Preset Helper (UserCfg.opt)

private struct MSFSGraphicsPresetCard: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: MSFS2024DetailViewModel
    @State private var isExpanded: Bool = false

    var body: some View {
        let state = viewModel.userCfgState

        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .frame(width: 12)
                    Label("Graphics Preset Helper", systemImage: "slider.horizontal.3")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Optional")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AthenaTheme.surfaceElevated))
                    Spacer()
                    if state.exists {
                        Text(state.currentPreset.map { "In-game: \($0)" } ?? "In-game managed")
                            .font(.caption.monospaced())
                            .foregroundStyle(AthenaTheme.muted)
                    } else {
                        Text("UserCfg.opt not found")
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                HStack(alignment: .top) {
                    Text("Athena Patch never modifies UserCfg.opt automatically. Leave untouched to manage graphics in-game, or pick a curated Apple Silicon preset below (your resolution, monitor, VR, and Packages path are always preserved).")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if state.exists {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: state.filePath)])
                        } label: {
                            Label("Reveal UserCfg.opt", systemImage: "doc.text")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if !state.exists {
                    Text("UserCfg.opt was not found in the Wine prefix yet. Launch MSFS 2024 once via Steam to generate it.")
                        .font(.callout)
                        .foregroundStyle(AthenaTheme.muted)
                } else {
                    HStack(spacing: 14) {
                        infoTag(label: "Current Preset", value: state.currentPreset ?? "Custom")
                        if let aa = state.antiAliasing {
                            infoTag(label: "AA", value: aa)
                        }
                        if let fsr = state.fsrMode {
                            infoTag(label: "FSR", value: fsr)
                        }
                        if let lod = state.terrainLoD {
                            infoTag(label: "Terrain LoD", value: String(format: "%.2f", lod))
                        }
                        if let rt = state.raytracedShadows {
                            infoTag(label: "RT Shadows", value: rt ? "On" : "Off")
                        }
                        if let vsync = state.vsync {
                            infoTag(label: "VSync", value: vsync ? "On" : "Off")
                        }
                    }

                    let recommendedPreset = MSFSGraphicsPreset.recommended(forMemoryGB: viewModel.hostMemoryGB)
                    HStack(spacing: 10) {
                        ForEach(MSFSGraphicsPreset.allCases) { preset in
                            let isActive = state.matchedAthenaPreset == preset
                            let isRecommended = viewModel.hostMemoryGB > 0 && preset == recommendedPreset
                            Button {
                                Task { await viewModel.applyGraphicsPreset(preset, for: entry) }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 5) {
                                        Text(preset.displayName)
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(isActive ? .black : .white)
                                        if isRecommended {
                                            Text("Rec · \(viewModel.hostMemoryGB) GB")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(isActive ? .black.opacity(0.85) : AthenaTheme.gold)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(
                                                    Capsule().fill(isActive ? Color.black.opacity(0.12) : AthenaTheme.gold.opacity(0.16))
                                                )
                                        }
                                        Spacer()
                                        if isActive {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.black)
                                        }
                                    }
                                    Text(preset.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(isActive ? .black.opacity(0.8) : AthenaTheme.muted)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isActive ? AthenaTheme.gold : AthenaTheme.canvas.opacity(0.75))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(isActive ? AthenaTheme.gold : AthenaTheme.border, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.isBusy)
                        }
                    }

                    if state.hasBackup {
                        HStack {
                            Label("Original UserCfg.opt backup preserved", systemImage: "checkmark.shield.fill")
                                .font(.caption)
                                .foregroundStyle(AthenaTheme.emerald)
                            Spacer()
                            Button {
                                Task { await viewModel.restoreUserCfgBackup(for: entry) }
                            } label: {
                                Label("Restore My Original Settings", systemImage: "arrow.uturn.backward")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .disabled(viewModel.isBusy)
                        }
                    }
                }
            }
        }
        .athenaCard()
    }

    private func infoTag(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
            Text(value)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(.white)
        }
    }
}

// MARK: - Wine Log Telemetry Summary

private struct MSFSLogSummaryView: View {
    let summary: MSFSLogSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("NotProton / MoltenVK Telemetry", systemImage: "chart.xyaxis.line")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthenaTheme.gold)
                Spacer()
                Text(URL(fileURLWithPath: summary.sourcePath).lastPathComponent)
                    .font(.caption2.monospaced())
                    .foregroundStyle(AthenaTheme.muted)
            }

            Text(summary.headline)
                .font(.callout.weight(.medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            if let profileLine = summary.athenaProfileLine {
                Text(profileLine)
                    .font(.caption2.monospaced())
                    .foregroundStyle(AthenaTheme.emerald)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AthenaTheme.surfaceElevated)
        )
    }
}

// MARK: - Collapsible ATC & Network Flying Panel (SimConnect + VATSIM / vPilot)

private struct MSFSATCPanelCard: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: MSFS2024DetailViewModel
    @State private var isExpanded: Bool = false
    @State private var vatsimExpanded: Bool = true

    var body: some View {
        let simConnect = viewModel.simConnectState
        let vp = viewModel.vPilotState
        let userCfg = viewModel.userCfgState

        VStack(alignment: .leading, spacing: 12) {
            // Outer collapsible header
            Button {
                let willExpand = !isExpanded
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded = willExpand
                }
                if willExpand {
                    viewModel.refreshATCStatus(for: entry)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .frame(width: 12)
                    Label("SimConnect & ATC", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("SimConnect · VATSIM")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.gold)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AthenaTheme.gold.opacity(0.16)))
                    Spacer()
                    headerSummaryBadge(vp: vp, simConnect: simConnect)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().overlay(AthenaTheme.border)

                // 1. SimConnect TCP Bridge
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("SimConnect TCP Bridge", systemImage: "cable.connector")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        simConnectStatusBadge(simConnect: simConnect)
                        Button {
                            viewModel.refreshATCStatus(for: entry)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help("Refresh SimConnect and vPilot status")
                    }

                    Text("Enables SimConnect over TCP for companion apps, trackers, and ATC clients like vPilot.")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)

                    HStack(spacing: 16) {
                        Toggle("Enable Local TCP (127.0.0.1:\(simConnect.port))", isOn: Binding(
                            get: { simConnect.localEnabled },
                            set: { enabled in
                                Task { await viewModel.setSimConnect(enabled: enabled, allowLAN: simConnect.lanEnabled, for: entry) }
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .disabled(viewModel.isBusy)

                        if simConnect.localEnabled {
                            Toggle("Allow LAN Devices (0.0.0.0)", isOn: Binding(
                                get: { simConnect.lanEnabled },
                                set: { lan in
                                    Task { await viewModel.setSimConnect(enabled: true, allowLAN: lan, for: entry) }
                                }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AthenaTheme.muted)
                            .help("Allow phone/tablet companion apps on your local network to connect to MSFS 2024 on port \(simConnect.port).")
                            .disabled(viewModel.isBusy)
                        }

                        Spacer()

                        if simConnect.exists {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: simConnect.filePath)])
                            } label: {
                                Label("Reveal SimConnect.xml", systemImage: "doc.text")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.canvas.opacity(0.55))
                )

                // 2. Collapsible VATSIM (vPilot) Subsection
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            vatsimExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: vatsimExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AthenaTheme.muted)
                                .frame(width: 10)
                            Label("VATSIM · vPilot (Built-in Audio for VATSIM)", systemImage: "headphones")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            if vp.isInstalled, let ver = vp.installedVersion {
                                Text("v\(ver)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(AthenaTheme.emerald)
                            } else {
                                Text("Not installed")
                                    .font(.caption)
                                    .foregroundStyle(AthenaTheme.muted)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if vatsimExpanded {
                        // One-button VATSIM Mode toggle (preserves independent SimConnect if already enabled)
                        let vatsimModeActive = viewModel.atcStatus.isVATSIMModeActive
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Label("VATSIM Mode", systemImage: vatsimModeActive ? "checkmark.shield.fill" : "shield")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(vatsimModeActive ? AthenaTheme.emerald : .white)
                                    Text(vatsimModeActive ? "Active" : "Off")
                                        .font(.caption2.monospaced().weight(.semibold))
                                        .foregroundStyle(vatsimModeActive ? AthenaTheme.emerald : AthenaTheme.muted)
                                }
                                Text("Turns off simulated air/parked traffic & ensures SimConnect TCP is on. Restoring keeps SimConnect ON if you enabled it independently.")
                                    .font(.caption2)
                                    .foregroundStyle(AthenaTheme.muted)
                            }
                            Spacer()
                            if vatsimModeActive {
                                Button {
                                    Task { await viewModel.setVATSIMMode(enabled: false, for: entry) }
                                } label: {
                                    Label("Restore Defaults", systemImage: "arrow.uturn.backward")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(viewModel.isBusy)
                            } else {
                                Button {
                                    Task { await viewModel.setVATSIMMode(enabled: true, for: entry) }
                                } label: {
                                    Label("Enable VATSIM Mode", systemImage: "airplane.departure")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AthenaTheme.gold)
                                .foregroundStyle(.black)
                                .controlSize(.small)
                                .disabled(viewModel.isBusy)
                            }
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(vatsimModeActive ? AthenaTheme.emerald.opacity(0.10) : AthenaTheme.surfaceElevated.opacity(0.65))
                        )

                        HStack(spacing: 10) {
                            atcPill(
                                title: "Client",
                                value: vp.isInstalled ? "vPilot \(vp.installedVersion ?? "")" : "Not Installed",
                                tint: vp.isInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                            )
                            atcPill(
                                title: "Audio Proxy",
                                value: vp.hasResamplerProxy ? "resampledmo OK" : "Auto-installs",
                                tint: vp.hasResamplerProxy ? AthenaTheme.emerald : AthenaTheme.muted
                            )
                            atcPill(
                                title: "Settings",
                                value: vp.hasUserConfig ? "Saved" : "First-run setup",
                                tint: vp.hasUserConfig ? AthenaTheme.emerald : AthenaTheme.muted
                            )
                            atcPill(
                                title: "Status",
                                value: vp.isRunning ? "Running" : "Stopped",
                                tint: vp.isRunning ? AthenaTheme.emerald : AthenaTheme.muted
                            )
                        }

                        if !vp.runnerAvailable {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(AthenaTheme.amber)
                                Text("CrossOver Rosetta runner not found under NotProton yet. Launch MSFS 2024 once via Steam first.")
                                    .font(.caption)
                                    .foregroundStyle(AthenaTheme.amber)
                            }
                        }

                        if let progress = viewModel.vPilotProgress {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(progress)
                                    .font(.caption)
                                    .foregroundStyle(AthenaTheme.gold)
                            }
                        }

                        HStack(spacing: 10) {
                            if !vp.isInstalled {
                                Button {
                                    Task { await viewModel.installVPilot(for: entry) }
                                } label: {
                                    Label("One-Click Install vPilot", systemImage: "arrow.down.circle.fill")
                                        .font(.callout.weight(.semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AthenaTheme.gold)
                                .foregroundStyle(.black)
                                .disabled(viewModel.isBusy || !vp.runnerAvailable)
                            } else {
                                Button {
                                    Task { await viewModel.launchVPilot(for: entry) }
                                } label: {
                                    Label("Launch vPilot", systemImage: "play.fill")
                                        .font(.callout.weight(.semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AthenaTheme.gold)
                                .foregroundStyle(.black)
                                .disabled(viewModel.isBusy || vp.isRunning || !vp.runnerAvailable)

                                if vp.isRunning {
                                    Button {
                                        Task { await viewModel.stopVPilot(for: entry) }
                                    } label: {
                                        Label("Stop vPilot", systemImage: "stop.fill")
                                            .font(.callout.weight(.medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(.red)
                                    .disabled(viewModel.isBusy)
                                }

                                Button {
                                    Task { await viewModel.installVPilot(for: entry) }
                                } label: {
                                    Label("Repair / Update", systemImage: "arrow.triangle.2.circlepath")
                                        .font(.caption)
                                }
                                .buttonStyle(.bordered)
                                .disabled(viewModel.isBusy || vp.isRunning || !vp.runnerAvailable)
                                .help("Reinstalls vPilot and refreshes Athena's audio proxy while preserving your vPilotConfig.xml.")

                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: vp.vPilotDirectoryPath)])
                                } label: {
                                    Label("Open Folder", systemImage: "folder")
                                        .font(.caption)
                                }
                                .buttonStyle(.bordered)
                            }
                        }

                        Divider().overlay(AthenaTheme.border.opacity(0.6))

                        // Simulated Air Traffic toggle + In-Sim VATSIM Checklist
                        HStack(spacing: 12) {
                            Toggle("Simulated Air & Parked Traffic (UserCfg.opt)", isOn: Binding(
                                get: { userCfg.simulatedAirTrafficEnabled },
                                set: { enabled in
                                    Task { await viewModel.setSimulatedAirTraffic(enabled: enabled, for: entry) }
                                }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .disabled(viewModel.isBusy || !userCfg.exists)
                            Spacer()
                            Text("Recommended: Off on VATSIM")
                                .font(.caption2)
                                .foregroundStyle(AthenaTheme.muted)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("In-Sim VATSIM Checklist (Stored in MSFS Cloud Profile)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AthenaTheme.gold)
                            Text("• Sound Settings → set Character Volume to 0% (silences built-in ATC voices; stored in MSFS's binary Steam Cloud profile, not UserCfg.opt).")
                                .font(.caption2)
                                .foregroundStyle(AthenaTheme.muted)
                            Text("• Assistance / Online Settings → turn off AI Radio Communications (ATC), Live Traffic, and Multiplayer.")
                                .font(.caption2)
                                .foregroundStyle(AthenaTheme.muted)
                            Text("• Bind Push-to-Talk in vPilot to a joystick/yoke/controller button so it transmits globally while MSFS 2024 has focus.")
                                .font(.caption2)
                                .foregroundStyle(AthenaTheme.muted)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(AthenaTheme.surfaceElevated.opacity(0.75))
                        )
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.canvas.opacity(0.55))
                )

                // Room for future ATC networks (IVAO, etc.) + Attribution / Non-affiliation
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "globe")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                        Text("Additional ATC networks (IVAO Altitude) will appear here as collapsible sections.")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                    HStack(spacing: 4) {
                        Text("vPilot is created by Ross Carlson")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted.opacity(0.85))
                        if let url = URL(string: "https://vpilot.rosscarlson.dev") {
                            Link("(vpilot.rosscarlson.dev)", destination: url)
                                .font(.caption2)
                        }
                        Text("· Athena Patch has no affiliation with vPilot or VATSIM.")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted.opacity(0.85))
                    }
                }
            }
        }
        .athenaCard()
    }

    @ViewBuilder
    private func headerSummaryBadge(vp: VPilotState, simConnect: SimConnectState) -> some View {
        if vp.isRunning {
            Text("vPilot Running")
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
        } else if vp.isInstalled {
            Text(viewModel.simConnectListening ? "vPilot Ready · SimConnect Live" : "vPilot Ready")
                .font(.caption.monospaced())
                .foregroundStyle(viewModel.simConnectListening ? AthenaTheme.emerald : AthenaTheme.muted)
        } else if simConnect.localEnabled {
            Text("SimConnect Ready")
                .font(.caption.monospaced())
                .foregroundStyle(AthenaTheme.muted)
        } else {
            Text("Optional")
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
        }
    }

    @ViewBuilder
    private func simConnectStatusBadge(simConnect: SimConnectState) -> some View {
        if viewModel.simConnectListening {
            Label("Listening on :\(simConnect.port)", systemImage: "checkmark.circle.fill")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
        } else if simConnect.localEnabled {
            Text("Configured · :\(simConnect.port)")
                .font(.caption2.monospaced())
                .foregroundStyle(AthenaTheme.gold)
        } else {
            Text("Disabled")
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
        }
    }

    private func atcPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
            Text(value)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.canvas.opacity(0.65))
        )
    }
}
