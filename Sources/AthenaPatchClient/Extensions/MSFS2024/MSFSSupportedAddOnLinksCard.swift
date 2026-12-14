// AthenaPatchClient -- Dedicated card linking to third-party flight planning, moving map,
// ATC, and traffic add-ons supported and recommended for MSFS 2024.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSSupportedAddOnLinksCard: View {
    @Environment(\.copy) private var copy

    private struct SupportedLink: Identifiable {
        let id: String
        let titleKey: CopyText
        let subtitleKey: CopyText
        let icon: String
        let url: URL
    }

    private static let supportedLinks: [SupportedLink] = [
        SupportedLink(
            id: "simbrief",
            titleKey: Copy.msfs2024.product.simBrief,
            subtitleKey: Copy.msfs2024.supportedLinks.simBrief.subtitle,
            icon: "map",
            url: URL(string: "https://dispatch.simbrief.com")!
        ),
        SupportedLink(
            id: "navigraph",
            titleKey: Copy.msfs2024.product.navigraph,
            subtitleKey: Copy.msfs2024.supportedLinks.navigraph.subtitle,
            icon: "location.north.line",
            url: TelemetryBridgeManager.navigraphDownloadURL
        ),
        SupportedLink(
            id: "beyondatc",
            titleKey: Copy.msfs2024.product.beyondATC,
            subtitleKey: Copy.msfs2024.supportedLinks.beyondATC.subtitle,
            icon: "waveform",
            url: BeyondATC.websiteURL
        ),
        SupportedLink(
            id: "vatsim",
            titleKey: Copy.msfs2024.product.vatsim,
            subtitleKey: Copy.msfs2024.supportedLinks.vatsim.subtitle,
            icon: "antenna.radiowaves.left.and.right",
            url: URL(string: "https://vatsim.net")!
        ),
        SupportedLink(
            id: "vpilot",
            titleKey: Copy.msfs2024.product.vPilot,
            subtitleKey: Copy.msfs2024.supportedLinks.vPilot.subtitle,
            icon: "headphones",
            url: URL(string: "https://vpilot.rosscarlson.dev")!
        ),
        SupportedLink(
            id: "fsltl",
            titleKey: Copy.msfs2024.product.fsltl,
            subtitleKey: Copy.msfs2024.supportedLinks.fsltl.subtitle,
            icon: "airplane",
            url: FSLTLBaseModels.websiteURL
        ),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(copy(Copy.msfs2024.supportedLinks.title), systemImage: "link.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(copy(Copy.msfs2024.supportedLinks.note))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
            }

            Text(copy(Copy.msfs2024.supportedLinks.description))
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 165, maximum: 240), spacing: 10)],
                alignment: .leading,
                spacing: 10
            ) {
                ForEach(Self.supportedLinks) { item in
                    Link(destination: item.url) {
                        HStack(spacing: 8) {
                            Image(systemName: item.icon)
                                .font(.callout)
                                .foregroundStyle(AthenaTheme.gold)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(copy(item.titleKey))
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(copy(item.subtitleKey))
                                    .font(.caption2)
                                    .foregroundStyle(AthenaTheme.muted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.up.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AthenaTheme.muted)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AthenaTheme.canvas.opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(AthenaTheme.border.opacity(0.85), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .athenaCard()
    }
}
