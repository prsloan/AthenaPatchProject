// AthenaPatchClient -- Native macOS SwiftUI desktop app entrypoint with seamless midnight chrome.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import SwiftUI

@main
struct AthenaPatchClientApp: App {
    @State private var viewModel = AthenaClientViewModel()

    init() {
        // A packaged .app gets its Dock icon, activation policy and focus from Info.plist and
        // LaunchServices. Only a bare SwiftPM executable (`swift run AthenaPatchClient`) has no
        // bundle, and would otherwise start as a background process with no Dock icon or focus.
        guard Bundle.main.bundleIdentifier == nil else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.applicationIconImage = AthenaOwlLogo.makeDockIcon(size: 512)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup(AthenaIdentity.clientName) {
            RootContentView(viewModel: viewModel)
                .frame(minWidth: 960, minHeight: 640)
                .preferredColorScheme(.dark)
                .toolbarBackground(AthenaTheme.canvas, for: .windowToolbar)
                .toolbarBackground(.visible, for: .windowToolbar)
                .task {
                    await viewModel.bootstrap()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
    }
}

private struct RootContentView: View {
    let viewModel: AthenaClientViewModel

    var body: some View {
        VStack(spacing: 0) {
            bannerBar

            NavigationSplitView {
                SidebarView(viewModel: viewModel)
                    .navigationSplitViewColumnWidth(min: 260, ideal: 290, max: 340)
            } detail: {
                switch viewModel.selection {
                case .game:
                    if let entry = viewModel.selectedEntry {
                        GameDetailView(entry: entry, viewModel: viewModel)
                    } else {
                        emptyDetailState
                    }
                case .diagnostics:
                    DiagnosticsView(viewModel: viewModel)
                case nil:
                    emptyDetailState
                }
            }
            .navigationSplitViewStyle(.balanced)
        }
        .background(AthenaTheme.canvas)
    }

    @ViewBuilder
    private var bannerBar: some View {
        if let err = viewModel.lastError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.octagon.fill")
                Text(err)
                    .font(.caption.weight(.medium))
                Spacer()
                Button("Dismiss") { viewModel.lastError = nil }
                    .buttonStyle(.plain)
                    .font(.caption.bold())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .foregroundStyle(.white)
            .background(AthenaTheme.crimson.opacity(0.88))
        } else if let warning = viewModel.warningBanner {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(AthenaTheme.amber)
                Text(warning)
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Dismiss") { viewModel.warningBanner = nil }
                    .buttonStyle(.plain)
                    .font(.caption.bold())
                    .foregroundStyle(AthenaTheme.amber)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .foregroundStyle(.white)
            .background(AthenaTheme.amber.opacity(0.22))
        } else if let msg = viewModel.statusBanner {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AthenaTheme.emerald)
                Text(msg)
                    .font(.caption.weight(.medium))
                Spacer()
                Button("Dismiss") { viewModel.statusBanner = nil }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .foregroundStyle(.white)
            .background(AthenaTheme.surfaceElevated)
        }
    }

    private var emptyDetailState: some View {
        VStack(spacing: 12) {
            AthenaOwlMarkView(size: 84, withSquircleBackdrop: true)
            Text(AthenaIdentity.clientName)
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text(AthenaIdentity.tagline)
                .font(.callout)
                .foregroundStyle(AthenaTheme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AthenaTheme.canvas)
    }
}
