import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// Sizes of Workspace settings, from `Settings.dc.html`, block 2 of
/// "Workspaces & Git: Location, типы веток; Workspace settings проекта": a
/// 470-wide card, title row 44 tall, body `padding: 14px 16px 0` with `gap: 14px`, source chip 20 tall,
/// Committed select 120×26, fields `padding: 7px 10px` with 19-point lines, copy rows 28 tall.
enum WorkspaceSettingsMetrics {
    static let width: CGFloat = 470
    static let titleHeight: CGFloat = 44
    static let bodyInsets = EdgeInsets(top: 14, leading: 16, bottom: 0, trailing: 16)
    static let footerPadding: CGFloat = 14
    static let chipHeight: CGFloat = 20
    static let chipPadding: CGFloat = 8
    static let chipRadius: CGFloat = 4
    static let sharingWidth: CGFloat = 120
    static let sharingHeight: CGFloat = 26
    static let fieldInsets = EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)
    static let fieldLine: CGFloat = 19
    /// Setup gets three lines, teardown one.
    static let setupMinHeight: CGFloat = 66
    static let teardownMinHeight: CGFloat = 28
    static let copyRowHeight: CGFloat = 28
    static let copyRowInsets = EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 8)
    static let copyClose: CGFloat = 11
    static let addIcon: CGFloat = 12
    static let portsIcon: CGFloat = 13
    /// `Language servers: allowed · Revoke` (`EditorStates.dc.html`, B166): 36 tall over a divider.
    static let languageServersHeight: CGFloat = 36
    static let buttonHeight: CGFloat = 30
    static let buttonPadding: CGFloat = 14
    /// The card keeps this much of the window free around it.
    static let windowMargin: CGFloat = 64
}

