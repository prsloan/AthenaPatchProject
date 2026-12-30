// AthenaPatchClient -- Small reusable views shared by more than one card.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// A compact "caption over value" tile used for at-a-glance status rows.
struct AthenaStatusPill: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
            Text(value)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.canvas.opacity(0.65))
        )
        // Read as one element ("Runner Clone, Ready") instead of two unrelated texts.
        .accessibilityElement(children: .combine)
    }
}

/// A compact gold/elevated segmented choice pill shared by backend and upscaling selectors.
struct AthenaChoicePillButton: View {
    let title: String
    let isActive: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isActive ? .black : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isActive ? AthenaTheme.gold : AthenaTheme.surfaceElevated)
                )
        }
        .buttonStyle(.plain)
        .opacity(isDisabled && !isActive ? 0.45 : 1.0)
        .disabled(isDisabled)
    }
}
