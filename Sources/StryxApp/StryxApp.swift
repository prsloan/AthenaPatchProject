// StryxApp -- Native macOS SwiftUI desktop app entrypoint.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import StryxCore
import SwiftUI

@main
struct StryxDesktopApp: App {
    @StateObject private var viewModel = StryxAppViewModel()

    init() {
        // Ensure `swift run StryxApp` activates cleanly as a foreground macOS app window.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup(StryxIdentity.appName) {
            RootContentView(viewModel: viewModel)
                .frame(minWidth: 960, minHeight: 640)
                .preferredColorScheme(.dark)
                .task {
                    await viewModel.bootstrap()
                }
        }
        .windowStyle(.titleBar)
    }
}

private struct RootContentView: View {
    @ObservedObject var viewModel: StryxAppViewModel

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
        }
        .background(StryxTheme.canvas)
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
            .background(StryxTheme.crimson.opacity(0.88))
        } else if let msg = viewModel.statusBanner {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(StryxTheme.emerald)
                Text(msg)
                    .font(.caption.weight(.medium))
                Spacer()
                Button("Dismiss") { viewModel.statusBanner = nil }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(StryxTheme.muted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .foregroundStyle(.white)
            .background(StryxTheme.surfaceElevated)
        }
    }

    private var emptyDetailState: some View {
        VStack(spacing: 12) {
            Image(systemName: "bird.fill")
                .font(.system(size: 44))
                .foregroundStyle(StryxTheme.gold.opacity(0.85))
            Text(StryxIdentity.appName)
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text(StryxIdentity.tagline)
                .font(.callout)
                .foregroundStyle(StryxTheme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(StryxTheme.canvas)
    }
}
