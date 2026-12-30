// AthenaPatchClient -- Feature-scoped ForzaTech ViewModel & UI extension (DI via GameExtensionHost).
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import Observation
import SwiftUI

@MainActor
@Observable
final class ForzaTechDetailViewModel {
    var stallResultsByGame: [String: GameStallResult] = [:]
    private(set) var isScanningStallLog: Bool = false

    @ObservationIgnored private weak var host: (any GameExtensionHost)?

    init(host: any GameExtensionHost) {
        self.host = host
    }

    func setStallProbe(enabled: Bool, appId: UInt32) async {
        await host?.setProfileValue(enabled ? "1" : nil, forKey: "MGF_FH6_STALL_LOG", appId: appId)
    }

    func scanLatestStallLog(for entry: LibraryEntry) async {
        guard !isScanningStallLog else { return }
        isScanningStallLog = true
        defer { isScanningStallLog = false }

        let result: Result<(URL, StallLogSummary)?, Error> = await runOffMain {
            guard let latest = StallLogParser.findLatestStallLog(for: entry) else {
                return .success(nil)
            }
            do {
                let data = try Data(contentsOf: latest)
                let content = String(decoding: data, as: UTF8.self)
                return .success((latest, StallLogParser.parse(content)))
            } catch {
                return .failure(error)
            }
        }

        switch result {
        case .success(nil):
            host?.setStatus(host?.copyText(Copy.forzatech.status.noStallLogs(title: entry.manifest.title)))
        case .success(let (latest, summary)?):
            stallResultsByGame[entry.id] = GameStallResult(sourcePath: latest.path, summary: summary)
            host?.setStatus(host?.copyText(Copy.forzatech.status.loadedStallLog(fileName: latest.lastPathComponent)))
            host?.setError(nil)
        case .failure(let error):
            host?.setError(host?.copyText(Copy.common.error.readFailed(
                fileName: "stall log",
                reason: error.localizedDescription
            )))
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
        return AnyView(ForzaStallProbeToggle(appId: appId, isOn: isOn, viewModel: viewModel))
    }

    func diagnosticActions(for entry: LibraryEntry) -> AnyView? {
        AnyView(ForzaReadStallLogButton(entry: entry, viewModel: viewModel))
    }

    func diagnosticResultView(for entry: LibraryEntry) -> AnyView? {
        AnyView(ForzaStallResultContainer(entryId: entry.id, viewModel: viewModel))
    }
}

private struct ForzaStallProbeToggle: View {
    @Environment(\.copy) private var copy
    let appId: UInt32
    let isOn: Bool
    let viewModel: ForzaTechDetailViewModel

    var body: some View {
        Toggle(copy(Copy.forzatech.toggle.stallProbe), isOn: Binding(
            get: { isOn },
            set: { enabled in
                Task { await viewModel.setStallProbe(enabled: enabled, appId: appId) }
            }
        ))
        .toggleStyle(.switch)
        .font(.caption.weight(.medium))
        .foregroundStyle(.white)
        .controlSize(.small)
    }
}

private struct ForzaReadStallLogButton: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let viewModel: ForzaTechDetailViewModel

    var body: some View {
        Button(copy(Copy.forzatech.button.readStallLog)) {
            Task { await viewModel.scanLatestStallLog(for: entry) }
        }
        .buttonStyle(.bordered)
        .disabled(viewModel.isScanningStallLog)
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
    @Environment(\.copy) private var copy
    let stall: GameStallResult

    var body: some View {
        let s = stall.summary
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(copy(Copy.forzatech.summary.title), systemImage: "gauge.with.dots.needle.67percent")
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
                metric(
                    label: copy(Copy.forzatech.metric.uptime),
                    value: copy(Copy.forzatech.metric.secondsValue(seconds: String(Int(s.uptimeSeconds))))
                )
                metric(label: copy(Copy.forzatech.metric.d3dCalls), value: "\(s.totalD3DCalls)")
                metric(
                    label: copy(Copy.forzatech.metric.worstD3DGap),
                    value: copy(Copy.forzatech.metric.msValue(ms: String(format: "%.1f", s.worstD3DGapMs)))
                )
                metric(
                    label: copy(Copy.forzatech.metric.worstRosetta),
                    value: copy(Copy.forzatech.metric.msValue(ms: String(format: "%.1f", s.worstRosettaStopMs)))
                )
                metric(
                    label: copy(Copy.forzatech.metric.worstSched),
                    value: copy(Copy.forzatech.metric.msValue(ms: String(format: "%.1f", s.worstSchedStallMs)))
                )
                metric(label: copy(Copy.forzatech.metric.gapsAbove200ms), value: "\(s.totalGapsAbove200ms)")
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
