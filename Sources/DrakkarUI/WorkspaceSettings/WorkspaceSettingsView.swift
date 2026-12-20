import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The Workspace settings card of the machine and entry picked: a new form each time, so nothing of the last one
/// stays.
struct WorkspaceSettingsContent: View {
    var machines: WorkspaceSettingsMachines
    var scrolls: Bool
    var isWide: Bool
    var done: () -> Void
    var cancel: () -> Void
    var askAgent: () -> Void
    var addFiles: (Bool) -> Void
    var moveToProject: () -> Void
    var moveToThisMac: () -> Void
    var reload: () -> Void

    var body: some View {
        WorkspaceSettingsView(
            form: machines.form,
            selection: machines.selection,
            machines: machines,
            scrolls: scrolls,
            isWide: isWide,
            done: done,
            cancel: cancel,
            askAgent: askAgent,
            addFiles: addFiles,
            moveToProject: moveToProject,
            moveToThisMac: moveToThisMac,
            reload: reload
        )
        .id(ObjectIdentifier(machines.form))
    }
}

/// The Workspace settings card: where the settings are stored, setup, full setup, teardown, files to copy.
///
/// The folder of several repositories without git has only where they are stored and its files for
/// workspaces; its projects' setups are theirs. Each field's note stands under its name, and the ports and variables
/// and what copy and sync do wait behind ⓘ. The copy list stands beside the machine's settings, or over them in a
/// window too narrow for both. A project on several machines heads them `ALL MACHINES` and `MACHINE` with the
/// machine's select, and a line lacking on some machines says so on its own row, with Send.
struct WorkspaceSettingsView: View {
    @Bindable var form: WorkspaceSettingsForm
    /// The project list in the title, in the window of a folder of several repositories.
    @Bindable var selection: WorkspaceSettingsSelection
    /// The machine list in the title, for a project on two machines or more.
    @Bindable var machines: WorkspaceSettingsMachines
    /// The body scrolls inside a card shorter than its content.
    var scrolls: Bool
    /// The two parts side by side: the window holds the wide card.
    var isWide: Bool
    var done: () -> Void
    var cancel: () -> Void
    var askAgent: () -> Void
    /// Add file or folder's open panel, for the shared lines or the machine's own.
    var addFiles: (Bool) -> Void
    /// This Mac → Project: asks first when `.drakkar/workspace/` has scripts git does not track.
    var moveToProject: () -> Void
    /// Project → This Mac: asks before the file is deleted.
    var moveToThisMac: () -> Void
    /// Reload: drops the edits the repository's file took over from and shows the file.
    var reload: () -> Void
    @Environment(\.settingsFonts) private var fonts
    /// The label of the command field with the keyboard.
    @FocusState private var focusedField: String?

    /// The project lives on several machines: its parts are headed `ALL MACHINES` and `MACHINE` with the select, and
    /// a line lacking on some machines has Send.
    private var isSplit: Bool { machines.showsMachines }

    /// The two parts side by side.
    private var isSideBySide: Bool { isWide }

    var body: some View {
        VStack(spacing: 0) {
            title
            Theme.Color.borderDivider.color.frame(height: 1)
            if form.isOverridden { overriddenLine }
            if isSideBySide {
                columns
                Theme.Color.borderDivider.color.frame(height: 1)
            } else {
                scrolling { content() }
            }
            footer
        }
        .frame(width: isSideBySide ? WorkspaceSettingsMetrics.wideWidth : WorkspaceSettingsMetrics.width)
        .background(Theme.Color.surfaceChrome.color)
    }

    /// `content`, scrolling when it is taller than the room the card gives it.
    @ViewBuilder
    private func scrolling(@ViewBuilder _ content: () -> some View) -> some View {
        if scrolls {
            let shown = content()
            // Only a body taller than the card scrolls.
            ViewThatFits(in: .vertical) {
                shown
                ScrollView { shown.chromeScrollers() }
            }
        } else {
            content()
        }
    }