/// The Workspace settings card: where the settings come from, setup, teardown, files to copy.
struct WorkspaceSettingsView: View {
    @Bindable var form: WorkspaceSettingsForm
    /// The body scrolls inside a card shorter than its content.
    var scrolls: Bool
    var done: () -> Void
    var cancel: () -> Void
    var askClaude: () -> Void
    var addFiles: () -> Void
    /// Reload: drops the edits the repository's file took over from and shows the file.
    var reload: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(spacing: 0) {
            title
            Theme.Color.borderDivider.color.frame(height: 1)
            if form.isOverridden { overriddenLine }
            if scrolls {
                ScrollView { content }
            } else {
                content
            }
            if form.languageServersAllowed { languageServersRow }
            footer
        }
        .frame(width: WorkspaceSettingsMetrics.width)
        .background(Theme.Color.surfaceChrome.color)
    }

    private var title: some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text("Workspace settings").font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
            Text(form.projectName).font(fonts.mono).foregroundStyle(Theme.Color.textBody.color)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DesignTokens.Space.s16)
        .frame(height: WorkspaceSettingsMetrics.titleHeight)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.bodyInsets.top) {
            source.zIndex(1)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                field(
                    "Setup",
                    note: "runs in the new folder, before the agent",
                    text: $form.setup,
                    minHeight: WorkspaceSettingsMetrics.setupMinHeight
                )
                portsNote
            }
            field(
                "Teardown",
                note: "runs before Delete removes the folder",
                text: $form.teardown,
                minHeight: WorkspaceSettingsMetrics.teardownMinHeight
            )
            copyList
            envNote
        }
        .padding(WorkspaceSettingsMetrics.bodyInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Source

    /// The yellow line at the top of the card when the repository's file took over from the edits
    /// (`Settings.dc.html`, "Workspace settings: файл изменился, пока правили"), like the editor's
    /// conflict bar.
    private var overriddenLine: some View {
        HStack(spacing: DesignTokens.Space.s10) {
            let path = Text(WorkspaceConfig.relativePath).font(fonts.mono)
            Text("\(path) changed while you edited; it sets these fields now.")
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: reload) {
                Text("Reload")
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .padding(.horizontal, DesignTokens.Space.s10)
                    .frame(height: DesignTokens.Size.controlSm)
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                            .strokeBorder(Theme.Color.borderControl.color)
                    )
                    .contentShape(Rectangle())
            }
            .settingsButtonStyle()
            .help("Drops your edits and shows the settings from the file")
        }
        .padding(.horizontal, DesignTokens.Space.s16)
        .padding(.vertical, DesignTokens.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Color.promptFill.color)
        .overlay(alignment: .top) { Theme.Color.promptBorder.color.frame(height: 1) }
        .overlay(alignment: .bottom) { Theme.Color.promptBorder.color.frame(height: 1) }
    }

    private var source: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            if form.isFromRepository {
                chip("from " + WorkspaceConfig.relativePath, color: Theme.Color.statusDone)
                    .help("The repository's file wins over what Drakkar keeps for the project")
                SettingsSelect(
                    options: [
                        SettingsOption(id: WorkspaceFileSharing.committed.rawValue, label: "Committed"),
                        SettingsOption(id: WorkspaceFileSharing.keptLocal.rawValue, label: "Kept local"),
                    ],
                    selected: form.sharing.rawValue,
                    footnote: "Kept local adds .drakkar/ to .git/info/exclude.",
                    width: WorkspaceSettingsMetrics.sharingWidth,
                    height: WorkspaceSettingsMetrics.sharingHeight,
                    isOpen: $form.isSharingMenuOpen
                ) { id in
                    form.setSharing(WorkspaceFileSharing(rawValue: id) ?? .committed)
                }
            } else {
                chip("saved in Drakkar", color: Theme.Color.textBody)
                    .help("Kept in Drakkar's preferences for this project; runs without asking")
                if !form.isOverridden {
                    SettingsLink(title: "Save as \(WorkspaceConfig.relativePath)…") { form.saveToRepository() }
                        .help("Writes these settings to the repository, to commit or keep local")
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func chip(_ text: String, color: RGBA) -> some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.monoSmall, size: DesignTokens.Text.caption.size))
            .foregroundStyle(color.color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, WorkspaceSettingsMetrics.chipPadding)
            .frame(height: WorkspaceSettingsMetrics.chipHeight)
            .fixedSize()
            .overlay(
                RoundedRectangle(cornerRadius: WorkspaceSettingsMetrics.chipRadius)
                    .strokeBorder(Theme.Color.borderControl.color)
            )
    }

    // MARK: - Fields

    private func header(_ label: String, note: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
            Spacer(minLength: DesignTokens.Space.s8)
            Text(note)
        }
        .font(fonts.small)
        .foregroundStyle(Theme.Color.textMuted.color)
    }

    private func field(_ label: String, note: String, text: Binding<String>, minHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            header(label, note: note)
            Group {
                if form.isReadOnly {
                    Text(text.wrappedValue)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(WorkspaceSettingsMetrics.fieldInsets)
                } else {
                    TextEditor(text: text)
                        .scrollContentBackground(.hidden)
                        .scrollDisabled(true)
                        .padding(.horizontal, WorkspaceSettingsMetrics.fieldInsets.leading - DesignTokens.Space.s4)
                        .padding(.vertical, WorkspaceSettingsMetrics.fieldInsets.top)
                }
            }
            .font(fonts.mono)
            .lineSpacing(WorkspaceSettingsMetrics.fieldLine - DesignTokens.Text.small.lineHeight)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .frame(minHeight: minHeight, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(SettingsFieldBackground())
        }
    }

    // MARK: - Copy

    private var copyList: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            header("Copy into new workspaces", note: "from your branch")
            VStack(spacing: 0) {
                ForEach(Array(form.copy.enumerated()), id: \.element) { index, pattern in
                    copyRow(pattern)
                    if index < form.copy.count - 1 || form.canEditCopy {
                        Theme.Color.borderDivider.color.frame(height: 1)
                    }
                }
                if form.canEditCopy {
                    Button(action: addFiles) {
                        HStack(spacing: DesignTokens.Space.s6) {
                            SettingsIcon(data: Icon.plus.pathData)
                                .icon(size: WorkspaceSettingsMetrics.addIcon, color: Theme.Color.accentText.color)
                            Text("Add file or folder").font(fonts.field).foregroundStyle(Theme.Color.accentText.color)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
                        .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
                        .contentShape(Rectangle())
                    }
                    .settingsButtonStyle()
                    .help("Pick an untracked file or folder of the project")
                }
            }
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
            )
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm))
            Text(copyNote)
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var copyNote: String {
        "Folders are cloned on APFS: no extra space, a big one takes a few seconds. "
            + (form.snapshot.copyFromRepository
                ? "The list comes from the repository: \(WorkspaceConfig.relativePath) or .worktreeinclude."
                : "Also reads .worktreeinclude if there is one.")
    }

    private func copyRow(_ pattern: String) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text(pattern)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(form.matchText(pattern))
                .font(fonts.font(DesignTokens.Text.caption))
                .foregroundStyle(Theme.Color.textMuted.color)
            if form.canEditCopy {
                Button {
                    form.removeCopy(pattern)
                } label: {
                    SettingsIcon(data: Icon.close.pathData)
                        .icon(
                            size: WorkspaceSettingsMetrics.copyClose,
                            color: Theme.Color.textMuted.color,
                            lineWidth: Icon.close.strokeWidth
                        )
                        .frame(width: DesignTokens.Space.s16)
                        .contentShape(Rectangle())
                }
                .settingsButtonStyle()
                .help("Stop copying \(pattern)")
            }
        }
        .padding(WorkspaceSettingsMetrics.copyRowInsets)
        .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
    }

    /// The block of ports each workspace gets, read-only under Setup.
    private var portsNote: some View {
        let mono = fonts.font(DesignTokens.Text.monoSmall, size: DesignTokens.Text.caption.size)
        let port = Text("$PORT").font(mono).foregroundStyle(Theme.Color.textBody.color)
        let base = Text("$DRAKKAR_PORT_BASE").font(mono).foregroundStyle(Theme.Color.textBody.color)
        let last = Text("$DRAKKAR_PORT_BASE+9").font(mono).foregroundStyle(Theme.Color.textBody.color)
        return HStack(spacing: DesignTokens.Space.s6) {
            SettingsIcon(data: Icon.info.pathData)
                .icon(size: WorkspaceSettingsMetrics.portsIcon, color: Theme.Color.textMuted.color)
            Text("Each workspace gets 10 ports: \(port), \(base)…\(last)")
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var envNote: some View {
        let mono = fonts.font(DesignTokens.Text.monoSmall, size: DesignTokens.Text.caption.size)
        let name = Text("$DRAKKAR_WORKSPACE").font(mono).foregroundStyle(Theme.Color.textBody.color)
        let index = Text("$DRAKKAR_WORKSPACE_INDEX").font(mono).foregroundStyle(Theme.Color.textBody.color)
        let key = Text("$DRAKKAR_WORKSPACE_KEY").font(mono).foregroundStyle(Theme.Color.textBody.color)
        let base = Text("$DRAKKAR_PORT_BASE").font(mono).foregroundStyle(Theme.Color.textBody.color)
        // Ports come from the workspace's block (the line under Setup), not from its number.
        return Text(
            "Setup and teardown get \(name) (ws-4), \(index) (4) and \(key) (ws_4) for database names; ports come from \(base)."
        )
        .font(fonts.small)
        .foregroundStyle(Theme.Color.textMuted.color)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Language servers

    /// `Language servers: allowed · Revoke` over the footer, only once the user answered Start
    /// (`EditorStates.dc.html`, B166, picture 3).
    private var languageServersRow: some View {
        VStack(spacing: 0) {
            Theme.Color.borderDivider.color.frame(height: 1)
            HStack(spacing: DesignTokens.Space.s6) {
                Text("Language servers:").foregroundStyle(Theme.Color.textMuted.color)
                Text("allowed").foregroundStyle(Theme.Color.textPrimary.color)
                Text("·").foregroundStyle(Theme.Color.textMuted.color)
                Button(action: form.revokeLanguageServers) {
                    Text("Revoke").foregroundStyle(Theme.Color.accentText.color)
                }
                .settingsButtonStyle()
                .help("Stops this project's language servers; Files asks again before starting them")
                Spacer(minLength: 0)
            }
            .font(fonts.field)
            .padding(.horizontal, DesignTokens.Space.s16)
            .frame(height: WorkspaceSettingsMetrics.languageServersHeight)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            if !form.isOverridden { askClaudeButton }
            Spacer(minLength: 0)
            if !form.isFromRepository {
                Button(action: cancel) {
                    Text("Cancel")
                        .font(fonts.field)
                        .foregroundStyle(Theme.Color.textBody.color)
                        .padding(.horizontal, WorkspaceSettingsMetrics.buttonPadding)
                        .frame(height: WorkspaceSettingsMetrics.buttonHeight)
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                                .strokeBorder(Theme.Color.borderControl.color)
                        )
                        .contentShape(Rectangle())
                }
                .settingsButtonStyle()
            }
            if form.isOverridden { blockedDone } else { doneButton }
        }
        .padding(WorkspaceSettingsMetrics.footerPadding)
        .padding(.horizontal, DesignTokens.Space.s16 - WorkspaceSettingsMetrics.footerPadding)
    }

    private var doneButton: some View {
        Button(action: done) {
            Text(form.isFromRepository ? "Close" : "Done")
                .font(fonts.font(DesignTokens.Text.bodyStrong, size: SettingsMetrics.fieldFont))
                .fontWeight(.semibold)
                .foregroundStyle(Theme.Color.backdrop.color)
                .padding(.horizontal, WorkspaceSettingsMetrics.buttonPadding)
                .frame(height: WorkspaceSettingsMetrics.buttonHeight)
                .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.accent.color))
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .keyboardShortcut(.defaultAction)
    }

    /// Done while the repository's file sets the fields: grey and disabled, the file comes first.
    private var blockedDone: some View {
        Button(action: done) {
            Text("Done")
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textMuted.color)
                .padding(.horizontal, DesignTokens.Space.s12)
                .frame(height: WorkspaceSettingsMetrics.buttonHeight)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.fillDisabled.color)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: false)
        .disabled(true)
        .help("The file sets these fields now: Reload to see them")
    }

    private var askClaudeButton: some View {
        Button(action: askClaude) {
            HStack(spacing: DesignTokens.Space.s6) {
                Text("Ask")
                Text("✻").foregroundStyle(Theme.Color.accent.color)
                Text("claude to set up")
            }
            .font(fonts.field)
            .foregroundStyle(Theme.Color.textBody.color)
            .padding(.horizontal, WorkspaceSettingsMetrics.buttonPadding)
            .frame(height: WorkspaceSettingsMetrics.buttonHeight)
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
            )
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .help(
            "Types a request in claude on your branch: it reads the project and writes "
                + "\(WorkspaceConfig.relativePath). You send it."
        )
    }
}
