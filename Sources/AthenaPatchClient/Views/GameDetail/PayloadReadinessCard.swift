// AthenaPatchClient -- Source availability and deployment state of one game's patch payloads.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct PayloadReadinessCard: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let viewModel: AthenaClientViewModel

    @State private var showAllPayloads = false

    var body: some View {
        let items = viewModel.detailSnapshot(for: entry).payloads
        let hasMissingSource = items.contains { $0.deploymentState == .sourceMissing }
        let deployedCount = items.filter {
            if case .deployed = $0.deploymentState { return true }
            return false
        }.count
        let uniqueSources = Set(items.map(\.payload.source)).count

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(copy(Copy.gamedetail.payloads.title), systemImage: "shippingbox.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                if items.count > 4 {
                    Text(copy(Copy.gamedetail.payloads.summary(
                        deployed: String(deployedCount),
                        total: String(items.count),
                        uniqueSources: String(uniqueSources)
                    )))
                        .font(.caption.monospaced())
                        .foregroundStyle(deployedCount == items.count ? AthenaTheme.emerald : AthenaTheme.muted)
                }
                Spacer()
                if hasMissingSource {
                    Button {
                        Task { await viewModel.fetchPayloads(for: entry) }
                    } label: {
                        Label(copy(Copy.gamedetail.payloads.downloadVerified), systemImage: "arrow.down.circle")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy)
                }
            }
            if items.count > 4 {
                DisclosureGroup(
                    copy(showAllPayloads
                        ? Copy.gamedetail.payloads.hideTargets(count: String(items.count))
                        : Copy.gamedetail.payloads.inspectTargets(count: String(items.count))
                    ),
                    isExpanded: $showAllPayloads
                ) {
                    VStack(spacing: 6) {
                        ForEach(items) { item in
                            payloadRow(for: item)
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(AthenaTheme.muted)
            } else {
                ForEach(items) { item in
                    payloadRow(for: item)
                }
            }
        }
        .athenaCard()
    }

    private func payloadRow(for item: PayloadAvailability) -> some View {
        HStack(spacing: 8) {
            payloadStatusIcon(for: item.deploymentState)
            Text("\(item.payload.source) → \(item.payload.destination)")
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            payloadStatusBadge(for: item)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(AthenaTheme.canvas.opacity(0.65))
        )
    }

    @ViewBuilder
    private func payloadStatusIcon(for state: PayloadDeploymentState) -> some View {
        switch state {
        case .deployed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(AthenaTheme.emerald)
        case .notDeployed:
            Image(systemName: "circle.dashed")
                .foregroundStyle(AthenaTheme.muted)
        case .outdated(_, _, let hasBackup):
            Image(systemName: hasBackup ? "arrow.down.circle.fill" : "doc.badge.gearshape")
                .foregroundStyle(AthenaTheme.amber)
        case .sourceMissing:
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(AthenaTheme.muted)
        }
    }

    @ViewBuilder
    private func payloadStatusBadge(for item: PayloadAvailability) -> some View {
        switch item.deploymentState {
        case .deployed(let sha256Prefix, let hasBackup):
            HStack(spacing: 6) {
                if hasBackup {
                    Text(copy(Copy.gamedetail.payloads.backupPreserved))
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Text(copy(Copy.gamedetail.payloads.deployed(shaPrefix: sha256Prefix)))
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(AthenaTheme.emerald)
            }
        case .notDeployed:
            HStack(spacing: 6) {
                if item.isAvailable {
                    Text(copy(Copy.gamedetail.payloads.payloadBuilt))
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Text(copy(Copy.gamedetail.payloads.notDeployed))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AthenaTheme.gold)
            }
        case .outdated(let installedPrefix, let availablePrefix, let hasBackup):
            HStack(spacing: 6) {
                if hasBackup || !item.payload.replacesStockFile {
                    Text(copy(Copy.gamedetail.payloads.updateAvailable(
                        installedPrefix: installedPrefix,
                        availablePrefix: availablePrefix
                    )))
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(AthenaTheme.amber)
                } else {
                    Text(copy(Copy.gamedetail.payloads.differentFile(installedPrefix: installedPrefix)))
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(AthenaTheme.amber)
                }
            }
        case .sourceMissing:
            Text(copy(Copy.gamedetail.payloads.sourceMissing))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AthenaTheme.muted)
        }
    }
}
