// AthenaPatchClient -- Native macOS SwiftUI desktop app entrypoint with seamless midnight chrome.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import SwiftUI

@main
struct AthenaPatchClientApp: App {
    @State private var viewModel: AthenaClientViewModel
    #if DEBUG
    @State private var devSession: DevScenarioSession?
    @State private var sceneIdentity = UUID()
    #endif

    init() {
        #if DEBUG
        if let initialScenario = DevScenario.fromProcessLaunch(),
           let session = try? DevScenarioBuilder.createSession(for: initialScenario) {
            _devSession = State(initialValue: session)
            _viewModel = State(initialValue: AthenaClientViewModel(
                services: session.services,
                startupIssue: session.startupIssue,
                skipAutomaticRemoteUpdateCheck: true
            ))
        } else {
            _devSession = State(initialValue: nil)
            _viewModel = State(initialValue: AthenaClientViewModel())
        }
        #else
        _viewModel = State(initialValue: AthenaClientViewModel())
        #endif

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
            #if DEBUG
            RootContentView(
                viewModel: viewModel,
                activeScenario: devSession?.scenario,
                onSelectScenario: { selectDevScenario($0) }
            )
            .id(sceneIdentity)
            .environment(\.copy, CopyReader(catalog: viewModel.services.copyCatalog))
            .frame(minWidth: 960, minHeight: 640)
            .preferredColorScheme(.dark)
            .toolbarBackground(AthenaTheme.canvas, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
            .task(id: sceneIdentity) {
                await viewModel.bootstrap()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                devSession?.cleanup()
            }
            #else
            RootContentView(viewModel: viewModel)
                .environment(\.copy, CopyReader(catalog: viewModel.services.copyCatalog))
                .frame(minWidth: 960, minHeight: 640)
                .preferredColorScheme(.dark)
                .toolbarBackground(AthenaTheme.canvas, for: .windowToolbar)
                .toolbarBackground(.visible, for: .windowToolbar)
                .task {
                    await viewModel.bootstrap()
                }
            #endif
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task { await viewModel.checkForRemoteUpdates(presentDialog: true) }
                }
                .disabled(viewModel.isBusy)
            }
            CommandGroup(after: .sidebar) {
                Button("Rescan Library") {
                    Task { await viewModel.rescanLibrary() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(viewModel.isBusy)
            }
            #if DEBUG
            CommandMenu("Dev Scenarios") {
                Button {
                    selectDevScenario(nil)
                } label: {
                    if devSession == nil {
                        Label("Live System (Real Mac)", systemImage: "checkmark")
                    } else {
                        Text("Live System (Real Mac)")
                    }
                }
                Divider()
                ForEach(DevScenario.allCases) { scenario in
                    Button {
                        selectDevScenario(scenario)
                    } label: {
                        if devSession?.scenario == scenario {
                            Label(scenario.title, systemImage: "checkmark")
                        } else {
                            Text(scenario.title)
                        }
                    }
                }
            }
            #endif
        }
    }

    #if DEBUG
    private func selectDevScenario(_ scenario: DevScenario?) {
        devSession?.cleanup()
        if let scenario {
            do {
                let session = try DevScenarioBuilder.createSession(for: scenario)
                devSession = session
                viewModel = AthenaClientViewModel(
                    services: session.services,
                    startupIssue: session.startupIssue,
                    skipAutomaticRemoteUpdateCheck: true
                )
            } catch {
                devSession = nil
                let fallback = AthenaClientViewModel()
                fallback.lastError = "Failed to build dev scenario '\(scenario.rawValue)': \(error.localizedDescription)"
                viewModel = fallback
            }
        } else {
            devSession = nil
            viewModel = AthenaClientViewModel()
        }
        sceneIdentity = UUID()
    }
    #endif
}

