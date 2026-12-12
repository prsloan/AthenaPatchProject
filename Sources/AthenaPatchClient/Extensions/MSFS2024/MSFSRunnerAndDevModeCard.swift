// AthenaPatchClient -- MSFS 2024 runner stack health, flight mode, and the Dev Mode diagnostic switches.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSRunnerAndDevModeCard: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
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
                let runnerPillValue: String = {
                    if !inspection.runnerCloneExists { return "Launch once in Steam" }
                    if !inspection.isRunnerSupported { return "Unsupported Runner" }
                    return "Ready"
                }()
                let runnerPillTint: Color = {
                    if !inspection.runnerCloneExists { return AthenaTheme.amber }
                    if !inspection.isRunnerSupported { return AthenaTheme.amber }
                    return AthenaTheme.emerald
                }()
                AthenaStatusPill(
                    title: "Runner Clone",
                    value: runnerPillValue,
                    tint: runnerPillTint
                )

                let aarch64Mat = inspection.materializedDirectories["lib/aarch64"] ?? false
                AthenaStatusPill(
                    title: "lib/aarch64",
                    value: aarch64Mat ? "APFS Isolated" : "Auto-clones on Apply",
                    tint: aarch64Mat ? AthenaTheme.emerald : AthenaTheme.muted
                )

                let cacheFmt = inspection.moltenVKCacheFormat ?? "hb5"
                AthenaStatusPill(
                    title: "MoltenVK \(cacheFmt) Cache",
                    value: "\(inspection.activeCacheFileCount) active / \(inspection.savedCacheFileCount) saved",
                    tint: inspection.activeCacheFileCount > 0 ? AthenaTheme.emerald : AthenaTheme.muted
                )

                AthenaStatusPill(
                    title: "Flight Mode",
                    value: diagActive ? "Diagnostic" : "Clean Flying",
                    tint: diagActive ? AthenaTheme.amber : AthenaTheme.violet
                )
            }
            .redacted(reason: isLoaded ? [] : .placeholder)

            if inspection.isGameRunning {
                WarningBanner(text: "FlightSimulator2024.exe is currently running. Quit the simulator before applying or restoring runner stack files.")
            }

            if inspection.runnerCloneExists && !inspection.isRunnerSupported {
                let active = inspection.activeRunnerName ?? "unknown"
                let supported = (entry.manifest.runnerStack?.runnerVariants ?? []).map(\.label).joined(separator: ", ")
                WarningBanner(
                    text: "Active NotProton runner (\(active)) is not yet supported for \(entry.manifest.title). Supported: \(supported). Switch Steam Compatibility to a supported runner before applying."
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
                                Finder.reveal(path: cacheDir)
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
}
