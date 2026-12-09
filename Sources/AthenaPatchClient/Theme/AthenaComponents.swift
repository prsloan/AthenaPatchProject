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
