// AthenaPatchClient -- Midnight / Indigo / Athena Gold design tokens and reusable UI components.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

enum AthenaTheme {
    // Deep midnight obsidian & nocturnal indigo palette inspired by Athena Patch Interface's owl crest.
    static let canvas = Color(red: 0.06, green: 0.07, blue: 0.12)
    static let surface = Color(red: 0.10, green: 0.11, blue: 0.19)
    static let surfaceElevated = Color(red: 0.14, green: 0.15, blue: 0.25)
    static let border = Color(red: 0.26, green: 0.27, blue: 0.44).opacity(0.45)

    // Accents: Athena gold + nocturnal violet + status tones.
    static let gold = Color(red: 0.94, green: 0.76, blue: 0.34)
    static let violet = Color(red: 0.57, green: 0.44, blue: 0.95)
    static let emerald = Color(red: 0.22, green: 0.80, blue: 0.56)
    static let amber = Color(red: 0.96, green: 0.65, blue: 0.24)
    static let crimson = Color(red: 0.92, green: 0.34, blue: 0.40)
    static let muted = Color(red: 0.65, green: 0.68, blue: 0.82)

    static let heroGradient = LinearGradient(
        colors: [
            Color(red: 0.15, green: 0.14, blue: 0.30),
            Color(red: 0.09, green: 0.10, blue: 0.18),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct AthenaCardModifier: ViewModifier {
    var elevated: Bool = false

    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(elevated ? AthenaTheme.surfaceElevated : AthenaTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(AthenaTheme.border, lineWidth: 1)
            )
    }
}

extension View {
    func athenaCard(elevated: Bool = false) -> some View {
        modifier(AthenaCardModifier(elevated: elevated))
    }
}

struct StatusBadge: View {
    @Environment(\.copy) private var copy
    let status: FixStatus
    var needsSetup: Bool = false
    var hasUpdate: Bool = false
    var isLocalDevBuild: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(tint)
        .background(Capsule().fill(tint.opacity(0.16)))
    }

    private var label: String {
        switch status {
        case .installed:
            if needsSetup { return copy(Copy.common.status.needsSetup) }
            if hasUpdate { return copy(isLocalDevBuild ? Copy.common.status.devBuild : Copy.common.status.update) }
            return copy(Copy.common.status.patched)
        case .partiallyInstalled: return copy(Copy.common.status.partial)
        case .notInstalled: return copy(Copy.common.status.unpatched)
        case .unowned: return copy(Copy.common.status.notOwned)
        case .error: return copy(Copy.common.label.error)
        }
    }

    private var tint: Color {
        switch status {
        case .installed:
            if needsSetup { return AthenaTheme.amber }
            if hasUpdate { return isLocalDevBuild ? AthenaTheme.gold : AthenaTheme.amber }
            return AthenaTheme.emerald
        case .partiallyInstalled: return AthenaTheme.amber
        case .notInstalled: return AthenaTheme.gold
        case .unowned: return AthenaTheme.violet
        case .error: return AthenaTheme.crimson
        }
    }
}

/// Marks a Steam setting that already matches what the game needs.
struct ConfiguredBadge: View {
    @Environment(\.copy) private var copy

    var body: some View {
        Text(copy(Copy.common.label.configured))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(AthenaTheme.emerald)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(AthenaTheme.emerald.opacity(0.16)))
    }
}

/// The primary action on a card that can write a Steam setting for the user.
struct ConfigureInSteamButton: View {
    @Environment(\.copy) private var copy
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(copy(Copy.common.action.configureInSteam), systemImage: "wand.and.stars")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.borderedProminent)
        .tint(AthenaTheme.gold)
        .foregroundStyle(.black)
        .disabled(isDisabled)
    }
}

/// An inline amber notice inside a card, for something the user should act on before continuing.
struct WarningBanner: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(AthenaTheme.amber)
            Text(text)
                .font(.caption)
                .foregroundStyle(AthenaTheme.amber)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.amber.opacity(0.12))
        )
    }
}

struct SupportTierBadge: View {
    @Environment(\.copy) private var copy
    let tier: SupportTier

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(Capsule().strokeBorder(tint.opacity(0.55), lineWidth: 1))
    }

    private var label: String {
        switch tier {
        case .verified: return copy(Copy.common.supportTier.verified)
        case .playable: return copy(Copy.common.supportTier.playable)
        case .testing: return copy(Copy.common.supportTier.testing)
        case .experimental: return copy(Copy.common.supportTier.experimental)
        }
    }

    private var tint: Color {
        switch tier {
        case .verified: return AthenaTheme.emerald
        case .playable: return AthenaTheme.gold
        case .testing: return AthenaTheme.violet
        case .experimental: return AthenaTheme.amber
        }
    }
}
