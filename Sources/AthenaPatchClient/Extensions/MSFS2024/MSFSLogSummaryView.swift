// AthenaPatchClient -- Frame-rate and memory summary of the MSFS 2024 Wine log.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSLogSummaryView: View {
    let summary: MSFSLogSummary
    @Environment(\.copy) private var copy

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(copy(Copy.msfs2024.runnerDiagnostics.logSummary.title), systemImage: "chart.xyaxis.line")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthenaTheme.gold)
                Spacer()
                Text(URL(fileURLWithPath: summary.sourcePath).lastPathComponent)
                    .font(.caption2.monospaced())
                    .foregroundStyle(AthenaTheme.muted)
            }

            Text(summary.headline)
                .font(.callout.weight(.medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            if let profileLine = summary.athenaProfileLine {
                Text(profileLine)
                    .font(.caption2.monospaced())
                    .foregroundStyle(AthenaTheme.emerald)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AthenaTheme.surfaceElevated)
        )
    }
}
