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

    var body: some View {
        let batc = viewModel.beyondATCState
        let fsltl = viewModel.fsltlState

        MSFSCollapsibleAddOnSection(
            title: "BeyondATC (Offline AI ATC & Traffic)",
            systemImage: "waveform",
            isExpanded: $isExpanded
        ) {
            if batc.isRunning {
                Text("Running")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(AthenaTheme.emerald)
            } else if batc.isInstalled {
                Text(batc.hasToolbarInstalled ? "Installed · Toolbar OK" : "Installed")
                    .font(.caption.monospaced())
                    .foregroundStyle(AthenaTheme.emerald)
            } else {
                Text("Not installed")
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
        } content: {
                Text("Runs BeyondATC in an isolated Rosetta 2 Wine prefix wired to MSFS 2024 via SimConnect TCP and the in-sim WebSocket toolbar (ws://127.0.0.1:41716). Download your licensed installer and optional toolbar from beyondatc.net, then select them below.")
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)

                HStack(spacing: 10) {
                    AthenaStatusPill(
                        title: "App",
                        value: batc.isInstalled ? "Installed" : "Not Installed",
                        tint: batc.isInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "In-Sim Toolbar",
                        value: batc.hasToolbarInstalled ? (batc.toolbarVersion.map { "v\($0)" } ?? "Installed") : "Optional",
                        tint: batc.hasToolbarInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "SimConnect",
                        value: batc.hasSimConnectCfg ? "Wired" : "Auto-wired",
                        tint: batc.hasSimConnectCfg ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "Status",
                        value: batc.isRunning ? "Running" : "Stopped",
                        tint: batc.isRunning ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                }

                if !batc.runnerAvailable {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(AthenaTheme.amber)
                        Text("CrossOver Rosetta runner not found under NotProton yet. Launch MSFS 2024 once via Steam first.")
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.amber)
                    }
                } else if !fsltl.isInstalled {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(AthenaTheme.gold)
                        Text("Tip: Install FSLTL Traffic Base Models above so BeyondATC can inject real airline liveries.")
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
                            if let url = Self.pickBeyondATCInstaller() {
                                Task { await viewModel.installBeyondATC(fromInstallerURL: url, for: entry) }
                            }
                        } label: {
                            Label("Install from Installer…", systemImage: "doc.badge.plus")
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
                            Label("Launch BeyondATC", systemImage: "play.fill")
                                .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AthenaTheme.gold)
                        .foregroundStyle(.black)
                        .disabled(viewModel.isBusy || batc.isRunning || !batc.runnerAvailable)

                        if batc.isRunning {
                            Button {
                                Task { await viewModel.stopBeyondATC(for: entry) }
                            } label: {
                                Label("Stop", systemImage: "stop.fill")
                                    .font(.callout.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .disabled(viewModel.isBusy)
                        }

                        Button {
                            if let url = Self.pickBeyondATCInstaller() {
                                Task { await viewModel.installBeyondATC(fromInstallerURL: url, for: entry) }
                            }
                        } label: {
                            Label("Update…", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(viewModel.isBusy || batc.isRunning || !batc.runnerAvailable)
                        .help("Select a newer BeyondATCInstaller.exe to update in place while keeping your login and settings.")

                        Button {
                            Finder.reveal(path: batc.installDirectoryPath)
                        } label: {
                            Label("Open Folder", systemImage: "folder")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        if let url = Self.pickBeyondATCToolbar() {
                            Task { await viewModel.installBeyondATCToolbar(fromURL: url, for: entry) }
                        }
                    } label: {
                        Label(batc.hasToolbarInstalled ? "Update Toolbar…" : "Install Toolbar…", systemImage: "menubar.rectangle")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isBusy || entry.installation?.compatDataPrefix == nil)
                    .help("Select the downloaded beyondatc-toolbar folder or .zip archive to install into MSFS 2024 Community.")

                    Spacer()

                    Link(destination: BeyondATC.downloadURL) {
                        Label("Get BeyondATC", systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("In-Sim BeyondATC Checklist")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AthenaTheme.gold)
                    Text("• SimBrief Account → create a free SimBrief account (no subscription required) and link your Pilot ID in BeyondATC to load flight plans.")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    Text("• Sound Settings → set Character Volume to 0% (silences MSFS's built-in ATC voices; stored in MSFS's cloud profile).")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    Text("• Assistance / Online Settings → turn off AI Radio Communications (ATC), Live Traffic, and Multiplayer so BeyondATC controls traffic cleanly.")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    Text("• Bind Push-to-Talk in BeyondATC to a joystick/yoke/controller button (or use the in-sim toolbar for click-to-respond) so it works while MSFS 2024 has focus.")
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
    private static func pickBeyondATCInstaller() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Select BeyondATCInstaller.exe"
        panel.message = "Choose the BeyondATCInstaller.exe file downloaded from beyondatc.net."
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
    private static func pickBeyondATCToolbar() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Select BeyondATC Toolbar"
        panel.message = "Choose the downloaded beyondatc-toolbar folder or its .zip archive."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .folder]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url : nil
    }
}
