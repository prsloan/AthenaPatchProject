// AthenaPatchClient -- Crash and telemetry diagnostics for games whose engine has a registered diagnoser.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI
import UniformTypeIdentifiers

struct CrashDiagnosticsCard: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let engineName: String
    /// The game's UI extension, which may contribute extra actions and result panels.
    let detailExtension: (any GameDetailExtension)?
    let viewModel: AthenaClientViewModel

    @State private var showingCrashImporter = false

    var body: some View {
        card.fileImporter(
            isPresented: $showingCrashImporter,
            allowedContentTypes: [.xml, .plainText, .log],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await viewModel.inspectCrashFile(at: url, for: entry) }
            }
        }
    }

    private var card: some View {
        let currentResult = viewModel.crashResultsByGame[entry.id]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(copy(Copy.gamedetail.crash.title(engineName: engineName)), systemImage: "waveform.path.ecg")
                    .font(.headline)
                    .foregroundStyle(AthenaTheme.violet)
                Spacer()
                if entry.manifest.crashReportSubpath != nil {
                    Button(copy(Copy.gamedetail.crash.scanLatest)) {
                        Task { await viewModel.scanLatestCrash(for: entry) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.violet)
                }
                if let ext = detailExtension, let actions = ext.diagnosticActions(for: entry) {
                    actions
                }
                Button(copy(Copy.gamedetail.crash.inspectLog)) {
                    showingCrashImporter = true
                }
                .buttonStyle(.bordered)
            }

            Text(copy(Copy.gamedetail.crash.subtitle(title: entry.manifest.title, engineName: engineName)))
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)

            if let result = currentResult {
                VStack(alignment: .leading, spacing: 8) {
                    Text(result.sourcePath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(AthenaTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)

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
}
