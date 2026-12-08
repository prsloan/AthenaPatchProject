// AthenaPatchClient -- Unified per-game detail view: state-driven Apply/Up-to-Date CTA,
// per-game payload readiness, dynamic contextual Crash Diagnostics widget, Live .env Profile editor, and Discovery links.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import SwiftUI
import UniformTypeIdentifiers

struct GameDetailView: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: AthenaClientViewModel

    @State private var newEnvKey: String = ""
    @State private var newEnvValue: String = ""
    @State private var editingEnvKey: String?
    @State private var editingEnvValue: String = ""
    @State private var showingCrashImporter = false
    @State private var showAllPayloads = false
    @State private var showEnvVariables = false

    private var activeExtension: (any GameDetailExtension)? {
        viewModel.detailExtensions.extensionFor(manifest: entry.manifest)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                if entry.isOwnedAndInstalled {
                    if entry.manifest.recommendedCompatTool != nil {
                        compatToolCard
                    }
                    if let legacy = viewModel.launchOptionsInspection(for: entry), legacy.needsMigration {
                        legacyLaunchMigrationCard(inspection: legacy)
                    }
                    if !entry.manifest.payloads.isEmpty {
                        payloadReadinessCard
                    }
                    if let ext = activeExtension, let sections = ext.detailSections(for: entry) {
                        sections
                    }
                    profileEditorCard
                    if AthenaClientViewModel.minimalSteamLaunchOptions(for: entry.manifest, useAthenaHook: isAthenaHookActive) != "%command%" {
                        minimalLaunchOptionsCard
                    }
                    if let crashEngine = entry.manifest.crashEngine,
                       viewModel.engine.diagnostics.diagnoser(forEngine: crashEngine) != nil {
                        contextualCrashWidget(engineName: crashEngine)
                    }
                } else {
                    unownedDiscoveryCard
                }

                if !entry.manifest.tips.isEmpty {
                    tipsCard
                }

                if !entry.manifest.testedHardware.isEmpty || !entry.manifest.credits.isEmpty {
                    hardwareAndCreditsCard
                }
            }
            .padding(24)
        }
        .background(AthenaTheme.canvas)
        .fileImporter(
            isPresented: $showingCrashImporter,
            allowedContentTypes: [.xml, .plainText, .log],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.inspectCrashFile(at: url, for: entry)
            }
        }
    }

    // MARK: - Hero & Honest State-Driven CTA

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(entry.manifest.title)
                            .font(.title.bold())
                            .foregroundStyle(.white)
                        SupportTierBadge(tier: entry.manifest.supportTier)
                        StatusBadge(status: entry.fixStatus)
                    }
                    HStack(spacing: 12) {
                        Label(entry.manifest.graphicsBackend, systemImage: "cube.transparent")
                        if let appId = entry.manifest.steamAppId {
                            Label("Steam AppID \(String(appId))", systemImage: "gamecontroller")
                        }
                        Label(entry.manifest.strategy.rawValue, systemImage: "wrench.and.screwdriver")
                    }
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
            }

            Text(entry.manifest.summary)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)

            if !entry.recommendedProfile.appliedRuleIds.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "wand.and.stars")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.gold)
                    Text("Matched rules for your \(viewModel.engine.hardware.chipBrand):")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AthenaTheme.muted)
                    ForEach(entry.recommendedProfile.appliedRuleIds, id: \.self) { ruleId in
                        Text(ruleId)
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .foregroundStyle(AthenaTheme.gold)
                            .background(Capsule().fill(AthenaTheme.gold.opacity(0.15)))
                    }
                }
            }

            if entry.isOwnedAndInstalled {
                actionBar
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AthenaTheme.heroGradient)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(AthenaTheme.gold.opacity(0.35), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var actionBar: some View {
        HStack(spacing: 10) {
            switch entry.patchState {
            case .notPatched:
                Button {
                    Task { await viewModel.applyRecommended(for: entry) }
                } label: {
                    Label("Apply Latest Patch", systemImage: "sparkles")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.violet)
                .disabled(viewModel.isBusy)

            case .upToDate:
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(AthenaTheme.emerald)
                    Text("Up to Date")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(AthenaTheme.emerald)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.emerald.opacity(0.15))
                )

            case .profileDrifted(let changedKeys):
                Button {
                    Task { await viewModel.applyRecommended(for: entry, resetProfileToDefaults: true) }
                } label: {
                    Label("Sync Standard Profile (\(changedKeys.count))", systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
                .help("Differs from standard defaults on: \(changedKeys.joined(separator: ", "))")

            case .updateAvailable(let reason):
                Button {
                    Task { await viewModel.applyRecommended(for: entry) }
                } label: {
                    Label("Update Available", systemImage: "arrow.down.circle.fill")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.amber)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
                .help(reason)

            case .error(let msg):
                Button {
                    Task { await viewModel.applyRecommended(for: entry) }
                } label: {
                    Label("Repair Fix", systemImage: "wrench.and.screwdriver.fill")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.crimson)
                .disabled(viewModel.isBusy)
                .help(msg)

            case .unowned:
                EmptyView()
            }

            if entry.fixStatus != .notInstalled {
                Button(role: .destructive) {
                    Task { await viewModel.restore(for: entry, deleteProfile: true) }
                } label: {
                    Label("Restore Stock", systemImage: "arrow.uturn.backward")
                        .font(.callout)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy)
            }

            Spacer()

            if let dir = entry.installation?.installDirectory {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                } label: {
                    Label("Reveal Folder", systemImage: "folder")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    // MARK: - Steam Compatibility Tool Auto-Configuration

    private var isAthenaHookActive: Bool {
        if case .upToDate = viewModel.hookStatus { return true }
        return false
    }

    @ViewBuilder
    private var compatToolCard: some View {
        let status = viewModel.compatToolStatus(for: entry)
        switch status {
        case .notApplicable:
            EmptyView()

        case .configured(let activeTool, let isInherited, let label):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AthenaTheme.emerald)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compatibility Tool: \(label)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Steam is configured to \(activeTool)\(isInherited ? " (inherited global default)" : "").")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
                Text("Configured")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AthenaTheme.emerald)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(AthenaTheme.emerald.opacity(0.16)))
            }
            .athenaCard()

        case .mismatch(let activeTool, let isInherited, let targetTool, let label, let reason):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AthenaTheme.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recommended Compatibility Tool: \(label)")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Currently: \(activeTool ?? "none")\(isInherited ? " (global default)" : "") → Recommended: \(targetTool)")
                            .font(.caption.monospaced())
                            .foregroundStyle(AthenaTheme.amber)
                    }
                    Spacer()
                    Button {
                        Task { await viewModel.applyRecommendedCompatTool(for: entry) }
                    } label: {
                        Label("Configure in Steam", systemImage: "wand.and.stars")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy)
                }
                Text("\(reason) (Quit Steam first so Steam doesn't overwrite config.vdf on exit.)")
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
            .athenaCard()

        case .toolMissing(let pattern, let label, let reason):
            HStack(spacing: 10) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(AthenaTheme.crimson)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Missing Compatibility Tool: \(label)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Expected \(pattern) in Steam compatibilitytools.d. \(reason)")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
            }
            .athenaCard()
        }
    }

    // MARK: - Legacy Steam Launch Options Migration

    private func legacyLaunchMigrationCard(inspection: LaunchOptionsInspection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Legacy Steam Launch Options Detected", systemImage: "arrow.right.doc.on.clipboard")
                    .font(.headline)
                    .foregroundStyle(AthenaTheme.gold)
                Spacer()
                Button {
                    Task { await viewModel.migrateLegacyLaunchOptions(for: entry) }
                } label: {
                    Label("Migrate to Athena .env", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
            }
            Text("Found \(inspection.migratableEnv.count) in-process variable(s) in Steam Launch Options (\(inspection.migratableEnv.keys.sorted().joined(separator: ", "))). Migrating moves them into your Athena .env profile and trims Steam Launch Options (quit Steam first).")
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
        }
        .athenaCard(elevated: true)
    }

    // MARK: - Per-Game Payload Readiness (scoped strictly to this game)

    private var payloadReadinessCard: some View {
        let items = viewModel.payloadReadiness(for: entry)
        let hasMissingSource = items.contains { $0.deploymentState == .sourceMissing }
        let deployedCount = items.filter {
            if case .deployed = $0.deploymentState { return true }
            return false
        }.count
        let uniqueSources = Set(items.map(\.payload.source)).count

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Game Patch Payloads", systemImage: "shippingbox.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                if items.count > 4 {
                    Text("\(deployedCount)/\(items.count) deployed (\(uniqueSources) unique binaries)")
                        .font(.caption.monospaced())
                        .foregroundStyle(deployedCount == items.count ? AthenaTheme.emerald : AthenaTheme.muted)
                }
                Spacer()
                if hasMissingSource {
                    Button {
                        Task { await viewModel.fetchPayloads(for: entry) }
                    } label: {
                        Label("Download Verified Payload", systemImage: "arrow.down.circle")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy)
                }
            }
            if items.count > 4 {
                DisclosureGroup(
                    showAllPayloads ? "Hide \(items.count) payload targets" : "Inspect all \(items.count) payload targets",
                    isExpanded: $showAllPayloads
                ) {
                    VStack(spacing: 6) {
                        ForEach(items) { item in
                            payloadRow(for: item)
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(AthenaTheme.muted)
            } else {
                ForEach(items) { item in
                    payloadRow(for: item)
                }
            }
        }
        .athenaCard()
    }

    private func payloadRow(for item: PayloadAvailability) -> some View {
        HStack(spacing: 8) {
            payloadStatusIcon(for: item.deploymentState)
            Text("\(item.payload.source) → \(item.payload.destination)")
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            payloadStatusBadge(for: item)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(AthenaTheme.canvas.opacity(0.65))
        )
    }

    @ViewBuilder
    private func payloadStatusIcon(for state: PayloadDeploymentState) -> some View {
        switch state {
        case .deployed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(AthenaTheme.emerald)
        case .notDeployed:
            Image(systemName: "circle.dashed")
                .foregroundStyle(AthenaTheme.muted)
        case .outdated(_, _, let hasBackup):
            Image(systemName: hasBackup ? "arrow.down.circle.fill" : "doc.badge.gearshape")
                .foregroundStyle(AthenaTheme.amber)
        case .sourceMissing:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(AthenaTheme.crimson)
        }
    }

    @ViewBuilder
    private func payloadStatusBadge(for item: PayloadAvailability) -> some View {
        switch item.deploymentState {
        case .deployed(let sha256Prefix, let hasBackup):
            HStack(spacing: 6) {
                if hasBackup {
                    Text("Backup preserved")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Text("Deployed (\(sha256Prefix))")
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(AthenaTheme.emerald)
            }
        case .notDeployed:
            HStack(spacing: 6) {
                if item.isAvailable {
                    Text("Payload built")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Text("Not deployed (Stock)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AthenaTheme.gold)
            }
        case .outdated(let installedPrefix, let availablePrefix, let hasBackup):
            HStack(spacing: 6) {
                if hasBackup || !item.payload.replacesStockFile {
                    Text("Update available (\(installedPrefix) → \(availablePrefix))")
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(AthenaTheme.amber)
                } else {
                    Text("Stock / different file (\(installedPrefix))")
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(AthenaTheme.amber)
                }
            }
        case .sourceMissing:
            Text("Source not built yet")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AthenaTheme.crimson)
        }
    }

    // MARK: - Dynamic Contextual Crash Diagnostics Widget

    private func contextualCrashWidget(engineName: String) -> some View {
        let currentResult = viewModel.crashResultsByGame[entry.id]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("\(engineName) Crash & Telemetry Diagnostics", systemImage: "waveform.path.ecg")
                    .font(.headline)
                    .foregroundStyle(AthenaTheme.violet)
                Spacer()
                if entry.manifest.crashReportSubpath != nil {
                    Button("Scan Latest Crash") {
                        viewModel.scanLatestCrash(for: entry)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.violet)
                }
                if let ext = activeExtension, let actions = ext.diagnosticActions(for: entry) {
                    actions
                }
                Button("Inspect Log…") {
                    showingCrashImporter = true
                }
                .buttonStyle(.bordered)
            }

            Text("Contextual crash and telemetry analyzer loaded for \(entry.manifest.title) (\(engineName) engine).")
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)

            if let result = currentResult {
                VStack(alignment: .leading, spacing: 8) {
                    Text(result.sourcePath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(AthenaTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(result.diagnosis.headline)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    if !result.diagnosis.details.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(result.diagnosis.details.keys.sorted(), id: \.self) { key in
                                HStack {
                                    Text("\(key):")
                                        .font(.caption.monospaced().weight(.semibold))
                                        .foregroundStyle(AthenaTheme.muted)
                                    Text(result.diagnosis.details[key] ?? "")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AthenaTheme.surfaceElevated)
                )
            }

            if let ext = activeExtension, let diagView = ext.diagnosticResultView(for: entry) {
                diagView
            }
        }
        .athenaCard()
    }

    // MARK: - Unowned Discovery Card

    private var unownedDiscoveryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "bag.fill")
                    .foregroundStyle(AthenaTheme.gold)
                Text("Not installed in your Steam library")
                    .font(.headline)
                    .foregroundStyle(.white)
            }
            Text("Athena Patch already has a verified profile and \(entry.recommendedProfile.profile.values.count) tuned settings ready for your \(viewModel.engine.hardware.chipBrand). Once installed via Steam, Athena Patch will detect it automatically.")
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

    // MARK: - Live Runtime Profile Editor

    private var profileEditorCard: some View {
        let appId = entry.manifest.steamAppId ?? 0
        let activeValues = entry.activeProfile?.values ?? [:]
        let sortedKeys = activeValues.keys.sorted()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live Runtime Profile (.env)")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Loaded automatically by the Athena runtime hook before D3DMetal starts — edit anytime without restarting Steam.")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
                if entry.hasCustomProfileOverrides {
                    Button {
                        editingEnvKey = nil
                        Task { await viewModel.resetProfileToDefaults(for: entry) }
                    } label: {
                        Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(AthenaTheme.gold)
                    .disabled(viewModel.isBusy)
                    .help("Restore this game's .env profile to the standard Athena Patch defaults")
                }
                if appId > 0 {
                    let url = viewModel.engine.profileStore.profileURL(for: appId)
                    Button {
                        let hw = viewModel.engine.hardware
                        let header = "Athena Patch .env for \(entry.manifest.title) (AppID \(appId)) on \(hw.chipBrand) (macOS \(hw.macOSMajor).\(hw.macOSMinor), \(hw.memoryGB) GB)"
                        let envText = entry.activeProfile?.serializeEnv(headerComment: header) ?? ""
                        viewModel.copyToClipboard(envText, label: ".env profile")
                    } label: {
                        Label("Copy .env", systemImage: "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(entry.activeProfile == nil)
                    .help("Copy active .env settings to paste into a GitHub issue or troubleshooting report")

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Label("Reveal .env", systemImage: "doc.text")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(entry.activeProfile == nil)
                }
            }

            if appId > 0 {
                HStack(spacing: 16) {
                    quickBoolToggle(
                        title: "Metal Performance HUD",
                        key: "MTL_HUD_ENABLED",
                        appId: appId,
                        isOn: activeValues["MTL_HUD_ENABLED"] == "1"
                    )
                    if entry.manifest.graphicsBackend.localizedCaseInsensitiveContains("D3DMetal") {
                        quickBoolToggle(
                            title: "Disable Ray Tracing (DXR Off)",
                            key: "D3DM_SUPPORT_DXR",
                            appId: appId,
                            isOn: activeValues["D3DM_SUPPORT_DXR"] == "0",
                            onValue: "0",
                            offValue: nil
                        )
                    }
                    if let ext = activeExtension, let extraToggles = ext.quickToggles(for: entry) {
                        extraToggles
                    }
                }
                .padding(.vertical, 4)
            }

            Divider().overlay(AthenaTheme.border)

            DisclosureGroup(
                showEnvVariables
                    ? "Hide Environment Variables (\(sortedKeys.count))"
                    : "Edit Environment Variables (\(sortedKeys.count))",
                isExpanded: $showEnvVariables
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    if sortedKeys.isEmpty {
                        Text(emptyProfileMessage)
                            .font(.callout)
                            .foregroundStyle(AthenaTheme.muted)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(sortedKeys, id: \.self) { key in
                                HStack(spacing: 8) {
                                    Text(key)
                                        .font(.caption.monospaced().weight(.semibold))
                                        .foregroundStyle(AthenaTheme.gold)
                                        .frame(minWidth: 230, alignment: .leading)

                                    if editingEnvKey == key {
                                        TextField("value", text: $editingEnvValue)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.caption.monospaced())
                                            .onSubmit {
                                                let val = editingEnvValue
                                                editingEnvKey = nil
                                                Task { await viewModel.setProfileValue(val, forKey: key, appId: appId) }
                                            }
                                        Button {
                                            let val = editingEnvValue
                                            editingEnvKey = nil
                                            Task { await viewModel.setProfileValue(val, forKey: key, appId: appId) }
                                        } label: {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(AthenaTheme.emerald)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Save \(key)")

                                        Button {
                                            editingEnvKey = nil
                                        } label: {
                                            Image(systemName: "xmark.circle")
                                                .foregroundStyle(AthenaTheme.muted)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Cancel editing \(key)")
                                    } else {
                                        Text(activeValues[key].map { $0.isEmpty ? "\"\"" : $0 } ?? "")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.white.opacity(0.9))
                                            .textSelection(.enabled)
                                        Spacer()
                                        Button {
                                            editingEnvKey = key
                                            editingEnvValue = activeValues[key] ?? ""
                                        } label: {
                                            Image(systemName: "pencil")
                                                .font(.caption)
                                                .foregroundStyle(AthenaTheme.muted)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Edit \(key)")

                                        Button {
                                            Task { await viewModel.setProfileValue(nil, forKey: key, appId: appId) }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(AthenaTheme.muted)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Remove \(key)")
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(AthenaTheme.canvas.opacity(0.65))
                                )
                            }
                        }
                    }

                    if appId > 0 {
                        HStack(spacing: 8) {
                            TextField("ENV_KEY", text: $newEnvKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                                .frame(maxWidth: 220)
                            TextField("value", text: $newEnvValue)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                            Button("Set") {
                                let k = newEnvKey.trimmingCharacters(in: .whitespaces)
                                let v = newEnvValue
                                guard GameProfile.isValidEnvKey(k) else {
                                    viewModel.lastError = "Invalid environment variable key '\(k)'."
                                    return
                                }
                                newEnvKey = ""
                                newEnvValue = ""
                                Task { await viewModel.setProfileValue(v, forKey: k, appId: appId) }
                            }
                            .buttonStyle(.bordered)
                            .disabled(newEnvKey.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(.top, 8)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(AthenaTheme.muted)
        }
        .athenaCard()
    }

    private var emptyProfileMessage: String {
        if entry.recommendedProfile.profile.values.isEmpty {
            return "No runtime variables are required for \(entry.manifest.title). Use the options above or fields below to add optional overrides."
        }
        if entry.fixStatus == .installed {
            return "No runtime variables are currently set."
        }
        return "No active .env profile yet. Click \"Apply Latest Patch\" above to generate one for your Mac."
    }

    private func quickBoolToggle(
        title: String,
        key: String,
        appId: UInt32,
        isOn: Bool,
        onValue: String = "1",
        offValue: String? = nil
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { isOn },
            set: { enabled in
                Task {
                    await viewModel.setProfileValue(enabled ? onValue : offValue, forKey: key, appId: appId)
                }
            }
        ))
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(AthenaTheme.gold)
    }

    // MARK: - Minimal Launch Options

    private var minimalLaunchOptionsCard: some View {
        let launchLine = AthenaClientViewModel.minimalSteamLaunchOptions(for: entry.manifest, useAthenaHook: isAthenaHookActive)
        return VStack(alignment: .leading, spacing: 8) {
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

    // MARK: - Tips & Credits

    private var tipsCard: some View {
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

    private var hardwareAndCreditsCard: some View {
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
