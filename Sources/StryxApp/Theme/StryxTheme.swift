// StryxApp -- Midnight / Indigo / Athena Gold design tokens and reusable UI components.
// SPDX-License-Identifier: GPL-3.0-or-later

import StryxCore
import SwiftUI

enum StryxTheme {
    // Deep midnight obsidian & nocturnal indigo palette inspired by Stryx's owl crest.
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

struct StryxCardModifier: ViewModifier {
    var elevated: Bool = false

    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(elevated ? StryxTheme.surfaceElevated : StryxTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(StryxTheme.border, lineWidth: 1)
            )
    }
}

extension View {
    func stryxCard(elevated: Bool = false) -> some View {
        modifier(StryxCardModifier(elevated: elevated))
    }
}

struct StatusBadge: View {
    let status: FixStatus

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
        case .installed: return "Patched"
        case .partiallyInstalled: return "Partial"
        case .notInstalled: return "Unpatched"
        case .unowned: return "Not Owned"
        case .error: return "Error"
        }
    }

    private var tint: Color {
        switch status {
        case .installed: return StryxTheme.emerald
        case .partiallyInstalled: return StryxTheme.amber
        case .notInstalled: return StryxTheme.gold
        case .unowned: return StryxTheme.violet
        case .error: return StryxTheme.crimson
        }
    }
}

struct SupportTierBadge: View {
    let tier: SupportTier

    var body: some View {
        Text(tier.rawValue.capitalized)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(Capsule().strokeBorder(tint.opacity(0.55), lineWidth: 1))
    }

    private var tint: Color {
        switch tier {
        case .verified: return StryxTheme.emerald
        case .playable: return StryxTheme.gold
        case .testing: return StryxTheme.violet
        case .experimental: return StryxTheme.amber
        }
    }
}