    private var title: some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text("Workspace settings").font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
            if selection.choices.isEmpty {
                Text(form.projectName)
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if !selection.choices.isEmpty { projectPicker }
            if isSplit {
                // What is the machine's in both columns follows it.
                HStack(spacing: DesignTokens.Space.s8) {
                    Text("Machine").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                    machinePicker
                }
            }
        }
        .padding(.horizontal, DesignTokens.Space.s16)
        .frame(height: WorkspaceSettingsMetrics.titleHeight)
        // The lists open over the body.
        .zIndex(2)
        // One list open at a time.
        .onChange(of: machines.isMenuOpen) { _, isOpen in
            if isOpen { selection.isMenuOpen = false }
        }
        .onChange(of: selection.isMenuOpen) { _, isOpen in
            if isOpen { machines.isMenuOpen = false }
        }
    }

    /// The machines the project lives on, at the right of the title, each with its icon.
    ///
    /// One that does not answer is grey and `offline`. Picking one shows its settings.
    private var machinePicker: some View {
        let machines = machines
        return SettingsSelect(
            options: machines.options,
            selected: machines.selected.map(String.init) ?? "",
            width: WorkspaceSettingsMetrics.machinePickerWidth,
            listWidth: WorkspaceSettingsMetrics.machineListWidth,
            height: WorkspaceSettingsMetrics.sharingHeight,
            captionNotes: true,
            hugsLabel: true,
            isOpen: $machines.isMenuOpen
        ) { id in
            if let index = Int(id) { machines.selectOnceRead(index) }
        }
        .accessibilityLabel("Machine")
    }

    /// The folder and its projects, each marked `folder`, `setup`, `no setup` or `waits`, at the right of the
    /// title; picking one shows its settings.
    private var projectPicker: some View {
        let selection = selection
        return SettingsSelect(
            options: selection.options,
            selected: selection.selected.map(String.init) ?? "",
            width: WorkspaceSettingsMetrics.projectPickerWidth,
            listWidth: WorkspaceSettingsMetrics.projectListWidth,
            height: WorkspaceSettingsMetrics.sharingHeight,
            monoLabels: true,
            captionNotes: true,
            hugsLabel: true,
            listAlignsTrailing: true,
            isOpen: $selection.isMenuOpen
        ) { id in
            if let index = Int(id) { selection.selectOnceRead(index) }
        }
        .accessibilityLabel("Project")
    }

    private func content() -> some View {
        stackedParts.frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A window too narrow for the wide card: FILES, then over a divider COMMANDS.
    private var stackedParts: some View {
        VStack(alignment: .leading, spacing: 0) {
            filesPart
            Theme.Color.borderDivider.color.frame(height: 1)
            commandsPart
        }
    }

    /// The wide card: FILES at the left, a divider, COMMANDS at the right; a column taller than the card scrolls on
    /// its own.
    private var columns: some View {
        HStack(alignment: .top, spacing: 0) {
            scrolling { filesPart }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            Theme.Color.borderDivider.color.frame(width: 1)
            scrolling { commandsPart }
                .frame(width: WorkspaceSettingsMetrics.machineColumnWidth, alignment: .topLeading)
        }
    }

    /// The files for workspaces and agent copies under `FILES`.
    private var filesPart: some View {
        WorkspaceFilesPart(form: form, machines: machines, isSideBySide: isSideBySide, addFiles: addFiles)
    }

    /// Where the machine's settings are, its commands and its language servers, under `COMMANDS`.
    private var commandsPart: some View {
        VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.fieldGap) {
            WorkspaceSettingsPartHead(name: "COMMANDS")
            machineFields
        }
        .padding(WorkspaceSettingsMetrics.machinePartInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What is the machine's own: where the settings are, the commands, and whether language servers run.
    @ViewBuilder
    private var machineFields: some View {
        if form.place == .folder { folderFields } else { projectFields }
    }

    /// The folder of several repositories without git: where its settings are, whose setups run, what its
    /// projects wait for.
    @ViewBuilder
    private var folderFields: some View {
        storedIn.zIndex(1)
        projectsSetupNote
        if !selection.waitingProjects.isEmpty { FolderWaitingList(selection: selection) }
        if !form.failedTeardowns.isEmpty { FailedTeardownsField(form: form) }
        if form.languageServersAllowed { languageServersLine }
    }

    /// `Setup, full setup and teardown are each project's own: api, web. Nothing runs in ivroshe itself.`,
    /// each name a link to the project's settings.
    private var projectsSetupNote: some View {
        let projects = selection.projectsWithSetup
        var text = AttributedString("Setup, full setup and teardown are each project's own")
        text.append(AttributedString(projects.isEmpty ? ". " : ": "))
        for (offset, project) in projects.enumerated() {
            if offset > 0 { text.append(AttributedString(", ")) }
            var link = AttributedString(project.name)
            link.link = URL(string: "\(Self.projectLinkScheme):\(project.index)")
            link.font = fonts.mono
            text.append(link)
        }
        if !projects.isEmpty { text.append(AttributedString(". ")) }
        text.append(AttributedString("Nothing runs in \(form.projectName) itself."))
        let selection = selection
        return Text(text)
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .tint(Theme.Color.accentText.color)
            .fixedSize(horizontal: false, vertical: true)
            .environment(
                \.openURL,
                OpenURLAction { url in
                    guard url.scheme == Self.projectLinkScheme,
                        let index = url.absoluteString.split(separator: ":").last.flatMap({ Int($0) })
                    else { return .discarded }
                    selection.selectOnceRead(index)
                    return .handled
                }
            )
    }

    /// The links of the folder's projects in its line about their setups.
    private static let projectLinkScheme = "drakkar-settings-project"

    @ViewBuilder
    private var projectFields: some View {
        storedIn.zIndex(1)
        changedScriptsBox
        allowBox(over: .setup)
        // The ports and the variables wait behind ⓘ.
        field(
            "Setup",
            note: "runs in each new workspace, not in agent copies",
            text: $form.setup,
            waits: waits(.setup),
            help: .commands
        )
        allowBox(over: .fullSetup)
        field(
            "Full setup",
            note: "runs only when you or the agent ask: real data, full stack",
            text: $form.fullSetup,
            waits: waits(.fullSetup)
        )
        allowBox(over: .teardown)
        field(
            "Teardown",
            note: "runs when a deleted workspace is erased",
            text: $form.teardown,
            waits: waits(.teardown)
        )
        if !form.failedTeardowns.isEmpty { FailedTeardownsField(form: form) }
        if form.languageServersAllowed { languageServersLine }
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
        }
        .padding(.horizontal, DesignTokens.Space.s16)
        .padding(.vertical, DesignTokens.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Color.promptFill.color)
        .overlay(alignment: .top) { Theme.Color.promptBorder.color.frame(height: 1) }
        .overlay(alignment: .bottom) { Theme.Color.promptBorder.color.frame(height: 1) }
    }

    /// `Stored in [Only me | Project]` and what that means.
    private var storedIn: some View {
        StoredInField(form: form, machines: machines, moveToProject: moveToProject, moveToThisMac: moveToThisMac)
    }

    /// The commands waiting for Allow, while the card shows them.
    private var pending: WorkspaceCommandsAwaitingAllow? {
        form.isOverridden ? nil : form.snapshot.pending
    }

    /// True when the field of `command` shows a command that waits for Allow.
    private func waits(_ command: PendingWorkspaceCommands.Command) -> Bool {
        pending?.waiting.contains(command) == true
    }

    /// The box with all the commands that wait for Allow, over the first field it is about.
    ///
    /// One Allow for all of them, as "Run this setup?" asks about all. A command the user edited shows
    /// their text with `Your edit: Allow saves it`: Allow applies what the box shows.
    @ViewBuilder
    private func allowBox(over command: PendingWorkspaceCommands.Command) -> some View {
        if let pending, WorkspaceSettingsForm.allowBoxField(pending) == command {
            let edited = form.editedWaitingCommands
            SettingsAllowBox(
                head: WorkspaceSettingsForm.allowHead(pending, edited: edited),
                allow: form.allowCommands
            ) {
                ForEach(
                    WorkspaceSettingsForm.allowBoxCommands(pending, edited: edited),
                    id: \.command,
                    content: allowRow
                )
            }
        }
    }

    /// The box over commands allowed before the scripts of `.drakkar/workspace/` changed, with the files that did.
    @ViewBuilder
    private var changedScriptsBox: some View {
        if !form.isOverridden, let changed = ChangedScripts(form.snapshot) {
            SettingsAllowBox(head: WorkspaceSettingsForm.changedScriptsHead, allow: form.allowChangedScripts) {
                ForEach(WorkspaceSettingsForm.allowCommands(changed.commands), id: \.command, content: allowRow)
                AllowBoxCaption(text: WorkspaceSettingsForm.changedScriptsNote(changed.files))
                    .padding(.top, DesignTokens.Space.s4)
            }
        }
    }

    /// A command of the Allow box: its label and text, or one line when it goes.
    @ViewBuilder
    private func allowRow(_ command: AllowCommand) -> some View {
        Text(command.text == nil ? WorkspaceSettingsForm.removedCommandLine(command.label) : command.label)
            .font(fonts.font(DesignTokens.Text.caption))
            .foregroundStyle(Theme.Color.textMuted.color)
            .padding(.top, DesignTokens.Space.s4)
        if let text = command.text {
            Text(text)
                .font(fonts.mono)
                .lineSpacing(WorkspaceSettingsMetrics.fieldLine - DesignTokens.Text.small.lineHeight)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        if command.isEdited { AllowBoxCaption(text: WorkspaceSettingsForm.yourEditCaption) }
    }

    // MARK: - Fields

    /// A field's name, its ⓘ after it, and its note under it as a line of its own.
    private func header(_ label: String, note: String, help: WorkspaceSettingsHelp? = nil) -> some View {
        WorkspaceSettingsFieldHeader(label, note: note, help: help, form: form)
    }

    private func field(
        _ label: String,
        note: String,
        text: Binding<String>,
        waits: Bool,
        help: WorkspaceSettingsHelp? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            header(label, note: note, help: help)
            Group {
                if form.isReadOnly {
                    Text(text.wrappedValue)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(WorkspaceSettingsMetrics.fieldInsets)
                } else {
                    // The editor takes the height it is given and does not scroll: the hidden text asks for the
                    // height of the whole command, so a long one is not cut off. The editor spaces its last line
                    // too, which a text does not.
                    let last = text.wrappedValue.isEmpty || text.wrappedValue.hasSuffix("\n")
                    Text(last ? text.wrappedValue + " " : text.wrappedValue)
                        .hidden()
                        .padding(WorkspaceSettingsMetrics.fieldInsets)
                        .padding(.bottom, WorkspaceSettingsMetrics.fieldLine - DesignTokens.Text.small.lineHeight)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: WorkspaceSettingsMetrics.fieldMinHeight,
                            alignment: .topLeading
                        )
                        .overlay {
                            TextEditor(text: text)
                                .scrollContentBackground(.hidden)
                                .scrollDisabled(true)
                                .focused($focusedField, equals: label)
                                .padding(
                                    .horizontal,
                                    WorkspaceSettingsMetrics.fieldInsets.leading - DesignTokens.Space.s4
                                )
                                .padding(.vertical, WorkspaceSettingsMetrics.fieldInsets.top)
                        }
                }
            }
            .font(fonts.mono)
            .lineSpacing(WorkspaceSettingsMetrics.fieldLine - DesignTokens.Text.small.lineHeight)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .frame(minHeight: WorkspaceSettingsMetrics.fieldMinHeight, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(SettingsFieldBackground(focused: focusedField == label, waits: waits))
        }
    }

    // MARK: - Language servers

    /// `Language servers: allowed · Revoke`, the machine's own, only once the user answered Start.
    private var languageServersLine: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            Text("Language servers:").foregroundStyle(Theme.Color.textMuted.color)
            Text("allowed").foregroundStyle(Theme.Color.textPrimary.color)
            Text("·").foregroundStyle(Theme.Color.textMuted.color)
            SettingsLink(title: "Revoke", font: fonts.field, action: form.revokeLanguageServers)
            Spacer(minLength: 0)
        }
        .font(fonts.field)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            if !form.isOverridden { askAgentButton }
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
        KitButton(title: form.isFromRepository ? "Close" : "Done", style: .primary, action: done)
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

    private var askAgentButton: some View {
        let agent = AgentKind.defaultAgent
        return Button(action: askAgent) {
            HStack(spacing: DesignTokens.Space.s6) {
                Text("Ask")
                Text.agentMark(agent, font: fonts.nsFont(DesignTokens.Text.row))
                Text(selection.askTarget.map { "\(agent.name) to set up \($0)" } ?? "\(agent.name) to set up")
                    .lineLimit(1)
                    .truncationMode(.middle)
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
    }
}
