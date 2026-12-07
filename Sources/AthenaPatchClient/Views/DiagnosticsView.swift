// AthenaPatchClient -- System Readiness Doctor and Crash Report Diagnostics view.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI
import UniformTypeIdentifiers

struct DiagnosticsView: View {
    @ObservedObject var viewModel: AthenaClientViewModel
    @State private var showingFileImporter = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                doctorCard
                crashAnalyzerCard
            }
            .padding(24)
        }
        .background(AthenaTheme.canvas)
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.xml, .plainText, .log],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.inspectCrashFile(at: url)
            }
        }
    }

    private var doctorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Environment Readiness", systemImage: "checkmark.shield.fill")
                    .font(.headline)
                    .foregroundStyle(AthenaTheme.gold)
                Spacer()
                Button {
                    viewModel.refreshDoctor()
                } label: {
                    Label("Re-check", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }

            VStack(spacing: 8) {
                ForEach(viewModel.doctorChecks) { item in
                    HStack(spacing: 10) {
                        Image(systemName: item.isHealthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(item.isHealthy ? AthenaTheme.emerald : AthenaTheme.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.white)
                            Text(item.detail)
                                .font(.caption2.monospaced())
                                .foregroundStyle(AthenaTheme.muted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AthenaTheme.canvas.opacity(0.65))
                    )
                }
            }
        }
        .athenaCard()
    }

    private var crashAnalyzerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Crash Diagnostics", systemImage: "waveform.path.ecg")
                    .font(.headline)
                    .foregroundStyle(AthenaTheme.violet)
                Spacer()
                Button("Scan Latest FH6 Crash") {
                    viewModel.scanLatestForzaCrashReport()
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.violet)

                Button("Open Log File…") {
                    showingFileImporter = true
                }
                .buttonStyle(.bordered)
            }

            Text("Parses game crash reports (starting with ForzaTech CrashReport.xml) through Athena Patch Interface's extensible CrashDiagnosticEngine.")
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)

            if let diag = viewModel.crashDiagnosis {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(diag.engineName)
                            .font(.caption.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .foregroundStyle(AthenaTheme.gold)
                            .background(Capsule().fill(AthenaTheme.gold.opacity(0.18)))
                        if let path = viewModel.crashSourcePath {
                            Text(path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(AthenaTheme.muted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Text(diag.headline)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    if !diag.details.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(diag.details.keys.sorted(), id: \.self) { key in
                                HStack {
                                    Text("\(key):")
                                        .font(.caption.monospaced().weight(.semibold))
                                        .foregroundStyle(AthenaTheme.muted)
                                    Text(diag.details[key] ?? "")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AthenaTheme.surfaceElevated)
                )
            }
        }
        .athenaCard()
    }
}
