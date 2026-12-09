// AthenaPatchClient -- Feature-scoped MSFS 2024 ViewModel & UI extension (DI via GameExtensionHost).
//   1. Runner Stack, MoltenVK hb5 Cache & Dev Mode card (diagnostic counters live behind Dev Mode)
//   2. Strictly opt-in Graphics Preset helper (High / Medium / Low on UserCfg.opt with backup & restore)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import SwiftUI

@MainActor
final class MSFS2024DetailViewModel: ObservableObject {
    @Published var logResultsByGame: [String: MSFSLogSummary] = [:]

    private weak var host: (any GameExtensionHost)?
    private let runnerStackStrategy: RunnerStackStrategy
    private let userCfgManager: MSFSUserCfgManager

    init(
        host: any GameExtensionHost,
        runnerStackStrategy: RunnerStackStrategy,
        userCfgManager: MSFSUserCfgManager = MSFSUserCfgManager()
    ) {
        self.host = host
        self.runnerStackStrategy = runnerStackStrategy
        self.userCfgManager = userCfgManager
    }

    var isBusy: Bool {
        host?.isBusy ?? false
    }

    var hostMemoryGB: Int {
        host?.engine.hardware.memoryGB ?? 0
    }

    func inspectRunnerStack(for entry: LibraryEntry) -> RunnerStackInspection {
        runnerStackStrategy.inspect(manifest: entry.manifest, installation: entry.installation)
    }

    func inspectUserCfg(for entry: LibraryEntry) -> MSFSUserCfgState {
        guard let prefix = entry.installation?.compatDataPrefix else {
            return MSFSUserCfgState(exists: false, filePath: "", hasBackup: false)
        }
        return userCfgManager.inspect(prefix: prefix)
    }

    func setProfileValue(_ value: String?, forKey key: String, appId: UInt32) async {
        await host?.setProfileValue(value, forKey: key, appId: appId)
    }

    func applyGraphicsPreset(_ preset: MSFSGraphicsPreset, for entry: LibraryEntry) async {
        guard let host else { return }
        guard let prefix = entry.installation?.compatDataPrefix else {
            host.setError("Wine prefix not found for \(entry.manifest.title). Launch once via Steam first.")
            return
        }
        host.isBusy = true
        defer { host.isBusy = false }
        do {
            let state = try userCfgManager.applyPreset(preset, inPrefix: prefix)
            host.setStatus("Applied \(preset.displayName) preset to UserCfg.opt (original preserved at UserCfg.opt.athena-backup; Preset=\(state.currentPreset ?? preset.userCfgPresetName)).")
            host.setError(nil)
            await host.refreshLibrary()
        } catch {
            host.setError(error.localizedDescription)
        }
    }

    func restoreUserCfgBackup(for entry: LibraryEntry) async {
        guard let host, let prefix = entry.installation?.compatDataPrefix else { return }
        host.isBusy = true
        defer { host.isBusy = false }
        do {
            _ = try userCfgManager.restoreBackup(inPrefix: prefix)
            host.setStatus("Restored your original UserCfg.opt settings.")
            host.setError(nil)
            await host.refreshLibrary()
        } catch {
            host.setError(error.localizedDescription)
        }
    }

    func applyFlightMode(diagnostic: Bool, for entry: LibraryEntry) async {
        guard let host, let appId = entry.manifest.steamAppId else { return }
        host.isBusy = true
        defer { host.isBusy = false }
        do {
            var profile = try host.engine.profileStore.loadProfile(for: appId) ?? entry.recommendedProfile.profile
            if diagnostic {
                profile.values["MTL_HUD_ENABLED"] = "1"
                profile.values["HB_MVK_BARRIERSTAT"] = "1"
                profile.values["HB_FAULTSTAT"] = "1"
            } else {
                profile.values.removeValue(forKey: "MTL_HUD_ENABLED")
                profile.values.removeValue(forKey: "HB_MVK_BARRIERSTAT")
                profile.values.removeValue(forKey: "HB_FAULTSTAT")
                profile.values["MVK_CONFIG_LOG_LEVEL"] = "1"
            }
            try host.engine.profileStore.saveProfile(profile, headerComment: nil)
            try host.hookManager.syncGameProfilePluginConf(for: entry.manifest, profile: profile)
            host.setStatus(
                diagnostic
                    ? "Enabled MSFS 2024 Diagnostic Counters (Metal HUD + 1s FPS/Memory + Fault stats)."
                    : "Switched MSFS 2024 to Clean Flying Mode (diagnostic HUD & counters off)."
            )
            host.setError(nil)
            await host.refreshLibrary()
        } catch {
            host.setError(error.localizedDescription)
        }
    }

    func scanLatestLog(for entry: LibraryEntry) {
        let appId = entry.manifest.steamAppId ?? 2537590
        let url = MSFSLogAnalyzer.defaultLogURL(appId: appId)
        guard let summary = MSFSLogAnalyzer.analyze(at: url) else {
            host?.setStatus("No notproton-wine.log found yet at \(url.path).")
            return
        }
        logResultsByGame[entry.id] = summary
        host?.setStatus("Analyzed \(url.lastPathComponent).")
        host?.setError(nil)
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
            }
        )
    }

    func diagnosticActions(for entry: LibraryEntry) -> AnyView? {
        AnyView(
            Button("Analyze Wine Log") {
                viewModel.scanLatestLog(for: entry)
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

    var body: some View {
        let inspection = viewModel.inspectRunnerStack(for: entry)
        let appId = entry.manifest.steamAppId ?? 2537590
        let env = entry.activeProfile?.values ?? [:]
        let diagActive = env["HB_MVK_BARRIERSTAT"] == "1" || env["HB_FAULTSTAT"] == "1" || env["MTL_HUD_ENABLED"] == "1"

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
                            viewModel.scanLatestLog(for: entry)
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
        let state = viewModel.inspectUserCfg(for: entry)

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
