// AthenaPatchClient -- Read-mostly cards of the game detail screen: store links, tips, and credits.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

/// Shown instead of the patch controls when the game is not installed.
struct UnownedDiscoveryCard: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let viewModel: AthenaClientViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "bag.fill")
                    .foregroundStyle(AthenaTheme.gold)
                Text(copy(Copy.gamedetail.unowned.title))
                    .font(.headline)
                    .foregroundStyle(.white)
            }
            Text(copy(Copy.gamedetail.unowned.description(
                count: String(entry.recommendedProfile.profile.values.count),
                chipBrand: viewModel.hardware.chipBrand
            )))
                .font(.callout)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 10) {
                if let clientURL = entry.manifest.steamClientStoreURL {
                    Button {
                        viewModel.openURL(clientURL)
                    } label: {
                        Label(copy(Copy.gamedetail.unowned.openSteamStore), systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                }
                if let webURL = entry.manifest.steamWebStoreURL {
                    Button {
                        viewModel.openURL(webURL)
                    } label: {
                        Label(copy(Copy.gamedetail.unowned.viewOnWeb), systemImage: "safari")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .athenaCard(elevated: true)
    }
}

/// In-game settings and performance tips from the manifest.
struct GameTipsCard: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(copy(Copy.gamedetail.tips.title), systemImage: "lightbulb.fill")
                .font(.headline)
                .foregroundStyle(AthenaTheme.gold)
            ForEach(entry.manifest.tips, id: \.self) { tip in
                HStack(alignment: .top, spacing: 8) {
                    Text("•")
                        .foregroundStyle(AthenaTheme.violet)
                    Text(tip)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
        }
        .athenaCard()
    }
}

/// Technical implementation details, hardware the fix was validated on, and upstream credits.
struct HardwareAndCreditsCard: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let viewModel: AthenaClientViewModel

    var body: some View {
        let technicalDetails = entry.manifest.technicalSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTechnical = technicalDetails.map { !$0.isEmpty } ?? false
        let hasHardware = !entry.manifest.testedHardware.isEmpty
        let hasCredits = !entry.manifest.credits.isEmpty

        VStack(alignment: .leading, spacing: 12) {
            if let details = technicalDetails, hasTechnical {
                VStack(alignment: .leading, spacing: 4) {
                    Text(copy(Copy.gamedetail.info.technicalDetails))
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if hasHardware {
                if hasTechnical {
                    Divider().overlay(AthenaTheme.border)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(copy(Copy.gamedetail.info.validatedHardware))
                        .font(.headline)
                        .foregroundStyle(.white)
                    ForEach(entry.manifest.testedHardware, id: \.self) { hw in
                        Text("• \(hw)")
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                }
            }

            if hasCredits {
                if hasTechnical || hasHardware {
                    Divider().overlay(AthenaTheme.border)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(copy(Copy.gamedetail.info.upstreamCredits))
                        .font(.headline)
                        .foregroundStyle(.white)
                    ForEach(entry.manifest.credits, id: \.name) { credit in
                        HStack(alignment: .top, spacing: 6) {
                            if let urlStr = credit.url, let url = URL(string: urlStr) {
                                Button(credit.name) {
                                    viewModel.openURL(url)
                                }
                                .buttonStyle(.link)
                                .font(.caption.weight(.semibold))
                            } else {
                                Text(credit.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                            Text("— \(credit.note)")
                                .font(.caption)
                                .foregroundStyle(AthenaTheme.muted)
                        }
                    }
                }
            }
        }
        .athenaCard()
    }
}
