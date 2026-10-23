import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// Sizes of Workspace settings: a 470-wide card, title row 44 tall, body `padding: 14px 16px 0` with
/// `gap: 14px`, Committed select 120×26, fields `padding: 7px 10px` with 19-point lines, copy rows 28
/// tall; the agent file label 18 tall.
enum WorkspaceSettingsMetrics {
    static let width: CGFloat = 470
    static let titleHeight: CGFloat = 44
    static let bodyInsets = EdgeInsets(top: 14, leading: 16, bottom: 0, trailing: 16)
    static let footerPadding: CGFloat = 14
    static let agentLabelHeight: CGFloat = 18
    static let agentLabelPadding: CGFloat = 6
    static let agentLabelRadius: CGFloat = 4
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
    /// `Language servers: allowed · Revoke`: 36 tall over a divider.
    static let languageServersHeight: CGFloat = 36
    static let buttonHeight: CGFloat = 30
    static let buttonPadding: CGFloat = 14
    /// The card keeps this much of the window free around it.
    static let windowMargin: CGFloat = 64
    /// "Move settings to the project?" and "Move settings back to this Mac?" over the card.
    static let moveWidth: CGFloat = 420
    /// The menu of a Teardown failed row.
    static let teardownMenuWidth: CGFloat = 220
}

