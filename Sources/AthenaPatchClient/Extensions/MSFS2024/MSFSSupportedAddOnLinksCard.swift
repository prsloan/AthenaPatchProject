// AthenaPatchClient -- Dedicated card linking to third-party flight planning, moving map,
// ATC, and traffic add-ons supported and recommended for MSFS 2024.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSSupportedAddOnLinksCard: View {
    private struct SupportedLink: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let url: URL
    }

    private static let supportedLinks: [SupportedLink] = [
        SupportedLink(
            id: "simbrief",
            title: "SimBrief",
            subtitle: "IFR Flight Planning & Downloader",
            icon: "map",
            url: URL(string: "https://dispatch.simbrief.com")!
        ),
        SupportedLink(
            id: "navigraph",
            title: "Navigraph",
            subtitle: "Charts & Mac Simlink",
            icon: "location.north.line",
            url: TelemetryBridgeManager.navigraphDownloadURL
        ),
        SupportedLink(
            id: "beyondatc",
            title: "BeyondATC",
            subtitle: "Offline AI ATC & Traffic",
            icon: "waveform",
            url: BeyondATC.websiteURL
        ),
        SupportedLink(
            id: "vatsim",
            title: "VATSIM",
            subtitle: "Live Human ATC Network",
            icon: "antenna.radiowaves.left.and.right",
            url: URL(string: "https://vatsim.net")!
        ),
        SupportedLink(
            id: "vpilot",
            title: "vPilot",
            subtitle: "VATSIM Pilot Client",
            icon: "headphones",
            url: URL(string: "https://vpilot.rosscarlson.dev")!
        ),
        SupportedLink(
            id: "fsltl",
            title: "FSLTL",
            subtitle: "Free AI Airline Liveries",
            icon: "airplane",
            url: FSLTLBaseModels.websiteURL
        ),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Supported & Recommended Add-ons", systemImage: "link.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text("Official publisher links · No affiliation")
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
            }

            Text("External flight planning, moving map, ATC, and traffic tools that work cleanly with MSFS 2024 on Apple Silicon.")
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
                                Text(item.title)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(item.subtitle)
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
