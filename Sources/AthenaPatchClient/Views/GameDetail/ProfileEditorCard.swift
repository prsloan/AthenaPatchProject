// AthenaPatchClient -- Live editor for a game's `.env` runtime profile: quick toggles plus raw key/value editing.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct ProfileEditorCard: View {
    let entry: LibraryEntry
    /// The game's UI extension, which may contribute extra quick toggles.
    let detailExtension: (any GameDetailExtension)?
    let viewModel: AthenaClientViewModel

    @State private var newEnvKey: String = ""
    @State private var newEnvValue: String = ""
    @State private var editingEnvKey: String?
    @State private var editingEnvValue: String = ""
    @State private var showEnvVariables = false

    var body: some View {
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
                    let url = viewModel.profileURL(for: appId)
                    Button {
                        let hw = viewModel.hardware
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
                        Finder.reveal(url)
                    } label: {
                        Label("Reveal .env", systemImage: "doc.text")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(entry.activeProfile == nil)
                }
            }

            if appId > 0 {
                let snapshot = viewModel.detailSnapshot(for: entry)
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
                    if let ext = detailExtension, let extraToggles = ext.quickToggles(for: entry) {
                        extraToggles
                    }
                }
                .padding(.vertical, 4)

                if !snapshot.isRuntimeHookActiveInSteam && (!activeValues.isEmpty || viewModel.minimalLaunchOptions(for: entry) != nil) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(AthenaTheme.amber)
                            .font(.caption)
                            .padding(.top, 1)
                        Text("Steam Launch Options do not activate the Athena runtime hook yet — Metal HUD and .env toggles will not take effect in-game until you configure Minimal Steam Launch Options below (or add NOTPROTON_ATHENA_ENGINE=1 %command%).")
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.amber)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AthenaTheme.amber.opacity(0.12))
                    )
                }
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
                                            Label("Save \(key)", systemImage: "checkmark.circle.fill")
                                                .labelStyle(.iconOnly)
                                                .foregroundStyle(AthenaTheme.emerald)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Save \(key)")

                                        Button {
                                            editingEnvKey = nil
                                        } label: {
                                            Label("Cancel editing \(key)", systemImage: "xmark.circle")
                                                .labelStyle(.iconOnly)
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
                                            Label("Edit \(key)", systemImage: "pencil")
                                                .labelStyle(.iconOnly)
                                                .font(.caption)
                                                .foregroundStyle(AthenaTheme.muted)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Edit \(key)")

                                        Button {
                                            Task { await viewModel.setProfileValue(nil, forKey: key, appId: appId) }
                                        } label: {
                                            Label("Remove \(key)", systemImage: "xmark.circle.fill")
                                                .labelStyle(.iconOnly)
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
}