/// The Workspace settings card: where the settings are stored, setup, teardown, files to copy.
struct WorkspaceSettingsView: View {
    @Bindable var form: WorkspaceSettingsForm
    /// The body scrolls inside a card shorter than its content.
    var scrolls: Bool
    var done: () -> Void
    var cancel: () -> Void
    var askClaude: () -> Void
    var addFiles: () -> Void
    /// This Mac → Project: asks first when `.drakkar/` has scripts git does not track.
    var moveToProject: () -> Void
    /// Project → This Mac: asks before the file is deleted.
    var moveToThisMac: () -> Void
    /// Reload: drops the edits the repository's file took over from and shows the file.
    var reload: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(spacing: 0) {
            title
            Theme.Color.borderDivider.color.frame(height: 1)
            if form.isOverridden { overriddenLine }
            if scrolls {
                // Only a body taller than the card scrolls: a scroll view whose content is as tall as it
                // is may still show a legacy scroller, which narrows the body and wraps it taller.
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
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
            storedIn.zIndex(1)
            if let pending = form.snapshot.pending, !form.isOverridden { pendingLine(pending) }
            VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                field(
                    "Setup",
                    note: "runs in each new workspace, not in agent copies",
                    text: $form.setup,
                    minHeight: WorkspaceSettingsMetrics.setupMinHeight
                )
                portsNote
            }
            field(
                "Teardown",
                note: "runs when a deleted workspace is erased",
                text: $form.teardown,
                minHeight: WorkspaceSettingsMetrics.teardownMinHeight
            )
            if !form.failedTeardowns.isEmpty { failedTeardowns }
            copyList
            envNote
        }
        .padding(WorkspaceSettingsMetrics.bodyInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Source

    /// The yellow line at the top of the card when the repository's file changed while it was being
    /// edited and took over from the edits, like the editor's conflict bar.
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

    /// `Stored in [This Mac | Project]`, Committed / Kept local for the file, and what that means.
    private var storedIn: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            HStack(spacing: DesignTokens.Space.s10) {
                Text("Stored in").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                SettingsSegmented(
                    options: [
                        SettingsSegment(
                            id: StoredIn.thisMac.rawValue,
                            label: "This Mac",
                            isEnabled: !form.isOverridden,
                            hint: "Kept in Drakkar on this Mac; runs without asking"
                        ),
                        SettingsSegment(
                            id: StoredIn.project.rawValue,
                            label: "Project",
                            isEnabled: !form.isOverridden,
                            hint: "Kept in \(WorkspaceConfig.relativePath) in the project"
                        ),
                    ],
                    selected: (form.isFromRepository ? StoredIn.project : StoredIn.thisMac).rawValue
                ) { id in
                    store(in: StoredIn(rawValue: id) ?? .thisMac)
                }
                if form.isFromRepository {
                    SettingsSelect(
                        options: [
                            SettingsOption(id: WorkspaceFileSharing.committed.rawValue, label: "Committed"),
                            SettingsOption(
                                id: WorkspaceFileSharing.keptLocal.rawValue,
                                label: "Kept local",
                                isEnabled: form.drakkarFolder.isTracked != true
                            ),
                        ],
                        selected: form.sharing.rawValue,
                        footnote: WorkspaceSettingsForm.sharingFootnote(form.drakkarFolder),
                        width: WorkspaceSettingsMetrics.sharingWidth,
                        height: WorkspaceSettingsMetrics.sharingHeight,
                        isOpen: $form.isSharingMenuOpen
                    ) { id in
                        form.setSharing(WorkspaceFileSharing(rawValue: id) ?? .committed)
                    }
                }
                Spacer(minLength: 0)
            }
            // The Committed list opens over the line under it.
            .zIndex(1)
            Text(storedInLine)
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private enum StoredIn: String {
        case thisMac
        case project
    }

    private func store(in place: StoredIn) {
        guard !form.isOverridden else { return }
        switch (place, form.isFromRepository) {
        case (.project, false): moveToProject()
        case (.thisMac, true): moveToThisMac()
        default: break
        }
    }

    private var storedInLine: String {
        WorkspaceSettingsForm.storedInLine(
            isFromRepository: form.isFromRepository,
            sharing: form.sharing,
            folder: form.drakkarFolder
        )
    }

    /// `Waiting for Allow` over Setup, `Moved from .drakkar/workspace.json · waiting for Allow` when
    /// every command that waits moved from the file, while either command waits: one Allow for the
    /// pair, as "Run this setup?" asks about both.
    static func pendingText(_ pending: WorkspaceCommandsAwaitingAllow) -> String {
        switch pending.by {
        case .agent: "Waiting for Allow"
        case .projectFile: "Moved from \(WorkspaceConfig.relativePath) · waiting for Allow"
        }
    }

    private func pendingLine(_ pending: WorkspaceCommandsAwaitingAllow) -> some View {
        // Edited commands become the user's own on Done; Allow would approve what is no longer shown.
        let canAllow = !form.areCommandsEdited
        return HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s10) {
            Text(Self.pendingText(pending))
                .foregroundStyle(Theme.Color.statusWaiting.color)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: form.allowCommands) {
                Text("Allow").foregroundStyle((canAllow ? Theme.Color.accentText : Theme.Color.textDisabled).color)
            }
            .settingsButtonStyle(enabled: canAllow)
            .disabled(!canAllow)
            .help("Runs them in new workspaces from now on, without asking")
            Spacer(minLength: 0)
        }
        .font(fonts.small)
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

    // MARK: - Teardown failed

