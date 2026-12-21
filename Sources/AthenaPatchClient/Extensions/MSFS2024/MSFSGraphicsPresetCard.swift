// AthenaPatchClient -- Opt-in MSFS 2024 graphics presets applied to UserCfg.opt, with backup and restore.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSGraphicsPresetCard: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @State private var isExpanded: Bool = false
    @Environment(\.copy) private var copy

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
                    Label(copy(Copy.msfs2024.graphicsPresets.title), systemImage: "slider.horizontal.3")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(copy(Copy.common.status.optional))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AthenaTheme.surfaceElevated))
                    Spacer()
                    if state.exists {
                        Text(
                            state.currentPreset.map { copy(Copy.msfs2024.graphicsPresets.statusInGame(preset: $0)) }
                                ?? copy(Copy.msfs2024.graphicsPresets.statusInGameManaged)
                        )
                            .font(.caption.monospaced())
                            .foregroundStyle(AthenaTheme.muted)
                    } else {
                        Text(copy(Copy.msfs2024.graphicsPresets.statusMissing))
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                HStack(alignment: .top) {
                    Text(copy(Copy.msfs2024.graphicsPresets.description))
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if state.exists {
                        Button {
                            Finder.reveal(path: state.filePath)
                        } label: {
                            Label(copy(Copy.msfs2024.graphicsPresets.revealUserCfg), systemImage: "doc.text")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if !state.exists {
                    Text(copy(Copy.msfs2024.graphicsPresets.missingHelp))
                        .font(.callout)
                        .foregroundStyle(AthenaTheme.muted)
                } else {
                    HStack(spacing: 14) {
                        infoTag(
                            label: copy(Copy.msfs2024.graphicsPresets.tag.currentPreset),
                            value: state.currentPreset ?? copy(Copy.msfs2024.graphicsPresets.tag.custom)
                        )
                        if let aa = state.antiAliasing {
                            infoTag(label: copy(Copy.msfs2024.graphicsPresets.tag.aa), value: aa)
                        }
                        if let dlss = state.dlssMode, state.antiAliasing?.uppercased() == "DLSS" {
                            infoTag(label: copy(Copy.msfs2024.graphicsPresets.tag.dlss), value: dlss)
                        } else if let fsr = state.fsrMode {
                            infoTag(label: copy(Copy.msfs2024.graphicsPresets.tag.fsr), value: fsr)
                        }
                        if let fg = state.frameGeneration {
                            infoTag(label: copy(Copy.msfs2024.graphicsPresets.tag.frameGen), value: fg)
                        }
                        if let lod = state.terrainLoD {
                            infoTag(label: copy(Copy.msfs2024.graphicsPresets.tag.terrainLoD), value: String(format: "%.2f", lod))
                        }
                        if let rt = state.raytracedShadows {
                            infoTag(
                                label: copy(Copy.msfs2024.graphicsPresets.tag.rtShadows),
                                value: copy(rt ? Copy.common.status.on : Copy.common.status.off)
                            )
                        }
                        if let vsync = state.vsync {
                            infoTag(
                                label: copy(Copy.msfs2024.graphicsPresets.tag.vsync),
                                value: copy(vsync ? Copy.common.status.on : Copy.common.status.off)
                            )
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
                                            Text(copy(Copy.msfs2024.graphicsPresets.recommendedBadge(memoryGB: String(viewModel.hostMemoryGB))))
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

                    Divider().overlay(AthenaTheme.border)

                    VStack(alignment: .leading, spacing: 8) {
                        let activeBackend = MSFSGraphicsBackend.current(
                            in: entry.activeProfile ?? entry.recommendedProfile.profile
                        )
                        let canSwitchToD3DMetal = viewModel.runnerStack?.supportsArm64D3DMetal == true

                        Text(copy(Copy.msfs2024.graphicsPresets.upscaling.title))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(copy(Copy.msfs2024.graphicsPresets.upscaling.subtitle))
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)

                        if activeBackend != .d3dMetalFX {
                            HStack(alignment: .center, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(AthenaTheme.amber)
                                Text(copy(Copy.msfs2024.graphicsPresets.upscaling.backendWarning))
                                    .font(.caption)
                                    .foregroundStyle(.white)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                if canSwitchToD3DMetal {
                                    Button {
                                        Task { await viewModel.applyGraphicsBackend(.d3dMetalFX, for: entry) }
                                    } label: {
                                        Text(copy(Copy.msfs2024.graphicsPresets.upscaling.switchBackendButton))
                                            .font(.caption.weight(.semibold))
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(AthenaTheme.gold)
                                    .foregroundStyle(.black)
                                    .controlSize(.small)
                                    .disabled(viewModel.isBusy)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(AthenaTheme.amber.opacity(0.14))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(AthenaTheme.amber.opacity(0.45), lineWidth: 1)
                            )
                        }

                        let currentFG = state.isDLSSFrameGenEnabled ? "DLSSG" : "NONE"
                        let isDLSS = state.antiAliasing?.uppercased() == "DLSS"
                        let dlssUpper = state.dlssMode?.uppercased()
                        // DLSS and its Frame Generation are D3DMetal's: on vkd3d they can be switched
                        // off here, and not on.
                        let dlssAvailable = activeBackend == .d3dMetalFX
                        HStack(spacing: 8) {
                            upscalingButton(
                                title: copy(Copy.msfs2024.graphicsPresets.upscaling.dlssQuality),
                                isActive: isDLSS && dlssUpper == "QUALITY",
                                isEnabled: dlssAvailable
                            ) {
                                Task {
                                    await viewModel.applyUpscaling(
                                        antiAliasing: "DLSS",
                                        dlssMode: "QUALITY",
                                        frameGeneration: currentFG,
                                        for: entry
                                    )
                                }
                            }
                            upscalingButton(
                                title: copy(Copy.msfs2024.graphicsPresets.upscaling.dlaa),
                                isActive: isDLSS && dlssUpper == "DLAA",
                                isEnabled: dlssAvailable
                            ) {
                                Task {
                                    await viewModel.applyUpscaling(
                                        antiAliasing: "DLSS",
                                        dlssMode: "DLAA",
                                        frameGeneration: currentFG,
                                        for: entry
                                    )
                                }
                            }
                            upscalingButton(
                                title: copy(Copy.msfs2024.graphicsPresets.upscaling.taa),
                                isActive: state.antiAliasing?.uppercased() == "TAA"
                            ) {
                                Task {
                                    await viewModel.applyUpscaling(
                                        antiAliasing: "TAA",
                                        dlssMode: nil,
                                        frameGeneration: currentFG,
                                        for: entry
                                    )
                                }
                            }
                            Spacer()
                            Toggle(
                                copy(Copy.msfs2024.graphicsPresets.upscaling.frameGenToggle),
                                isOn: Binding(
                                    get: { state.isDLSSFrameGenEnabled },
                                    set: { enabled in
                                        let aa = state.antiAliasing ?? "DLSS"
                                        let mode = aa.uppercased() == "DLSS" ? (state.dlssMode ?? "QUALITY") : nil
                                        Task {
                                            await viewModel.applyUpscaling(
                                                antiAliasing: aa,
                                                dlssMode: mode,
                                                frameGeneration: enabled ? "DLSSG" : "NONE",
                                                for: entry
                                            )
                                        }
                                    }
                                )
                            )
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .disabled(viewModel.isBusy || (!dlssAvailable && !state.isDLSSFrameGenEnabled))
                        }
                    }

                    if state.hasBackup {
                        HStack {
                            Label(copy(Copy.msfs2024.graphicsPresets.backupPreserved), systemImage: "checkmark.shield.fill")
                                .font(.caption)
                                .foregroundStyle(AthenaTheme.emerald)
                            Spacer()
                            Button {
                                Task { await viewModel.restoreUserCfgBackup(for: entry) }
                            } label: {
                                Label(copy(Copy.msfs2024.graphicsPresets.restoreBackup), systemImage: "arrow.uturn.backward")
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

    private func upscalingButton(
        title: String,
        isActive: Bool,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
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
        .opacity(isEnabled || isActive ? 1.0 : 0.45)
        .disabled(viewModel.isBusy || !isEnabled)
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
