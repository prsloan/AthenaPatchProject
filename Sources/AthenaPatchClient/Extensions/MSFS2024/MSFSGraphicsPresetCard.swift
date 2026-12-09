// AthenaPatchClient -- Opt-in MSFS 2024 graphics presets applied to UserCfg.opt, with backup and restore.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSGraphicsPresetCard: View {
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
                            Finder.reveal(path: state.filePath)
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
