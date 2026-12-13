// AthenaPatchClient -- FSLTL Traffic Base Models install, update, and removal subview.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSFSLTLSection: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Binding var isExpanded: Bool

    @State private var confirmFSLTLInstall: Bool = false
    @State private var confirmFSLTLRemove: Bool = false

    var body: some View {
        let fsltl = viewModel.fsltlState

        MSFSCollapsibleAddOnSection(
            title: "FSLTL Traffic Base Models (Shared AI Liveries)",
            systemImage: "airplane",
            isExpanded: $isExpanded
        ) {
            if fsltl.isInstalled {
                Text(fsltl.installedVersion.map { "v\($0)" } ?? "Installed")
                    .font(.caption.monospaced())
                    .foregroundStyle(AthenaTheme.emerald)
            } else {
                Text("Not installed")
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
        } content: {
                Text("Free airline aircraft & livery pack installed natively from official FSLTL GitHub Releases into MSFS 2024 Community (no FlyByWire Electron app needed). Powers BeyondATC traffic injection and vPilot VATSIM model matching.")
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)

                HStack(spacing: 10) {
                    AthenaStatusPill(
                        title: "Package",
                        value: fsltl.isInstalled ? (fsltl.installedVersion.map { "v\($0)" } ?? "Installed") : "Not Installed",
                        tint: fsltl.isInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "vPilot Rules",
                        value: fsltl.hasVMRRules ? ".vmr Included" : "Included on Install",
                        tint: fsltl.hasVMRRules ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "Size",
                        value: "~9.7 GB DL · ~56 GB",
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
                        Button("Cancel") {
                            viewModel.cancelFSLTLInstall()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Stops the download. Anything already installed is left as it is.")
                    }
                }

                HStack(spacing: 10) {
                    if !fsltl.isInstalled {
                        Button {
                            confirmFSLTLInstall = true
                        } label: {
                            Label("Install FSLTL Base Models", systemImage: "arrow.down.circle.fill")
                                .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AthenaTheme.gold)
                        .foregroundStyle(.black)
                        .disabled(viewModel.isBusy || viewModel.isInstallingFSLTL || entry.installation?.compatDataPrefix == nil)
                        .alert("Install FSLTL Traffic Base Models?", isPresented: $confirmFSLTLInstall) {
                            Button("Download & Install") {
                                viewModel.installFSLTL(for: entry)
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This downloads ~9.7 GB from official FSLTL GitHub Releases and unpacks to ~56 GB in MSFS 2024's Community folder (about 66 GB of temporary free space is needed during installation). Verified parts are cached if your connection drops so retrying resumes where it left off.")
                        }
                    } else {
                        Button {
                            viewModel.installFSLTL(for: entry)
                        } label: {
                            Label("Check for Update", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(viewModel.isBusy || viewModel.isInstallingFSLTL)
                        .help("Downloads the latest release only if it is newer than the installed one. To repair an install, remove it and install again.")

                        Button {
                            Finder.reveal(path: fsltl.packageDirectoryPath)
                        } label: {
                            Label("Open Folder", systemImage: "folder")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            confirmFSLTLRemove = true
                        } label: {
                            Label("Remove", systemImage: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .disabled(viewModel.isBusy || viewModel.isInstallingFSLTL)
                        .alert("Remove FSLTL Traffic Base Models?", isPresented: $confirmFSLTLRemove) {
                            Button("Remove", role: .destructive) {
                                Task { await viewModel.removeFSLTL(for: entry) }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This permanently deletes the ~56 GB fsltl-traffic-base folder from MSFS 2024's Community directory. You can reinstall it later from GitHub Releases.")
                        }
                    }

                    Spacer()

                    Link(destination: FSLTLBaseModels.releasesPageURL) {
                        Label("FSLTL Releases", systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                }
        }
    }
}
