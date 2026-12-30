// AthenaPatchClient -- Modal sheet for preparing privacy-safe GitHub issue reports and revealing
// attachable crash reports and Wine logs in Finder.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct ReportIssueSheet: View {
    @Environment(\.copy) private var copy
    @Environment(\.dismiss) private var dismiss
    let viewModel: AthenaClientViewModel

    @State private var selectedGameId: String?
    @State private var includeProfile: Bool = true
    @State private var includeWineLogTail: Bool = true
    @State private var draft: IssueReportDraft?
    @State private var isBuildingDraft: Bool = true
    @State private var copiedFeedback: Bool = false

    init(viewModel: AthenaClientViewModel, initialGameId: String? = nil) {
        self.viewModel = viewModel
        _selectedGameId = State(initialValue: initialGameId)
    }

    private var installedEntries: [LibraryEntry] {
        viewModel.entries.filter(\.isOwnedAndInstalled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            Divider().overlay(AthenaTheme.border)

            scopeAndOptions

            previewSection

            attachmentsSection

            Divider().overlay(AthenaTheme.border)

            footer
        }
        .padding(20)
        .frame(width: 640, height: 610)
        .background(AthenaTheme.canvas)
        .preferredColorScheme(.dark)
        .task(id: refreshKey) {
            isBuildingDraft = true
            let built = await viewModel.buildIssueReportDraft(
                gameId: selectedGameId,
                options: IssueReportOptions(
                    includeProfile: includeProfile,
                    includeWineLogTail: includeWineLogTail
                )
            )
            guard !Task.isCancelled else { return }
            draft = built
            isBuildingDraft = false
        }
    }

    private var refreshKey: String {
        "\(selectedGameId ?? "<general>")|\(includeProfile)|\(includeWineLogTail)"
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.bubble.fill")
                .font(.title2)
                .foregroundStyle(AthenaTheme.gold)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(copy(Copy.app.reportIssue.title))
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                Text(copy(Copy.app.reportIssue.subtitle))
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private var scopeAndOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(copy(Copy.app.reportIssue.scopeLabel))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthenaTheme.muted)
                Picker(copy(Copy.app.reportIssue.scopeLabel), selection: $selectedGameId) {
                    Text(copy(Copy.app.reportIssue.scopeGeneral)).tag(String?.none)
                    ForEach(installedEntries) { entry in
                        Text(entry.manifest.title).tag(Optional(entry.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 340)
                Spacer()
            }

            if selectedGameId != nil {
                HStack(spacing: 16) {
                    Toggle(copy(Copy.app.reportIssue.includeProfile), isOn: $includeProfile)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    Toggle(copy(Copy.app.reportIssue.includeWineLog), isOn: $includeWineLogTail)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(copy(Copy.app.reportIssue.previewTitle))
                .font(.caption.weight(.semibold))
                .foregroundStyle(AthenaTheme.muted)

            if let draft, !isBuildingDraft {
                ScrollView {
                    Text(draft.fullClipboardMarkdown)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.92))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(AthenaTheme.border, lineWidth: 1)
                )

                if draft.wasURLTruncated {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(AthenaTheme.amber)
                        Text(copy(Copy.app.reportIssue.urlTruncatedNotice))
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(copy(Copy.app.reportIssue.preparing))
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.surface)
                )
            }
        }
    }

    private var attachmentsSection: some View {
        let files = draft?.attachableFiles ?? []
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(copy(Copy.app.reportIssue.attachmentsTitle), systemImage: "paperclip")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthenaTheme.violet)
                Spacer()
                if files.count > 1 {
                    Button(copy(Copy.app.reportIssue.revealAll)) {
                        Finder.reveal(files)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            if isBuildingDraft {
                EmptyView()
            } else if files.isEmpty {
                Text(copy(Copy.app.reportIssue.attachmentsNone))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
            } else {
                Text(copy(Copy.app.reportIssue.attachmentsCaption))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 5) {
                    ForEach(files, id: \.path) { url in
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text")
                                .font(.caption)
                                .foregroundStyle(AthenaTheme.gold)
                            Text(url.lastPathComponent)
                                .font(.caption.monospaced())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                Finder.reveal(url)
                            } label: {
                                Label(copy(Copy.app.reportIssue.revealInFinder), systemImage: "folder")
                                    .font(.caption2)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.surfaceElevated)
                )
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button(copy(Copy.common.action.cancel), role: .cancel) {
                dismiss()
            }
            .buttonStyle(.bordered)

            Spacer()

            if let draft {
                Button {
                    viewModel.copyToClipboard(
                        draft.fullClipboardMarkdown,
                        label: copy(Copy.app.reportIssue.clipboardLabel)
                    )
                    copiedFeedback = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                        copiedFeedback = false
                    }
                } label: {
                    Label(
                        copy(copiedFeedback ? Copy.app.reportIssue.copied : Copy.app.reportIssue.copyDiagnostics),
                        systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.bordered)
                .disabled(isBuildingDraft)

                Button {
                    viewModel.openURL(draft.githubURL)
                    dismiss()
                } label: {
                    Label(copy(Copy.app.reportIssue.openGitHub), systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .disabled(isBuildingDraft)
            }
        }
    }
}
