// AthenaPatchClient -- FSLTL Traffic Base Models install, update, and removal subview.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSFSLTLSection: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Binding var isExpanded: Bool
    @Environment(\.copy) private var copy

    @State private var confirmFSLTLInstall: Bool = false
    @State private var confirmFSLTLRemove: Bool = false

    var body: some View {
        let fsltl = viewModel.fsltlState

        MSFSCollapsibleAddOnSection(
            title: copy(Copy.msfs2024.fsltl.title),
            systemImage: "airplane",
            isExpanded: $isExpanded
        ) {
            if fsltl.isInstalled {
                Text(fsltl.installedVersion.map { "v\($0)" } ?? copy(Copy.common.status.installed))
                    .font(.caption.monospaced())
                    .foregroundStyle(AthenaTheme.emerald)
            } else {
                Text(copy(Copy.common.status.notInstalled))
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
        } content: {
            Text(copy(Copy.msfs2024.fsltl.description))
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 10) {
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.fsltl.pill.packageTitle),
                    value: fsltl.isInstalled
                        ? (fsltl.installedVersion.map { "v\($0)" } ?? copy(Copy.common.status.installed))
                        : copy(Copy.msfs2024.fsltl.pill.packageNotInstalled),
                    tint: fsltl.isInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                )
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.fsltl.pill.vmrTitle),
                    value: fsltl.hasVMRRules ? copy(Copy.msfs2024.fsltl.pill.vmrIncluded) : copy(Copy.msfs2024.fsltl.pill.vmrOnInstall),
                    tint: fsltl.hasVMRRules ? AthenaTheme.emerald : AthenaTheme.muted
                )
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.fsltl.pill.sizeTitle),
                    value: copy(Copy.msfs2024.fsltl.pill.sizeValue),
                    tint: AthenaTheme.muted
                )
            }

            if viewModel.isInstallingFSLTL {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(viewModel.fsltlProgress ?? "")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.gold)
                    Spacer()
                    Button(copy(Copy.common.action.cancel)) {
                        viewModel.cancelFSLTLInstall()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(copy(Copy.msfs2024.fsltl.button.cancelHelp))
                }
            }

            HStack(spacing: 10) {
                if !fsltl.isInstalled {
                    Button {
                        confirmFSLTLInstall = true
                    } label: {
                        Label(copy(Copy.msfs2024.fsltl.button.install), systemImage: "arrow.down.circle.fill")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy || viewModel.isInstallingFSLTL || entry.installation?.compatDataPrefix == nil)
                    .alert(copy(Copy.msfs2024.fsltl.alert.installTitle), isPresented: $confirmFSLTLInstall) {
                        Button(copy(Copy.msfs2024.fsltl.alert.installConfirm)) {
                            viewModel.installFSLTL(for: entry)
                        }
                        Button(copy(Copy.common.action.cancel), role: .cancel) {}
                    } message: {
                        Text(copy(Copy.msfs2024.fsltl.alert.installMessage))
                    }
                } else {
                    Button {
                        viewModel.installFSLTL(for: entry)
                    } label: {
                        Label(copy(Copy.msfs2024.fsltl.button.checkUpdate), systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isBusy || viewModel.isInstallingFSLTL)
                    .help(copy(Copy.msfs2024.fsltl.button.checkUpdateHelp))

                    Button {
                        Finder.reveal(path: fsltl.packageDirectoryPath)
                    } label: {
                        Label(copy(Copy.common.action.openFolder), systemImage: "folder")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        confirmFSLTLRemove = true
                    } label: {
                        Label(copy(Copy.common.action.remove), systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(viewModel.isBusy || viewModel.isInstallingFSLTL)
                    .alert(copy(Copy.msfs2024.fsltl.alert.removeTitle), isPresented: $confirmFSLTLRemove) {
                        Button(copy(Copy.common.action.remove), role: .destructive) {
                            Task { await viewModel.removeFSLTL(for: entry) }
                        }
                        Button(copy(Copy.common.action.cancel), role: .cancel) {}
                    } message: {
                        Text(copy(Copy.msfs2024.fsltl.alert.removeMessage))
                    }
                }

                Spacer()

                Link(destination: FSLTLBaseModels.releasesPageURL) {
                    Label(copy(Copy.msfs2024.fsltl.button.releasesLink), systemImage: "arrow.up.right.square")
                        .font(.caption)
                }
            }
        }
    }
}
