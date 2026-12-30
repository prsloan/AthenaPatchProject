// AthenaPatchClient -- Live editor for a game's `.env` runtime profile: quick toggles plus raw key/value editing.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct ProfileEditorCard: View {
    @Environment(\.copy) private var copy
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
                    Text(copy(Copy.gamedetail.profile.title))
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(copy(Copy.gamedetail.profile.description))
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
                if entry.hasCustomProfileOverrides {
                    Button {
                        editingEnvKey = nil
                        Task { await viewModel.resetProfileToDefaults(for: entry) }
                    } label: {
                        Label(copy(Copy.gamedetail.profile.resetDefaults), systemImage: "arrow.counterclockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(AthenaTheme.gold)
                    .disabled(viewModel.isBusy)
                    .help(copy(Copy.gamedetail.profile.resetDefaultsHelp))
                }
                if appId > 0 {
                    let url = viewModel.profileURL(for: appId)
                    Button {
                        let hw = viewModel.hardware
                        let header = copy(Copy.gamedetail.profile.copyEnvHeader(
                            title: entry.manifest.title,
                            appId: String(appId),
                            chip: hw.chipBrand,
                            macOS: "\(hw.macOSMajor).\(hw.macOSMinor)",
                            memoryGB: String(hw.memoryGB)
                        ))
                        let envText = entry.activeProfile?.serializeEnv(headerComment: header) ?? ""
                        viewModel.copyToClipboard(envText, label: copy(Copy.gamedetail.profile.copyEnvClipboardLabel))
                    } label: {
                        Label(copy(Copy.gamedetail.profile.copyEnv), systemImage: "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(entry.activeProfile == nil)
                    .help(copy(Copy.gamedetail.profile.copyEnvHelp))

                    Button {
                        Finder.reveal(url)
                    } label: {
                        Label(copy(Copy.gamedetail.profile.revealEnv), systemImage: "doc.text")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(entry.activeProfile == nil)
                }
            }

            if appId > 0 {
                HStack(spacing: 16) {
                    quickBoolToggle(
                        title: copy(Copy.gamedetail.profile.toggleMetalHUD),
                        key: "MTL_HUD_ENABLED",
                        appId: appId,
                        isOn: activeValues["MTL_HUD_ENABLED"] == "1"
                    )
                    if entry.manifest.graphicsBackend.localizedCaseInsensitiveContains("D3DMetal") {
                        quickBoolToggle(
                            title: copy(Copy.gamedetail.profile.toggleDisableDXR),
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

                if let warning = inactiveRuntimeHookWarning(hasProfileValues: !activeValues.isEmpty) {
                    WarningBanner(text: warning)
                }
            }

            Divider().overlay(AthenaTheme.border)

            DisclosureGroup(
                copy(showEnvVariables
                    ? Copy.gamedetail.profile.hideEnvVars(count: String(sortedKeys.count))
                    : Copy.gamedetail.profile.editEnvVars(count: String(sortedKeys.count))
                ),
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
                                        TextField(copy(Copy.gamedetail.profile.valuePlaceholder), text: $editingEnvValue)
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
                                            Label(copy(Copy.gamedetail.profile.saveKey(key: key)), systemImage: "checkmark.circle.fill")
                                                .labelStyle(.iconOnly)
                                                .foregroundStyle(AthenaTheme.emerald)
                                        }
                                        .buttonStyle(.plain)
                                        .help(copy(Copy.gamedetail.profile.saveKey(key: key)))

                                        Button {
                                            editingEnvKey = nil
                                        } label: {
                                            Label(copy(Copy.gamedetail.profile.cancelEditKey(key: key)), systemImage: "xmark.circle")
                                                .labelStyle(.iconOnly)
                                                .foregroundStyle(AthenaTheme.muted)
                                        }
                                        .buttonStyle(.plain)
                                        .help(copy(Copy.gamedetail.profile.cancelEditKey(key: key)))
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
                                            Label(copy(Copy.gamedetail.profile.editKey(key: key)), systemImage: "pencil")
                                                .labelStyle(.iconOnly)
                                                .font(.caption)
                                                .foregroundStyle(AthenaTheme.muted)
                                        }
                                        .buttonStyle(.plain)
                                        .help(copy(Copy.gamedetail.profile.editKey(key: key)))

                                        Button {
                                            Task { await viewModel.setProfileValue(nil, forKey: key, appId: appId) }
                                        } label: {
                                            Label(copy(Copy.gamedetail.profile.removeKey(key: key)), systemImage: "xmark.circle.fill")
                                                .labelStyle(.iconOnly)
                                                .foregroundStyle(AthenaTheme.muted)
                                        }
                                        .buttonStyle(.plain)
                                        .help(copy(Copy.gamedetail.profile.removeKey(key: key)))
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
                            TextField(copy(Copy.gamedetail.profile.keyPlaceholder), text: $newEnvKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                                .frame(maxWidth: 220)
                            TextField(copy(Copy.gamedetail.profile.valuePlaceholder), text: $newEnvValue)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                            Button(copy(Copy.gamedetail.profile.setButton)) {
                                let k = newEnvKey.trimmingCharacters(in: .whitespaces)
                                let v = newEnvValue
                                guard GameProfile.isValidEnvKey(k) else {
                                    viewModel.lastError = copy(Copy.gamedetail.profile.invalidKeyError(key: k))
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
            return copy(Copy.gamedetail.profile.emptyNoVarsRequired(title: entry.manifest.title))
        }
        if entry.fixStatus == .installed {
            return copy(Copy.gamedetail.profile.emptyNoneSet)
        }
        return copy(Copy.gamedetail.profile.emptyNotPatched)
    }

    /// Says that `.env` settings will not reach the game, once Steam's config shows its Launch
    /// Options do not load the runtime hook. `nil` while that is unknown or nothing depends on it.
    private func inactiveRuntimeHookWarning(hasProfileValues: Bool) -> String? {
        guard viewModel.detailSnapshot(for: entry).launchOptionsReport?.activatesRuntimeHook == false else {
            return nil
        }
        let minimalLine = viewModel.minimalLaunchOptions(for: entry)
        guard hasProfileValues || minimalLine != nil else { return nil }

        let token = viewModel.runtimeHookActivationToken
        let remedy = minimalLine?.contains(token) == true
            ? copy(Copy.gamedetail.profile.inactiveHookRemedyBelow)
            : copy(Copy.gamedetail.profile.inactiveHookRemedyManual(
                token: token,
                placeholder: SteamConfigManager.launchCommandPlaceholder
            ))
        return copy(Copy.gamedetail.profile.inactiveHookWarning(remedy: remedy))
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
