// AthenaPatchClient -- BeyondATC (Offline AI ATC & Traffic) installer, toolbar, and launcher subview.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import SwiftUI
import UniformTypeIdentifiers

struct MSFSBeyondATCSection: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Binding var isExpanded: Bool
    @Environment(\.copy) private var copy

    var body: some View {
        let batc = viewModel.beyondATCState
        let fsltl = viewModel.fsltlState

        MSFSCollapsibleAddOnSection(
            title: copy(Copy.msfs2024.beyondATC.title),
            systemImage: "waveform",
            isExpanded: $isExpanded
        ) {
            if batc.isRunning {
                Text(copy(Copy.common.status.running))
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(AthenaTheme.emerald)
            } else if batc.isInstalled {
                Text(batc.hasToolbarInstalled ? copy(Copy.msfs2024.beyondATC.statusInstalledToolbarOK) : copy(Copy.common.status.installed))
                    .font(.caption.monospaced())
                    .foregroundStyle(AthenaTheme.emerald)
            } else {
                Text(copy(Copy.common.status.notInstalled))
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
        } content: {
            Text(copy(Copy.msfs2024.beyondATC.description))
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 10) {
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.beyondATC.pill.appTitle),
                    value: batc.isInstalled ? copy(Copy.common.status.installed) : copy(Copy.msfs2024.beyondATC.pill.appNotInstalled),
                    tint: batc.isInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                )
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.beyondATC.pill.toolbarTitle),
                    value: batc.hasToolbarInstalled
                        ? (batc.toolbarVersion.map { "v\($0)" } ?? copy(Copy.common.status.installed))
                        : copy(Copy.common.status.optional),
                    tint: batc.hasToolbarInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                )
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.product.simConnect),
                    value: batc.hasSimConnectCfg ? copy(Copy.msfs2024.beyondATC.pill.simConnectWired) : copy(Copy.msfs2024.beyondATC.pill.simConnectAuto),
                    tint: batc.hasSimConnectCfg ? AthenaTheme.emerald : AthenaTheme.muted
                )
                AthenaStatusPill(
                    title: copy(Copy.common.label.status),
                    value: batc.isRunning ? copy(Copy.common.status.running) : copy(Copy.common.status.stopped),
                    tint: batc.isRunning ? AthenaTheme.emerald : AthenaTheme.muted
                )
            }

            if !batc.runnerAvailable {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AthenaTheme.amber)
                    Text(copy(Copy.msfs2024.shared.warning.noRunner))
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.amber)
                }
            } else if !fsltl.isInstalled {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(AthenaTheme.gold)
                    Text(copy(Copy.msfs2024.beyondATC.tip.installFSLTL))
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                }
            }

            if let progress = viewModel.beyondATCProgress {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(progress)
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.gold)
                }
            }

            HStack(spacing: 10) {
                if !batc.isInstalled {
                    Button {
                        if let url = Self.pickBeyondATCInstaller(copy: copy) {
                            Task { await viewModel.installBeyondATC(fromInstallerURL: url, for: entry) }
                        }
                    } label: {
                        Label(copy(Copy.msfs2024.beyondATC.button.install), systemImage: "doc.badge.plus")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy || !batc.runnerAvailable)
                } else {
                    Button {
                        Task { await viewModel.launchBeyondATC(for: entry) }
                    } label: {
                        Label(copy(Copy.msfs2024.beyondATC.button.launch), systemImage: "play.fill")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy || viewModel.isLaunchingBeyondATC || batc.isRunning || !batc.runnerAvailable)

                    if batc.isRunning {
                        Button {
                            Task { await viewModel.stopBeyondATC(for: entry) }
                        } label: {
                            Label(copy(Copy.msfs2024.beyondATC.button.stop), systemImage: "stop.fill")
                                .font(.callout.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .disabled(viewModel.isBusy)
                    }

                    Button {
                        if let url = Self.pickBeyondATCInstaller(copy: copy) {
                            Task { await viewModel.installBeyondATC(fromInstallerURL: url, for: entry) }
                        }
                    } label: {
                        Label(copy(Copy.msfs2024.beyondATC.button.update), systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isBusy || viewModel.isLaunchingBeyondATC || batc.isRunning || !batc.runnerAvailable)
                    .help(copy(Copy.msfs2024.beyondATC.button.updateHelp))

                    Button {
                        Finder.reveal(path: batc.installDirectoryPath)
                    } label: {
                        Label(copy(Copy.common.action.openFolder), systemImage: "folder")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    if let url = Self.pickBeyondATCToolbar(copy: copy) {
                        Task { await viewModel.installBeyondATCToolbar(fromURL: url, for: entry) }
                    }
                } label: {
                    Label(
                        batc.hasToolbarInstalled ? copy(Copy.msfs2024.beyondATC.button.updateToolbar) : copy(Copy.msfs2024.beyondATC.button.installToolbar),
                        systemImage: "menubar.rectangle"
                    )
                    .font(.caption)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy || entry.installation?.compatDataPrefix == nil)
                .help(copy(Copy.msfs2024.beyondATC.button.toolbarHelp))

                Spacer()

                Link(destination: BeyondATC.downloadURL) {
                    Label(copy(Copy.msfs2024.beyondATC.button.getBeyondATC), systemImage: "arrow.up.right.square")
                        .font(.caption)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(copy(Copy.msfs2024.beyondATC.checklist.title))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthenaTheme.gold)
                Text(copy(Copy.msfs2024.beyondATC.checklist.simBrief))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
                Text(copy(Copy.msfs2024.beyondATC.checklist.sound))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
                Text(copy(Copy.msfs2024.beyondATC.checklist.assistance))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
                Text(copy(Copy.msfs2024.beyondATC.checklist.ptt))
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

    @MainActor
    private static func pickBeyondATCInstaller(copy: CopyReader) -> URL? {
        let panel = NSOpenPanel()
        panel.title = copy(Copy.msfs2024.beyondATC.picker.installerTitle)
        panel.message = copy(Copy.msfs2024.beyondATC.picker.installerMessage)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let exeType = UTType(filenameExtension: "exe") {
            panel.allowedContentTypes = [exeType]
        }
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor
    private static func pickBeyondATCToolbar(copy: CopyReader) -> URL? {
        let panel = NSOpenPanel()
        panel.title = copy(Copy.msfs2024.beyondATC.picker.toolbarTitle)
        panel.message = copy(Copy.msfs2024.beyondATC.picker.toolbarMessage)
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .folder]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url : nil
    }
}
