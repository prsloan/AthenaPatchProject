// AthenaPatchClient -- Feature-scoped ForzaTech ViewModel & UI extension (DI via GameExtensionHost).
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import Observation
import SwiftUI

@MainActor
@Observable
final class ForzaTechDetailViewModel {
    var stallResultsByGame: [String: GameStallResult] = [:]

    @ObservationIgnored private weak var host: (any GameExtensionHost)?

    init(host: any GameExtensionHost) {
        self.host = host
    }

    func setStallProbe(enabled: Bool, appId: UInt32) async {
        await host?.setProfileValue(enabled ? "1" : nil, forKey: "MGF_FH6_STALL_LOG", appId: appId)
    }

    func scanLatestStallLog(for entry: LibraryEntry) {
        guard let latest = StallLogParser.findLatestStallLog(for: entry) else {
            host?.setStatus("No stall probe logs found for \(entry.manifest.title). Enable Stall Correlation Probe (MGF_FH6_STALL_LOG=1) and run a session first.")
            return
        }
        do {
            let content = try String(contentsOf: latest, encoding: .utf8)
            let summary = StallLogParser.parse(content)
            stallResultsByGame[entry.id] = GameStallResult(sourcePath: latest.path, summary: summary)
            host?.setStatus("Loaded stall correlation log \(latest.lastPathComponent).")
            host?.setError(nil)
        } catch {
            host?.setError("Could not read \(latest.lastPathComponent): \(error.localizedDescription)")
        }
    }
}

@MainActor
struct ForzaTechDetailExtension: GameDetailExtension {
    let extensionId = "forzatech"
    let viewModel: ForzaTechDetailViewModel

    func quickToggles(for entry: LibraryEntry) -> AnyView? {
        guard let appId = entry.manifest.steamAppId, appId > 0 else { return nil }
        let isOn = entry.activeProfile?.values["MGF_FH6_STALL_LOG"] == "1"
        return AnyView(
            Toggle("Stall Correlation Probe", isOn: Binding(
                get: { isOn },
                set: { enabled in
                    Task { await viewModel.setStallProbe(enabled: enabled, appId: appId) }
                }
            ))
            .toggleStyle(.switch)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white)
            .controlSize(.small)
        )
    }

    func diagnosticActions(for entry: LibraryEntry) -> AnyView? {
        AnyView(
            Button("Read Latest Stall Log") {
                viewModel.scanLatestStallLog(for: entry)
            }
            .buttonStyle(.bordered)
        )
    }

    func diagnosticResultView(for entry: LibraryEntry) -> AnyView? {
        AnyView(ForzaStallResultContainer(entryId: entry.id, viewModel: viewModel))
    }
}

private struct ForzaStallResultContainer: View {
    let entryId: String
    let viewModel: ForzaTechDetailViewModel

    var body: some View {
        if let stall = viewModel.stallResultsByGame[entryId] {
            ForzaStallSummaryCard(stall: stall)
        }
    }
}

private struct ForzaStallSummaryCard: View {
    let stall: GameStallResult

    var body: some View {
        let s = stall.summary
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Stall Correlation Summary", systemImage: "gauge.with.dots.needle.67percent")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthenaTheme.gold)
                Spacer()
                Text(URL(fileURLWithPath: stall.sourcePath).lastPathComponent)
                    .font(.caption2.monospaced())
                    .foregroundStyle(AthenaTheme.muted)
            }

            Text(s.headline)
                .font(.callout.weight(.medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 14) {
                metric(label: "Uptime", value: "\(Int(s.uptimeSeconds))s")
                metric(label: "D3D Calls", value: "\(s.totalD3DCalls)")
                metric(label: "Worst D3D Gap", value: String(format: "%.1f ms", s.worstD3DGapMs))
                metric(label: "Worst Rosetta", value: String(format: "%.1f ms", s.worstRosettaStopMs))
                metric(label: "Worst Sched", value: String(format: "%.1f ms", s.worstSchedStallMs))
                metric(label: "Gaps ≥200ms", value: "\(s.totalGapsAbove200ms)")
            }

            if !s.countsByHint.isEmpty {
                HStack(spacing: 6) {
                    ForEach(s.countsByHint.keys.sorted(), id: \.self) { hint in
                        Text("\(hint): \(s.countsByHint[hint] ?? 0)")
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .foregroundStyle(AthenaTheme.amber)
                            .background(Capsule().fill(AthenaTheme.amber.opacity(0.15)))
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AthenaTheme.surfaceElevated)
        )
    }

    private func metric(label: String, value: String) -> some View {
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