private struct RootContentView: View {
    @Bindable var viewModel: AthenaClientViewModel
    #if DEBUG
    var activeScenario: DevScenario? = nil
    var onSelectScenario: ((DevScenario?) -> Void)? = nil
    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if DEBUG
            if let scenario = activeScenario {
                devScenarioBannerBar(scenario: scenario)
            }
            #endif
            appUpdateBannerBar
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await viewModel.handleAppBecameActive() }
        }
        .alert(
            updateDialogTitle,
            isPresented: Binding(
                get: { viewModel.updateCheckDialog != nil },
                set: { if !$0 { viewModel.updateCheckDialog = nil } }
            )
        ) {
            updateDialogActions
        } message: {
            Text(updateDialogMessage)
        }
    }

    #if DEBUG
    private func devScenarioBannerBar(scenario: DevScenario) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "flask.fill")
                .foregroundStyle(AthenaTheme.gold)
            Text("Dev Scenario:")
                .font(.caption.weight(.bold))
                .foregroundStyle(AthenaTheme.gold)
            Text(scenario.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
            Text("— Isolated temp sandbox (live Mac untouched)")
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
                .lineLimit(1)
            Spacer()
            if let onSelectScenario {
                Menu("Switch Scenario") {
                    ForEach(DevScenario.allCases) { item in
                        Button(item.title) {
                            onSelectScenario(item)
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .font(.caption.weight(.semibold))
                .fixedSize()

                Button("Exit to Live") {
                    onSelectScenario(nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(AthenaTheme.violet.opacity(0.28))
    }
    #endif

    @ViewBuilder
    private var appUpdateBannerBar: some View {
        if let install = viewModel.installationReport,
           install.needsRelaunchForDiskUpdate,
           let diskVersion = install.diskVersionAtRunningBundle {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .foregroundStyle(AthenaTheme.gold)
                Text("\(AthenaIdentity.clientName) v\(diskVersion) is installed on disk (you are running v\(install.runningVersion)). Relaunch to finish updating.")
                    .font(.caption.weight(.medium))
                Spacer()
                Button("Relaunch Now") {
                    Task { await viewModel.relaunchForDiskUpdate() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .foregroundStyle(.white)
            .background(AthenaTheme.gold.opacity(0.18))
        } else if let appUpdate = viewModel.activeAppUpdate,
                  viewModel.dismissedAppUpdateTag != appUpdate.releaseTag {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(AthenaTheme.gold)
                Text("\(AthenaIdentity.clientName) v\(appUpdate.latestVersion) is available (you have v\(appUpdate.currentVersion)).")
                    .font(.caption.weight(.medium))
                Spacer()
                if let url = URL(string: appUpdate.releaseURL) {
                    Button("Release Notes") {
                        viewModel.openURL(url)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("Update & Relaunch") {
                    Task { await viewModel.installAppUpdate(appUpdate) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
                Button("Dismiss") {
                    viewModel.dismissedAppUpdateTag = appUpdate.releaseTag
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .foregroundStyle(.white)
            .background(AthenaTheme.gold.opacity(0.16))
        }
    }

    private var updateDialogTitle: String {
        switch viewModel.updateCheckDialog {
        case .upToDate:
            return "You're Up to Date"
        case .appUpdateAvailable(let update):
            return "Update Available (v\(update.latestVersion))"
        case .relaunchRequired(_, let diskVersion):
            return "Relaunch for v\(diskVersion)"
        case .failed:
            return "Update Check Failed"
        case nil:
            return ""
        }
    }

    private var updateDialogMessage: String {
        switch viewModel.updateCheckDialog {
        case .upToDate(let version, let tag):
            return "\(AthenaIdentity.clientName) v\(version) is currently the newest version available (\(tag))."
        case .appUpdateAvailable(let update):
            return "\(AthenaIdentity.clientName) v\(update.latestVersion) is available — you are currently running v\(update.currentVersion). Existing patched games will stay untouched until you choose to update them."
        case .relaunchRequired(let running, let disk):
            return "\(AthenaIdentity.clientName) v\(disk) is already installed on disk, while this window is still running v\(running). Relaunch to switch to v\(disk)."
        case .failed(let message):
            return message
        case nil:
            return ""
        }
    }

    @ViewBuilder
    private var updateDialogActions: some View {
        switch viewModel.updateCheckDialog {
        case .appUpdateAvailable(let update):
            Button("Update & Relaunch") {
                viewModel.updateCheckDialog = nil
                Task { await viewModel.installAppUpdate(update) }
            }
            if let url = URL(string: update.releaseURL) {
                Button("Release Notes") {
                    viewModel.updateCheckDialog = nil
                    viewModel.openURL(url)
                }
            }
            Button("Later", role: .cancel) {
                viewModel.updateCheckDialog = nil
            }
        case .relaunchRequired:
            Button("Relaunch Now") {
                viewModel.updateCheckDialog = nil
                Task { await viewModel.relaunchForDiskUpdate() }
            }
            Button("Later", role: .cancel) {
                viewModel.updateCheckDialog = nil
            }
        case .upToDate, .failed, nil:
            Button("OK", role: .cancel) {
                viewModel.updateCheckDialog = nil
            }
        }
    }

    @ViewBuilder
    private var bannerBar: some View {
        if let err = viewModel.lastError ?? viewModel.copyCatalogIssue {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.octagon.fill")
                Text(err)
                    .font(.caption.weight(.medium))
                Spacer()
                Button("Dismiss") {
                    if viewModel.lastError != nil {
                        viewModel.lastError = nil
                    } else {
                        viewModel.copyCatalogIssue = nil
                    }
                }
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
