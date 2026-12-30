// AthenaPatchClient -- Crash and telemetry diagnostics for games whose engine has a registered diagnoser.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct CrashDiagnosticsCard: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let engineName: String
    /// The game's UI extension, which may contribute extra actions and result panels.
    let detailExtension: (any GameDetailExtension)?
    let viewModel: AthenaClientViewModel

    var body: some View {
        let currentResult = viewModel.crashResultsByGame[entry.id]
        let files = viewModel.detailSnapshot(for: entry).diagnosticFiles

        VStack(alignment: .leading, spacing: 10) {
            Label(copy(Copy.gamedetail.crash.title(engineName: engineName)), systemImage: "waveform.path.ecg")
                .font(.headline)
                .foregroundStyle(AthenaTheme.violet)

            Text(copy(Copy.gamedetail.crash.subtitle(title: entry.manifest.title, engineName: engineName)))
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 8) {
                if entry.manifest.crashReportSubpath != nil {
                    Button(copy(Copy.gamedetail.crash.scanLatest)) {
                        Task { await viewModel.scanLatestCrash(for: entry) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.violet)
                    .disabled(viewModel.isInspectingDiagnostics)
                }
                if let ext = detailExtension, let actions = ext.diagnosticActions(for: entry) {
                    actions
                }
                findLogsControl(files: files)
                Button(copy(Copy.gamedetail.crash.inspectLog)) {
                    Task { await viewModel.pickAndInspectCrashLog(for: entry) }
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isInspectingDiagnostics)
                Spacer(minLength: 0)
            }

            if let result = currentResult {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(result.sourcePath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(AthenaTheme.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            Finder.reveal(path: result.sourcePath)
                        } label: {
                            Label(copy(Copy.gamedetail.crash.revealFile), systemImage: "folder")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button {
                            viewModel.openReportIssueSheet(for: entry)
                        } label: {
                            Label(copy(Copy.gamedetail.crash.reportWithCrash), systemImage: "exclamationmark.bubble")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    Text(result.diagnosis.headline)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    if !result.diagnosis.details.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(result.diagnosis.details.keys.sorted(), id: \.self) { key in
                                HStack {
                                    Text("\(key):")
                                        .font(.caption.monospaced().weight(.semibold))
                                        .foregroundStyle(AthenaTheme.muted)
                                    Text(result.diagnosis.details[key] ?? "")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AthenaTheme.surfaceElevated)
                )
            }

            if let ext = detailExtension, let diagView = ext.diagnosticResultView(for: entry) {
                diagView
            }
        }
        .athenaCard()
    }

    @ViewBuilder
    private func findLogsControl(files: GameDiagnosticFiles) -> some View {
        let hasAnyKnownTarget = files.latestCrashReport != nil
            || files.crashReportDirectory != nil
            || files.wineLog != nil
            || files.wineLogDirectory != nil

        if hasAnyKnownTarget {
            Menu {
                if let latestCrash = files.latestCrashReport {
                    Button {
                        Finder.reveal(latestCrash)
                    } label: {
                        Label(
                            copy(Copy.gamedetail.crash.revealLatestCrash(fileName: latestCrash.lastPathComponent)),
                            systemImage: "doc.text.magnifyingglass"
                        )
                    }
                }
                if let crashDir = files.crashReportDirectory {
                    Button {
                        Finder.openDirectory(crashDir)
                    } label: {
                        Label(copy(Copy.gamedetail.crash.revealCrashFolder), systemImage: "folder")
                    }
                }
                if let wineLog = files.wineLog {
                    Button {
                        Finder.reveal(wineLog)
                    } label: {
                        Label(copy(Copy.gamedetail.crash.revealWineLog), systemImage: "terminal")
                    }
                } else if let wineDir = files.wineLogDirectory {
                    Button {
                        Finder.openDirectory(wineDir)
                    } label: {
                        Label(copy(Copy.gamedetail.crash.revealWineLog), systemImage: "folder")
                    }
                }
            } label: {
                Label(copy(Copy.gamedetail.crash.findLogs), systemImage: "folder")
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .help(copy(Copy.gamedetail.crash.revealLogsHelp))
        } else {
            Button {
                Task { await viewModel.revealPrimaryLogs(for: entry) }
            } label: {
                Label(copy(Copy.gamedetail.crash.findLogs), systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .help(copy(Copy.gamedetail.crash.revealLogsHelp))
        }
    }
}