    /// The deleted workspaces whose teardown failed when the trash was purged, `ws-3  exit 1 · 2 min ago`;
    /// a right click on a row opens Run teardown again, Show full output and Erase anyway.
    private var failedTeardowns: some View {
        let entries = form.failedTeardowns
        return VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            header("Teardown failed", note: "kept in the trash until it runs")
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.recordFile) { index, entry in
                    if index > 0 { Theme.Color.borderDivider.color.frame(height: 1) }
                    failedTeardownRow(entry)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
            )
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm))
        }
    }

    private func failedTeardownRow(_ entry: TrashedWorktree) -> some View {
        let caption = fonts.font(DesignTokens.Text.caption)
        return HStack(spacing: DesignTokens.Space.s8) {
            Text(entry.workspaceName)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if form.isRunningTeardown(entry) {
                HStack(spacing: DesignTokens.Space.s6) {
                    PulsingDot(color: Theme.Color.statusWorking.color, diameter: Metrics.dotMedium)
                    Text("running")
                }
                .font(caption)
                .foregroundStyle(Theme.Color.textMuted.color)
            } else if let run = entry.failedTeardown {
                Text(WorkspaceSettingsForm.failedTeardownLine(run))
                    .font(caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
        }
        .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
        .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
        .background(
            form.teardownMenuEntry == entry.recordFile ? Theme.Color.surfaceSelected.color : Color.clear
        )
        .overlay(
            MenuClickArea(label: entry.workspaceName) { window, point in
                showTeardownMenu(entry, in: window, at: point)
            }
        )
    }

    /// Run teardown again, Show full output and Erase anyway; inactive while the teardown runs again.
    private func showTeardownMenu(_ entry: TrashedWorktree, in window: NSWindow, at point: NSPoint) {
        let form = form
        let enabled = !form.isRunningTeardown(entry)
        var again = MenuItem("Run teardown again") { form.runTeardownAgain(entry) }
        var output = MenuItem("Show full output") { [weak window] in
            guard let window else { return }
            FailedTeardownOutput.show(entry, in: window)
        }
        var erase = MenuItem("Erase anyway", hint: FailedTeardownOutput.eraseHint) { form.eraseWithoutTeardown(entry) }
        erase.isDestructive = true
        again.isEnabled = enabled
        output.isEnabled = enabled
        erase.isEnabled = enabled
        form.teardownMenuEntry = entry.recordFile
        PopupMenu(
            [.item(again), .item(output), .divider, .item(erase)],
            width: WorkspaceSettingsMetrics.teardownMenuWidth
        )
        .show(in: window, anchor: nil, placement: .at(point)) { form.teardownMenuEntry = nil }
    }

    // MARK: - Copy

    private var copyList: some View {
        let rows = form.copyRows
        return VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            Text("Copy into workspaces and agent copies")
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    copyRow(row)
                    if index < rows.count - 1 || form.canEditCopy {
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
                } else if rows.isEmpty {
                    Text("Nothing is copied.")
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: WorkspaceSettingsMetrics.copyRowHeight,
                            alignment: .leading
                        )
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

    private func copyRow(_ row: WorkspaceCopyRow) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text(row.title)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            switch row.kind {
            case .agentFile:
                rowLabel(
                    "agent file",
                    help: "Drakkar gives every workspace and agent copy its own copy and brings edits back on merge"
                )
            case .scripts:
                rowLabel(
                    "scripts",
                    help: "Drakkar keeps .drakkar/ out of git and gives every workspace and agent copy its scripts"
                )
            case .copy:
                Text(form.matchText(row.pattern))
                    .font(fonts.font(DesignTokens.Text.caption))
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
            Group {
                if form.canEditCopy, row.kind == .copy {
                    Button {
                        form.removeCopy(row.pattern)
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
                    .help("Stop copying \(row.pattern)")
                } else {
                    // The × column stays, so the labels line up with those of rows that have one.
                    Color.clear.frame(width: DesignTokens.Space.s16)
                }
            }
        }
        .padding(WorkspaceSettingsMetrics.copyRowInsets)
        .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
    }

    /// The grey label of a line Drakkar brings itself, which has no ×.
    private func rowLabel(_ text: String, help: String) -> some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.caption))
            .foregroundStyle(Theme.Color.textMuted.color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, WorkspaceSettingsMetrics.agentLabelPadding)
            .frame(height: WorkspaceSettingsMetrics.agentLabelHeight)
            .background(
                RoundedRectangle(cornerRadius: WorkspaceSettingsMetrics.agentLabelRadius)
                    .fill(Theme.Color.borderDivider.color)
            )
            .help(help)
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

    /// `Language servers: allowed · Revoke` over the footer, only once the user answered Start.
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
        .help("Opens a claude tab that sets up workspaces and saves them through Drakkar")
    }
}
