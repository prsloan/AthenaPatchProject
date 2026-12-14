// AthenaPatchClient -- Modular MSFS 2024 Add-ons & Telemetry Setup container composing
// SimConnect/AI Traffic, FSLTL, BeyondATC, Telemetry Bridge (+ background daemon), and vPilot.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSATCPanelCard: View {
    let entry: LibraryEntry
    @Bindable var viewModel: MSFS2024DetailViewModel
    @Environment(\.copy) private var copy

    @State private var fsltlExpanded: Bool = false
    @State private var beyondATCExpanded: Bool = true
    @State private var telemetryExpanded: Bool = true
    @State private var vatsimExpanded: Bool = false
    @State private var highlightedSection: MSFSAddOnSection? = nil

    var body: some View {
        let simConnect = viewModel.simConnectState
        let fsltl = viewModel.fsltlState
        let batc = viewModel.beyondATCState
        let telemetry = viewModel.telemetryState
        let daemon = viewModel.telemetryDaemonStatus
        let vp = viewModel.vPilotState

        VStack(alignment: .leading, spacing: 12) {
            Button {
                let willExpand = !viewModel.isAddOnsPanelExpanded
                withAnimation(.easeInOut(duration: 0.18)) {
                    viewModel.isAddOnsPanelExpanded = willExpand
                }
                if willExpand {
                    viewModel.refreshATCStatus(for: entry)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: viewModel.isAddOnsPanelExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .frame(width: 12)
                    Label(copy(Copy.msfs2024.addonsPanel.title), systemImage: "puzzlepiece.extension")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(copy(Copy.msfs2024.addonsPanel.badge))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.gold)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AthenaTheme.gold.opacity(0.16)))
                    Spacer()
                    headerSummaryBadge(fsltl: fsltl, batc: batc, telemetry: telemetry, daemon: daemon, vp: vp, simConnect: simConnect)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if viewModel.isAddOnsPanelExpanded {
                Divider().overlay(AthenaTheme.border)

                MSFSSimConnectAndTrafficSection(entry: entry, viewModel: viewModel)
                    .modifier(DeepLinkSectionModifier(section: .shared, highlightedSection: highlightedSection))
                MSFSFSLTLSection(entry: entry, viewModel: viewModel, isExpanded: $fsltlExpanded)
                    .modifier(DeepLinkSectionModifier(section: .fsltl, highlightedSection: highlightedSection))
                MSFSBeyondATCSection(entry: entry, viewModel: viewModel, isExpanded: $beyondATCExpanded)
                    .modifier(DeepLinkSectionModifier(section: .beyondATC, highlightedSection: highlightedSection))
                MSFSTelemetryBridgeSection(entry: entry, viewModel: viewModel, isExpanded: $telemetryExpanded)
                    .modifier(DeepLinkSectionModifier(section: .telemetry, highlightedSection: highlightedSection))
                MSFSVPilotSection(entry: entry, viewModel: viewModel, isExpanded: $vatsimExpanded)
                    .modifier(DeepLinkSectionModifier(section: .vatsim, highlightedSection: highlightedSection))

                HStack(spacing: 6) {
                    Image(systemName: "globe")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    Text(copy(Copy.msfs2024.addonsPanel.footer))
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                }
            }
        }
        .athenaCard()
        .onChange(of: viewModel.addOnSectionRequest?.id) { _, _ in
            guard let request = viewModel.addOnSectionRequest else { return }
            let target = request.section
            let requestId = request.id
            withAnimation(.easeInOut(duration: 0.18)) {
                switch target {
                case .shared:
                    break
                case .fsltl:
                    fsltlExpanded = true
                case .beyondATC:
                    beyondATCExpanded = true
                case .telemetry:
                    telemetryExpanded = true
                case .vatsim:
                    vatsimExpanded = true
                }
                highlightedSection = target
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                if viewModel.addOnSectionRequest?.id == requestId {
                    withAnimation(.easeOut(duration: 0.35)) {
                        highlightedSection = nil
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func headerSummaryBadge(
        fsltl: FSLTLBaseState,
        batc: BeyondATCState,
        telemetry: TelemetryBridgeState,
        daemon: TelemetryBridgeAgentStatus,
        vp: VPilotState,
        simConnect: SimConnectState
    ) -> some View {
        let running = [
            batc.isRunning ? copy(Copy.msfs2024.product.beyondATC) : nil,
            daemon.isEnabled
                ? (daemon.isRunning ? copy(Copy.msfs2024.addonsPanel.summary.itemTelemetryDaemon) : nil)
                : (telemetry.isRunning ? copy(Copy.msfs2024.addonsPanel.summary.itemTelemetry) : nil),
            vp.isRunning ? copy(Copy.msfs2024.product.vPilot) : nil,
        ].compactMap { $0 }
        let installedCount = [fsltl.isInstalled, batc.isInstalled, vp.isInstalled].filter { $0 }.count

        if !running.isEmpty {
            Text(copy(Copy.msfs2024.addonsPanel.summary.active(running: running.joined(separator: " + "))))
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
        } else if installedCount > 0 {
            Text(
                viewModel.simConnectListening
                    ? copy(Copy.msfs2024.addonsPanel.summary.installedLive(count: String(installedCount)))
                    : copy(Copy.msfs2024.addonsPanel.summary.installed(count: String(installedCount)))
            )
                .font(.caption.monospaced())
                .foregroundStyle(viewModel.simConnectListening ? AthenaTheme.emerald : AthenaTheme.muted)
        } else if simConnect.localEnabled {
            Text(copy(Copy.msfs2024.addonsPanel.summary.simConnectReady))
                .font(.caption.monospaced())
                .foregroundStyle(AthenaTheme.muted)
        } else {
            Text(copy(Copy.common.status.optional))
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
        }
    }
}

/// Shared collapsible sub-section container used by FSLTL, BeyondATC, Telemetry Bridge, and vPilot
/// inside `MSFSATCPanelCard`.
struct MSFSCollapsibleAddOnSection<Badge: View, Content: View>: View {
    let title: String
    let systemImage: String
    @Binding var isExpanded: Bool
    @ViewBuilder let badge: () -> Badge
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .frame(width: 10)
                    Label(title, systemImage: systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    badge()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                content()
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.canvas.opacity(0.55))
        )
    }
}

/// Attaches the `ScrollViewReader` anchor ID and draws a brief golden focus ring when deep-linked
/// from `MSFSFlightToolsBar` so the user's eye lands directly on the setup section.
private struct DeepLinkSectionModifier: ViewModifier {
    let section: MSFSAddOnSection
    let highlightedSection: MSFSAddOnSection?

    func body(content: Content) -> some View {
        let isHighlighted = highlightedSection == section
        content
            .id(section.scrollAnchorId)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(AthenaTheme.gold.opacity(isHighlighted ? 0.9 : 0), lineWidth: 2)
            )
    }
}
