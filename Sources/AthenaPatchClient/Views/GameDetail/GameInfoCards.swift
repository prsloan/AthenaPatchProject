// AthenaPatchClient -- Read-mostly cards of the game detail screen: store links, launch options, tips, and credits.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

/// Shown instead of the patch controls when the game is not installed.
struct UnownedDiscoveryCard: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: AthenaClientViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "bag.fill")
                    .foregroundStyle(AthenaTheme.gold)
                Text("Not installed in your Steam library")
                    .font(.headline)
                    .foregroundStyle(.white)
            }
            Text("Athena Patch already has a verified profile and \(entry.recommendedProfile.profile.values.count) tuned settings ready for your \(viewModel.hardware.chipBrand). Once installed via Steam, Athena Patch will detect it automatically.")
                .font(.callout)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 10) {
                if let clientURL = entry.manifest.steamClientStoreURL {
                    Button {
                        viewModel.openURL(clientURL)
                    } label: {
                        Label("Open in Steam Store", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                }
                if let webURL = entry.manifest.steamWebStoreURL {
                    Button {
                        viewModel.openURL(webURL)
                    } label: {
                        Label("View on Web", systemImage: "safari")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .athenaCard(elevated: true)
    }
}

/// The one line to paste into Steam Launch Options, when the game needs any.
struct MinimalLaunchOptionsCard: View {
    let entry: LibraryEntry
    let launchLine: String
    @ObservedObject var viewModel: AthenaClientViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Minimal Steam Launch Options (One-Time)")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    viewModel.copyToClipboard(launchLine, label: "Steam Launch Options")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }
            Text("Only pre-Wine runner/overlay tokens stay in Steam; all GPU, D3DMetal, HUD, and proxy variables live in your Athena Patch .env profile.")
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
            Text(launchLine)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.canvas)
                )
        }
        .athenaCard()
    }
}

/// In-game settings and performance tips from the manifest.
struct GameTipsCard: View {
    let entry: LibraryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Recommended In-Game & Performance Tips", systemImage: "lightbulb.fill")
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

/// Hardware the fix was validated on, and upstream credits.
struct HardwareAndCreditsCard: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: AthenaClientViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !entry.manifest.testedHardware.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Validated Hardware")
                        .font(.headline)
                        .foregroundStyle(.white)
                    ForEach(entry.manifest.testedHardware, id: \.self) { hw in
                        Text("• \(hw)")
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                }
            }

            if !entry.manifest.credits.isEmpty {
                Divider().overlay(AthenaTheme.border)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Upstream Credits")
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
