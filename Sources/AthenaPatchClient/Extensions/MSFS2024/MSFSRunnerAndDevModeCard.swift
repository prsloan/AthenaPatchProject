// AthenaPatchClient -- MSFS 2024 runner stack health, flight mode, and the Dev Mode diagnostic switches.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSRunnerAndDevModeCard: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @AppStorage("athena.msfs2024.devMode") private var devModeEnabled: Bool = false
    @Environment(\.copy) private var copy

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
        let activeBackend = MSFSGraphicsBackend.current(in: entry.activeProfile ?? entry.recommendedProfile.profile)
        let d3dMetalUnsupportedByRunner = isLoaded && inspection.runnerCloneExists && !inspection.supportsArm64D3DMetal

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(copy(Copy.msfs2024.runnerDiagnostics.title), systemImage: "airplane.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Toggle(copy(Copy.msfs2024.runnerDiagnostics.devModeToggle), isOn: $devModeEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(devModeEnabled ? AthenaTheme.gold : AthenaTheme.muted)
                    .help(copy(Copy.msfs2024.runnerDiagnostics.devModeHelp))
            }

            HStack(spacing: 10) {
                let runnerPillValue: String = {
                    if !inspection.runnerCloneExists { return copy(Copy.msfs2024.runnerDiagnostics.pill.runnerLaunchOnce) }
                    if !inspection.isRunnerSupported { return copy(Copy.msfs2024.runnerDiagnostics.pill.runnerUnsupported) }
                    return copy(Copy.common.status.ready)
                }()
                let runnerPillTint: Color = {
                    if !inspection.runnerCloneExists { return AthenaTheme.amber }
                    if !inspection.isRunnerSupported { return AthenaTheme.amber }
                    return AthenaTheme.emerald
                }()
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.runnerDiagnostics.pill.runnerCloneTitle),
                    value: runnerPillValue,
                    tint: runnerPillTint
                )

                let aarch64Mat = !inspection.materializedDirectories.isEmpty
                    && inspection.materializedDirectories.values.allSatisfy { $0 }
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.runnerDiagnostics.pill.aarch64Title),
                    value: copy(aarch64Mat ? Copy.msfs2024.runnerDiagnostics.pill.aarch64Isolated : Copy.msfs2024.runnerDiagnostics.pill.aarch64AutoClone),
                    tint: aarch64Mat ? AthenaTheme.emerald : AthenaTheme.muted
                )

                let cacheFmt = inspection.moltenVKCacheFormat ?? "hb7"
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.runnerDiagnostics.pill.cacheTitle(format: cacheFmt)),
                    value: copy(Copy.msfs2024.runnerDiagnostics.pill.cacheValue(
                        active: String(inspection.activeCacheFileCount),
                        saved: String(inspection.savedCacheFileCount)
                    )),
                    tint: inspection.activeCacheFileCount > 0 ? AthenaTheme.emerald : AthenaTheme.muted
                )

                AthenaStatusPill(
                    title: copy(Copy.msfs2024.runnerDiagnostics.pill.flightModeTitle),
                    value: copy(diagActive ? Copy.msfs2024.runnerDiagnostics.pill.flightModeDiagnostic : Copy.msfs2024.runnerDiagnostics.pill.flightModeClean),
                    tint: diagActive ? AthenaTheme.amber : AthenaTheme.violet
                )
            }
            .redacted(reason: isLoaded ? [] : .placeholder)

            if inspection.isGameRunning {
                WarningBanner(text: copy(Copy.msfs2024.runnerDiagnostics.warning.gameRunning))
            }

            if inspection.runnerCloneExists && !inspection.isRunnerSupported {
                let active = inspection.activeRunnerName ?? "unknown"
                let supported = (entry.manifest.runnerStack?.runnerVariants ?? []).map(\.label).joined(separator: ", ")
                WarningBanner(
                    text: copy(Copy.msfs2024.runnerDiagnostics.warning.unsupportedRunner(
                        active: active,
                        title: entry.manifest.title,
                        supported: supported
                    ))
                )
            }

            Divider().overlay(AthenaTheme.border)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(copy(Copy.msfs2024.runnerDiagnostics.backend.title))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    if viewModel.isSwitchingBackend {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer()
                    backendButton(
                        title: copy(Copy.msfs2024.runnerDiagnostics.backend.vkd3d),
                        backend: .vkd3dMoltenVK,
                        isActive: activeBackend == .vkd3dMoltenVK,
                        disabled: viewModel.isBusy
                    )
                    backendButton(
                        title: copy(Copy.msfs2024.runnerDiagnostics.backend.d3dmetal),
                        backend: .d3dMetalFX,
                        isActive: activeBackend == .d3dMetalFX,
                        disabled: viewModel.isBusy || d3dMetalUnsupportedByRunner
                    )
                }

                Text(copy(Copy.msfs2024.runnerDiagnostics.backend.d3dmetalHint))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                if d3dMetalUnsupportedByRunner {
                    WarningBanner(
                        text: copy(Copy.msfs2024.runnerDiagnostics.backend.warningUnsupportedRunner(
                            active: inspection.activeRunnerName ?? "unknown"
                        ))
                    )
                }
            }

            if devModeEnabled {
                Divider().overlay(AthenaTheme.border)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(copy(Copy.msfs2024.runnerDiagnostics.devSwitches.title))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AthenaTheme.gold)
                        Spacer()
                        Button(copy(Copy.msfs2024.runnerDiagnostics.devSwitches.cleanFlying)) {
                            Task { await viewModel.applyFlightMode(diagnostic: false, for: entry) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(viewModel.isBusy)

                        Button(copy(Copy.msfs2024.runnerDiagnostics.devSwitches.enableDiagnostic)) {
                            Task { await viewModel.applyFlightMode(diagnostic: true, for: entry) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AthenaTheme.gold)
                        .foregroundStyle(.black)
                        .controlSize(.small)
                        .disabled(viewModel.isBusy)
                    }

                    HStack(spacing: 16) {
                        devToggle(copy(Copy.msfs2024.runnerDiagnostics.devSwitches.metalHUD), key: "MTL_HUD_ENABLED", onVal: "1", offVal: nil, appId: appId, env: env)
                        devToggle(copy(Copy.msfs2024.runnerDiagnostics.devSwitches.fpsMemStats), key: "HB_MVK_BARRIERSTAT", onVal: "1", offVal: nil, appId: appId, env: env)
                        devToggle(copy(Copy.msfs2024.runnerDiagnostics.devSwitches.faultCounters), key: "HB_FAULTSTAT", onVal: "1", offVal: nil, appId: appId, env: env)
                        devToggle(copy(Copy.msfs2024.runnerDiagnostics.devSwitches.verboseMVKLog), key: "MVK_CONFIG_LOG_LEVEL", onVal: "2", offVal: "1", appId: appId, env: env)
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task { await viewModel.scanLatestLog(for: entry) }
                        } label: {
                            Label(copy(Copy.msfs2024.runnerDiagnostics.button.readWineLog), systemImage: "doc.text.magnifyingglass")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)

                        if let cacheDir = inspection.moltenVKCacheDirectory {
                            Button {
                                Finder.reveal(path: cacheDir)
                            } label: {
                                Label(copy(Copy.msfs2024.runnerDiagnostics.button.revealMVKCache), systemImage: "folder")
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

    private func backendButton(
        title: String,
        backend: MSFSGraphicsBackend,
        isActive: Bool,
        disabled: Bool
    ) -> some View {
        Button {
            Task { await viewModel.applyGraphicsBackend(backend, for: entry) }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isActive ? .black : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isActive ? AthenaTheme.gold : AthenaTheme.surfaceElevated)
                )
        }
        .buttonStyle(.plain)
        .opacity(disabled && !isActive ? 0.45 : 1.0)
        .disabled(disabled)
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
