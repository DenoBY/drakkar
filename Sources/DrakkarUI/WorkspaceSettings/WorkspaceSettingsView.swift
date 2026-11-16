import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of Workspace settings: a 470-wide card, title row 44 tall, body `padding: 14px 16px 0` with
/// `gap: 14px`, Committed select 120×26, fields `padding: 7px 10px` with 19-point lines, copy rows 28
/// tall; the tag of a line 18 tall, its mode segments 18 tall in a 1-point inset track.
///
/// A project on several machines gets an 880-wide card in two columns, the machine's 360 wide, while the window holds
/// it.
enum WorkspaceSettingsMetrics {
    static let width = Scale.length(470)
    /// The card of a project on several machines: the copy list of all machines at the left, a divider, the column of
    /// the machine shown at the right.
    static let wideWidth = Scale.length(880)
    static let machineColumnWidth = Scale.length(360)
    static let titleHeight = Scale.length(44)
    static let bodyInsets = EdgeInsets(
        top: Scale.length(14),
        leading: Scale.length(16),
        bottom: Scale.length(0),
        trailing: Scale.length(16)
    )
    static let footerPadding = Scale.length(14)
    static let agentLabelHeight = Scale.length(18)
    static let agentLabelPadding = Scale.length(6)
    static let agentLabelRadius: CGFloat = 4
    static let sharingWidth = Scale.length(120)
    static let sharingHeight = Scale.length(26)
    static let fieldInsets = EdgeInsets(
        top: Scale.length(7),
        leading: Scale.length(10),
        bottom: Scale.length(7),
        trailing: Scale.length(10)
    )
    static let fieldLine = Scale.length(19)
    /// Setup, full setup and teardown start one line tall and grow with their text.
    static let fieldMinHeight = Scale.length(28)
    static let copyRowHeight = Scale.length(28)
    static let copyRowInsets = EdgeInsets(
        top: Scale.length(0),
        leading: Scale.length(10),
        bottom: Scale.length(0),
        trailing: Scale.length(8)
    )
    static let copyClose: CGFloat = 11
    /// The warning under a synced line git sees: `padding: 0 8px 7px 10px`, a 13-point icon.
    static let visibleBottom = Scale.length(7)
    static let visibleIcon: CGFloat = 13
    static let visibleCaptionSize = Scale.font(11.5)
    /// `copy | sync` of a copy line: segments 18 tall, `padding: 0 7px`.
    static let modeHeight = Scale.length(18)
    static let modePadding = Scale.length(7)
    /// The segments sit this far inside the control's border.
    static let modeInset: CGFloat = 1
    /// The menu of Add file or folder.
    static let addMenuWidth = Scale.length(280)
    static let addIcon: CGFloat = 12
    static let portsIcon: CGFloat = 13
    static let buttonHeight = Scale.length(30)
    static let buttonPadding = Scale.length(14)
    /// The card keeps this much of the window free around it.
    static let windowMargin: CGFloat = 64
    /// "Move settings to the project?" and "Move settings back to this Mac?" over the card.
    static let moveWidth = Scale.length(420)
    /// The menu of a Teardown failed row.
    static let teardownMenuWidth = Scale.length(220)
    /// The project list in the title: as wide as its choice up to 290, its open list 300 wide.
    static let projectPickerWidth = Scale.length(290)
    static let projectListWidth = Scale.length(300)
    /// The machine list in the head of the machine's part: as wide as its choice up to 180, its open list 220 wide.
    static let machinePickerWidth = Scale.length(180)
    static let machineListWidth = Scale.length(220)
    /// The parts of a project on several machines: `MACHINE` with the select, `padding: 12px 16px 16px`, then over
    /// a divider `ALL MACHINES`, `padding: 12px 16px 0`, its list 10 under its head; each head 28 tall.
    static let machinePartInsets = EdgeInsets(
        top: Scale.length(12),
        leading: Scale.length(16),
        bottom: Scale.length(16),
        trailing: Scale.length(16)
    )
    static let sharedPartInsets = EdgeInsets(
        top: Scale.length(12),
        leading: Scale.length(16),
        bottom: Scale.length(0),
        trailing: Scale.length(16)
    )
    static let sharedPartSpacing = Scale.length(10)
    static let partHeadHeight = Scale.length(28)
    /// `ALL MACHINES` of a project on several machines in its column or over `MACHINE`: `padding: 12px 16px 16px`.
    static let filesPartInsets = EdgeInsets(
        top: Scale.length(12),
        leading: Scale.length(16),
        bottom: Scale.length(16),
        trailing: Scale.length(16)
    )
    /// The line about `$DRAKKAR_WORKSPACE` sits this much closer to Teardown than the fields to each other.
    static let envNoteLift = Scale.length(4)
    /// ⓘ beside a field's name on several machines: a 16 square, its help 320 wide.
    static let infoSide = Scale.length(16)
    static let infoWidth = Scale.length(320)
    /// The menu of Send of a line, and the chevron of Send ▾ that opens it.
    static let sendMenuWidth = Scale.length(220)
    static let sendChevron: CGFloat = 9
}

/// The Workspace settings card of the machine and entry picked: a new form each time, so nothing of the last one
/// stays.
struct WorkspaceSettingsContent: View {
    var machines: WorkspaceSettingsMachines
    var scrolls: Bool
    var isWide: Bool
    var done: () -> Void
    var cancel: () -> Void
    var askAgent: () -> Void
    var addFiles: () -> Void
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
/// workspaces; its projects' setups are theirs. A project on several machines shows the copy list of all machines
/// beside the part of the machine shown, or over it in a window too narrow for both; each field's note stands under its
/// name, the ports and variables and what copy and sync do wait behind ⓘ, and a line lacking on some machines says so
/// on its own row, with Send.
struct WorkspaceSettingsView: View {
    @Bindable var form: WorkspaceSettingsForm
    /// The project list in the title, in the window of a folder of several repositories.
    @Bindable var selection: WorkspaceSettingsSelection
    /// The machine list in the title, for a project on two machines or more.
    @Bindable var machines: WorkspaceSettingsMachines
    /// The body scrolls inside a card shorter than its content.
    var scrolls: Bool
    /// A project on several machines shows its two parts side by side: the window holds the wide card.
    var isWide: Bool
    var done: () -> Void
    var cancel: () -> Void
    var askAgent: () -> Void
    var addFiles: () -> Void
    /// This Mac → Project: asks first when `.drakkar/workspace/` has scripts git does not track.
    var moveToProject: () -> Void
    /// Project → This Mac: asks before the file is deleted.
    var moveToThisMac: () -> Void
    /// Reload: drops the edits the repository's file took over from and shows the file.
    var reload: () -> Void
    @Environment(\.settingsFonts) private var fonts
    /// The view under Add file or folder, for its menu to open under it.
    @State private var addAnchor = MenuAnchorBox()
    /// The label of the command field with the keyboard.
    @FocusState private var focusedField: String?
    /// The line of the copy list whose menu a right click opened, lit while it is open.
    @State private var menuRow: WorkspaceCopyRow.ID?

    /// The project lives on several machines: the card splits into the machine's part and all machines'.
    private var isSplit: Bool { machines.showsMachines }

    /// The two parts side by side.
    private var isSideBySide: Bool { isSplit && isWide }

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

    /// The machines the project lives on, in the head of the machine's part, each with its icon.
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
        Group {
            if isSplit {
                stackedParts
            } else {
                VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.bodyInsets.top) {
                    machineFields
                    copyList
                }
                .padding(WorkspaceSettingsMetrics.bodyInsets)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A project on several machines in a window too narrow for the wide card: what all machines share under `ALL
    /// MACHINES`, then over a divider what is the machine's own under `MACHINE` and its select.
    private var stackedParts: some View {
        VStack(alignment: .leading, spacing: 0) {
            allMachinesPart
            Theme.Color.borderDivider.color.frame(height: 1)
            machinePart
        }
    }

    /// A project on several machines in the wide card: `ALL MACHINES` at the left, a divider, `MACHINE` at the right;
    /// a column taller than the card scrolls on its own.
    private var columns: some View {
        HStack(alignment: .top, spacing: 0) {
            scrolling { allMachinesPart }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            Theme.Color.borderDivider.color.frame(width: 1)
            scrolling { machinePart }
                .frame(width: WorkspaceSettingsMetrics.machineColumnWidth, alignment: .topLeading)
        }
    }

    /// What all machines share: the copy list.
    private var allMachinesPart: some View {
        VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.sharedPartSpacing) {
            partHead("ALL MACHINES") { EmptyView() }
            copyList
        }
        .padding(WorkspaceSettingsMetrics.filesPartInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What is the machine's own, under `MACHINE` and its select.
    private var machinePart: some View {
        VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.bodyInsets.top) {
            partHead("MACHINE") { machinePicker }
                // The list opens over the fields under it.
                .zIndex(2)
            machineFields
        }
        .padding(WorkspaceSettingsMetrics.machinePartInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The head of a part: its name in caps as the sidebar's sections have it, a control after it.
    private func partHead(_ name: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text(name)
                .font(fonts.caps)
                .tracking(DesignTokens.Text.labelCaps.kern)
                .foregroundStyle(Theme.Color.textMuted.color)
            control()
            Spacer(minLength: 0)
        }
        .frame(minHeight: WorkspaceSettingsMetrics.partHeadHeight)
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
        if !form.failedTeardowns.isEmpty { failedTeardowns }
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
        if isSplit {
            // The ports and the variables wait behind ⓘ.
            field(
                "Setup",
                note: "runs in each new workspace, not in agent copies",
                text: $form.setup,
                waits: waits(.setup),
                help: .commands
            )
        } else {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                field(
                    "Setup",
                    note: "runs in each new workspace, not in agent copies",
                    text: $form.setup,
                    waits: waits(.setup)
                )
                portsNote
            }
        }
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
        // It is about the commands above.
        if !isSplit { envNote.padding(.top, -WorkspaceSettingsMetrics.envNoteLift) }
        if !form.failedTeardowns.isEmpty { failedTeardowns }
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

    /// `Stored in [Only me | Project]`, Committed / Kept local for the file, and what that means; the line under it
    /// names the machine.
    private var storedIn: some View {
        // On several machines the line is a part's own, as in the rest of the part.
        VStack(
            alignment: .leading,
            spacing: isSplit ? WorkspaceSettingsMetrics.bodyInsets.top : DesignTokens.Space.s6
        ) {
            HStack(spacing: DesignTokens.Space.s10) {
                Text("Stored in").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                SettingsSegmented(
                    options: [
                        SettingsSegment(
                            id: StoredIn.thisMac.rawValue,
                            label: "Only me",
                            isEnabled: !form.isOverridden,
                            hint: "Runs without asking"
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
                // The folder without git has no git to commit its file to.
                if form.isFromRepository, form.place != .folder {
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
            Text(isSplit ? WorkspaceSettingsForm.machineLead + " " + storedInLine : storedInLine)
                .font(isSplit ? fonts.font(DesignTokens.Text.caption) : fonts.small)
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
            folder: form.drakkarFolder,
            name: form.projectName,
            place: form.place,
            machine: machines.showsMachines ? machines.machine?.inSentence : nil
        )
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
        if !form.isOverridden, let commands = form.snapshot.approvable, !form.snapshot.changedScripts.isEmpty {
            SettingsAllowBox(head: WorkspaceSettingsForm.changedScriptsHead, allow: form.allowChangedScripts) {
                ForEach(WorkspaceSettingsForm.allowCommands(commands), id: \.command, content: allowRow)
                AllowBoxCaption(text: WorkspaceSettingsForm.changedScriptsNote(form.snapshot.changedScripts))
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

    /// A field's name and its note: at its right, or on several machines under it as a line of its own.
    @ViewBuilder
    private func header(_ label: String, note: String, help: WorkspaceSettingsHelp? = nil) -> some View {
        if isSplit {
            splitHeader(label, caption: WorkspaceSettingsForm.noteSentence(note), help: help)
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                Spacer(minLength: DesignTokens.Space.s8)
                Text(note)
            }
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
        }
    }

    /// The name of a field on several machines, its ⓘ after it, and its caption under it.
    private func splitHeader(_ label: String, caption: String, help: WorkspaceSettingsHelp?) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            HStack(spacing: DesignTokens.Space.s6) {
                Text(label).font(fonts.small).foregroundStyle(Theme.Color.textBody.color)
                if let help { WorkspaceSettingsHelpButton(help: help, form: form) }
            }
            Text(caption)
                .font(fonts.font(DesignTokens.Text.caption))
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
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
            if let word = form.workWord(entry) {
                HStack(spacing: DesignTokens.Space.s6) {
                    PulsingDot(color: Theme.Color.statusWorking.color, diameter: Metrics.dotMedium)
                    Text(word)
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
        let name = form.place == .folder ? "Files for workspaces" : "Files for workspaces and agent copies"
        return VStack(
            alignment: .leading,
            spacing: isSplit ? WorkspaceSettingsMetrics.sharedPartSpacing : DesignTokens.Space.s6
        ) {
            if isSplit {
                // What copy and sync do waits behind ⓘ.
                splitHeader(name, caption: machinesCopyCaption, help: .copy)
            } else {
                header(name, note: "")
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    copyRow(row)
                    if index < rows.count - 1 || form.canEditCopy {
                        Theme.Color.borderDivider.color.frame(height: 1)
                    }
                }
                if form.canEditCopy {
                    addRow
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
            if !isSplit {
                Text(copyNote)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The note under the copy list of a project on one machine.
    private var copyNote: String {
        form.place == .folder
            ? WorkspaceSettingsForm.folderCopyNote(form.projectName)
            : WorkspaceSettingsForm.copyNote(
                fromRepository: form.snapshot.copyFromRepository,
                copyListFiles: form.snapshot.copyListFiles
            )
    }

    /// The caption under the name of the copy list of a project on several machines.
    private var machinesCopyCaption: String {
        form.place == .folder
            ? WorkspaceSettingsForm.machinesCopyLead
            : WorkspaceSettingsForm.machinesCopyCaption(
                fromRepository: form.snapshot.copyFromRepository,
                copyListFiles: form.snapshot.copyListFiles
            )
    }

    /// Add file or folder: the presets to suggest in a menu under it, else the system's open panel.
    private var addRow: some View {
        Button(action: add) {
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
        .help(WorkspaceSettingsForm.addHint)
        .background(MenuAnchor(box: addAnchor))
    }

    private func add() {
        let suggestions = form.suggestions
        guard !suggestions.isEmpty, let anchor = addAnchor.view, let window = anchor.window else {
            addFiles()
            return
        }
        let form = form
        var entries: [MenuEntry] = [.header("SUGGESTED")]
        for row in suggestions {
            var item = MenuItem(row.title, hint: WorkspaceSettingsForm.suggestionHint) { form.addSuggestion(row) }
            let icon = row.title.hasSuffix("/") ? FileIconContent.folder : FileIconContent(fileName: row.title)
            item.makeLeading = { FileIconView(icon, outlineColor: Theme.Color.textMuted) }
            item.monoTitle = true
            item.tag = row.preset?.agent
            entries.append(.item(item))
        }
        var choose = MenuItem(WorkspaceSettingsForm.chooseFilesTitle, icon: .folderOpen, action: addFiles)
        choose.iconColor = Theme.Color.textMuted
        entries += [.divider, .item(choose)]
        PopupMenu(entries, width: WorkspaceSettingsMetrics.addMenuWidth)
            .show(in: window, anchor: anchor.convert(anchor.bounds, to: nil), placement: .belowLeading)
    }

    /// A line of the copy list, what it lacks and what git sees of it under it; on several machines what it lacks
    /// stands on its own row in the wide card, and a right click opens its menu of Send.
    private func copyRow(_ row: WorkspaceCopyRow) -> some View {
        let absence = machines.absenceText(of: row)
        let absenceUnder = absence != nil && !isSideBySide
        return VStack(spacing: 0) {
            copyLine(row, absence: isSideBySide ? absence : nil)
            if absenceUnder, let absence {
                absenceView(row, text: absence)
                    .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
                    .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
                    .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
            }
            if row.isVisibleToGit { visibleToGitLine(row) }
        }
        .background(menuRow == row.id ? Theme.Color.surfaceSelected.color : Color.clear)
        .overlay {
            if isSplit, row.kind == .line {
                MenuClickArea(label: row.title, passesOtherClicks: true) { window, point in
                    showSendMenu(of: row, in: window, at: point)
                }
            }
        }
    }

    /// What a line some machines of the project lack says of them, with Send.
    ///
    /// `not on dev-1 · Send` for one machine, `not on 2 machines · Send ▾` for several, Send ▾ opening a menu with each
    /// machine and all of them; `not on any machine` without Send when none that answers has it. Send is a link, as an
    /// action on a row of a list is.
    private func absenceView(_ row: WorkspaceCopyRow, text: String) -> some View {
        let font = fonts.font(DesignTokens.Text.caption, size: WorkspaceSettingsMetrics.visibleCaptionSize)
        let machines = machines
        let choices = machines.sendChoices(of: row)?.filter(\.isEnabled) ?? []
        let hint = machines.absenceHint(of: row)
        return HStack(spacing: DesignTokens.Space.s6) {
            Text(text)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(hint ?? "")
            if !choices.isEmpty {
                Text("·").foregroundStyle(Theme.Color.textMuted.color)
                if choices.count == 1, let choice = choices.first {
                    SettingsLink(title: WorkspaceSettingsForm.sendTitle, font: font, hovers: true) {
                        Task { await machines.send(row, to: choice.targets) }
                    }
                    .lineLimit(1)
                    .fixedSize()
                    // Each line's Send says which line it sends.
                    .accessibilityLabel("\(WorkspaceSettingsForm.sendTitle) \(row.title)")
                    .help(choice.hint ?? "")
                } else {
                    SendMenuLink(font: font, choices: choices, hint: hint) { targets in
                        Task { await machines.send(row, to: targets) }
                    }
                    .accessibilityLabel("\(WorkspaceSettingsForm.sendTitle) \(row.title) to…")
                }
            }
            if !isSideBySide { Spacer(minLength: 0) }
        }
        .font(font)
    }

    /// The menu of Send of `row` at `point` of `window`, the row lit while it is open.
    private func showSendMenu(of row: WorkspaceCopyRow, in window: NSWindow, at point: NSPoint) {
        guard let choices = machines.sendChoices(of: row) else { return }
        let machines = machines
        let menuRow = $menuRow
        menuRow.wrappedValue = row.id
        PopupMenu(
            SendMenuLink.entries(choices) { targets in Task { await machines.send(row, to: targets) } },
            width: WorkspaceSettingsMetrics.sendMenuWidth
        )
        .show(in: window, anchor: nil, placement: .at(point)) { menuRow.wrappedValue = nil }
    }

    /// `⚠ Waits for you: git sees it · Ignore on this Mac` under a line an agent saved,
    /// `⚠ Visible to git: new workspaces don't get it · Ignore on this Mac` under the user's own synced one
    /// (``WorkspaceSettingsForm/visibleToGitWarning(_:)``); a link, not a button, so nothing stands out of the
    /// row's columns.
    private func visibleToGitLine(_ row: WorkspaceCopyRow) -> some View {
        let font = fonts.font(DesignTokens.Text.caption, size: WorkspaceSettingsMetrics.visibleCaptionSize)
        let form = form
        return HStack(spacing: DesignTokens.Space.s6) {
            SettingsIcon(data: Icon.warning.pathData)
                .icon(size: WorkspaceSettingsMetrics.visibleIcon, color: Theme.Color.statusWaiting.color)
            Text(WorkspaceSettingsForm.visibleToGitWarning(row))
                .foregroundStyle(Theme.Color.statusWaiting.color)
                .lineLimit(1)
            Text("·").foregroundStyle(Theme.Color.textMuted.color)
            SettingsLink(title: WorkspaceSettingsForm.ignoreTitle, font: font, hovers: true) {
                form.ignoreOnThisMac(row)
            }
            .lineLimit(1)
            .fixedSize()
            .help(WorkspaceSettingsForm.ignoreHint(for: row))
            Spacer(minLength: 0)
        }
        .font(font)
        .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
        .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
        .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
    }

    /// The row of a line: its name, what it lacks right after it in the wide card, its label, `copy | sync`, ×.
    private func copyLine(_ row: WorkspaceCopyRow, absence: String?) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            HStack(spacing: DesignTokens.Space.s10) {
                Text(row.title)
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                // The name gives way first.
                if let absence { absenceView(row, text: absence).fixedSize() }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch row.kind {
            case .scripts:
                rowLabel(
                    "scripts",
                    help:
                        "Drakkar keeps .drakkar/workspace/ out of git and gives every workspace and agent copy its scripts"
                )
                // The labels stand in one column on several machines: this row keeps the room of `copy | sync`.
                if isSplit { modeSlot(row) { EmptyView() } }
            case .line:
                if let preset = row.preset {
                    rowLabel(preset.agent, help: WorkspaceSettingsForm.tagHint(preset))
                } else if !machines.meta(of: row).isEmpty {
                    Text(machines.meta(of: row))
                        .font(fonts.font(DesignTokens.Text.caption))
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(1)
                        .fixedSize()
                }
                modeSlot(row) {
                    if form.canEditCopy {
                        modeSegments(row)
                    } else {
                        Text(row.mode.rawValue)
                            .font(fonts.font(DesignTokens.Text.caption))
                            .foregroundStyle(Theme.Color.textMuted.color)
                            .fixedSize()
                    }
                }
            }
            Group {
                if form.canEditCopy, row.kind == .line {
                    Button {
                        form.removeCopy(row)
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
                    .help(WorkspaceSettingsForm.removeHint(row))
                } else {
                    // The × column stays, so the labels line up with those of rows that have one.
                    Color.clear.frame(width: DesignTokens.Space.s16)
                }
            }
        }
        .padding(WorkspaceSettingsMetrics.copyRowInsets)
        .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
    }

    /// `copy | sync` of a line; sync is greyed out, with why on hover, for a line it cannot be.
    private func modeSegments(_ row: WorkspaceCopyRow) -> some View {
        HStack(spacing: DesignTokens.Space.s2) {
            ForEach(CopyMode.allCases, id: \.self) { mode in
                let isOn = row.mode == mode
                let isEnabled = mode == .copy || row.canSync
                // The mode a line has reads as chosen, even one git does not let it keep.
                let color =
                    isOn ? Theme.Color.textPrimary : isEnabled ? Theme.Color.textMuted : Theme.Color.textDisabled
                Button {
                    form.setMode(mode, of: row)
                } label: {
                    Text(mode.rawValue)
                        .font(fonts.font(DesignTokens.Text.caption))
                        .foregroundStyle(color.color)
                        .padding(.horizontal, WorkspaceSettingsMetrics.modePadding)
                        .frame(height: WorkspaceSettingsMetrics.modeHeight)
                        .background(
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                                .fill(isOn ? Theme.Color.surfacePressed.color : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                // Not `.disabled`: a greyed-out sync still says on hover why it is.
                .settingsButtonStyle(enabled: isEnabled && !isOn)
                .help(
                    isEnabled ? WorkspaceSettingsForm.modeHint(mode) : WorkspaceSettingsForm.cannotSyncHint(row.title)
                )
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(WorkspaceSettingsMetrics.modeInset)
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderDivider.color)
        )
        .fixedSize()
    }

    /// The place of `copy | sync` in a row: on several machines as wide as the control in every row, so the labels
    /// before it stand in one column.
    @ViewBuilder
    private func modeSlot(_ row: WorkspaceCopyRow, @ViewBuilder content: () -> some View) -> some View {
        if isSplit {
            ZStack(alignment: .trailing) {
                modeSegments(row).hidden().accessibilityHidden(true)
                content()
            }
        } else {
            content()
        }
    }

    /// The grey label of a line: the agent that reads a preset, `scripts` of `.drakkar/workspace/`; a tag on one
    /// machine, plain as `folder` is on several.
    @ViewBuilder
    private func rowLabel(_ text: String, help: String) -> some View {
        let label = Text(text)
            .font(fonts.font(DesignTokens.Text.caption))
            .foregroundStyle(Theme.Color.textMuted.color)
            .lineLimit(1)
            .fixedSize()
        if isSplit {
            label.help(help)
        } else {
            label
                .padding(.horizontal, WorkspaceSettingsMetrics.agentLabelPadding)
                .frame(height: WorkspaceSettingsMetrics.agentLabelHeight)
                .background(
                    RoundedRectangle(cornerRadius: WorkspaceSettingsMetrics.agentLabelRadius)
                        .fill(Theme.Color.borderDivider.color)
                )
                .help(help)
        }
    }

    /// The block of ports each workspace gets, read-only under Setup.
    private var portsNote: some View {
        let mono = fonts.font(DesignTokens.Text.monoSmall, size: DesignTokens.Text.caption.size)
        let port = Text("$PORT").font(mono).foregroundStyle(Theme.Color.textBody.color)
        let base = Text("$DRAKKAR_PORT_BASE").font(mono).foregroundStyle(Theme.Color.textBody.color)
        let last = Text("$DRAKKAR_PORT_BASE+9").font(mono).foregroundStyle(Theme.Color.textBody.color)
        // In a workspace of a folder each project has its own ten, by its place in the folder.
        let owner = if case .member = form.place { "Each project of a workspace" } else { "Each workspace" }
        return HStack(spacing: DesignTokens.Space.s6) {
            SettingsIcon(data: Icon.info.pathData)
                .icon(size: WorkspaceSettingsMetrics.portsIcon, color: Theme.Color.textMuted.color)
            Text("\(owner) gets 10 ports: \(port), \(base)…\(last)")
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
        let names = Text(
            "Setup, full setup and teardown get \(name) (ws-4), \(index) (4) and \(key) (ws_4) for database names; ports come from \(base)."
        )
        guard case .member(let folder) = form.place else {
            // Ports come from the workspace's block (the line under Setup), not from its number.
            return
                names
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        let subfolder = Text("\(form.projectName)/").font(mono).foregroundStyle(Theme.Color.textBody.color)
        let projects = Text("$DRAKKAR_PROJECTS").font(mono).foregroundStyle(Theme.Color.textBody.color)
        return Text(
            "\(names) In a workspace of \(folder) they run in its \(subfolder) folder; \(projects) lists the projects in it."
        )
        .font(fonts.small)
        .foregroundStyle(Theme.Color.textMuted.color)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Language servers

    /// `Language servers: allowed · Revoke`, the machine's own, only once the user answered Start.
    private var languageServersLine: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            Text("Language servers:").foregroundStyle(Theme.Color.textMuted.color)
            Text("allowed").foregroundStyle(Theme.Color.textPrimary.color)
            Text("·").foregroundStyle(Theme.Color.textMuted.color)
            Button(action: form.revokeLanguageServers) {
                Text("Revoke").foregroundStyle(Theme.Color.accentText.color)
            }
            .settingsButtonStyle()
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

    private var askAgentButton: some View {
        let agent = AgentKind.defaultAgent
        return Button(action: askAgent) {
            HStack(spacing: DesignTokens.Space.s6) {
                Text("Ask")
                Text.agentMark(agent, font: fonts.nsFont(DesignTokens.Text.body, size: SettingsMetrics.fieldFont))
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

/// The help behind an ⓘ of the card of a project on several machines.
enum WorkspaceSettingsHelp {
    /// Beside Setup: the ports each workspace gets and the variables the commands get.
    case commands
    /// Beside the copy list: what copy and sync do.
    case copy

    /// The ⓘ's tooltip, and what VoiceOver reads it and its help as.
    var title: String {
        switch self {
        case .commands: WorkspaceSettingsForm.commandsHelpTitle
        case .copy: WorkspaceSettingsForm.copyHelpTitle
        }
    }

    /// The paragraphs of the help for what `form` shows.
    @MainActor
    func paragraphs(_ form: WorkspaceSettingsForm) -> [String] {
        switch self {
        case .commands: WorkspaceSettingsForm.commandsHelp(place: form.place, name: form.projectName)
        case .copy:
            form.place == .folder
                ? [WorkspaceSettingsForm.folderCopyNote(form.projectName)] : WorkspaceSettingsForm.copyHelp
        }
    }
}

/// ⓘ after a field's name: a click shows its help under it; it stays lit while the help is open.
private struct WorkspaceSettingsHelpButton: View {
    var help: WorkspaceSettingsHelp
    var form: WorkspaceSettingsForm
    @State private var anchor = MenuAnchorBox()
    @State private var isOpen = false

    var body: some View {
        SettingsIconButton(
            icon: .info,
            name: help.title,
            side: WorkspaceSettingsMetrics.infoSide,
            iconSize: WorkspaceSettingsMetrics.portsIcon,
            isLit: isOpen,
            action: show
        )
        .background(MenuAnchor(box: anchor))
    }

    private func show() {
        guard let view = anchor.view, let window = view.window else { return }
        // It stays inside the card, the view the window's overlay host holds.
        var card: NSView = view
        while let parent = card.superview, !(parent is OverlayHost) { card = parent }
        let isOpen = $isOpen
        isOpen.wrappedValue = true
        InfoPopover(title: help.title, paragraphs: help.paragraphs(form), width: WorkspaceSettingsMetrics.infoWidth)
            .show(
                in: window,
                under: view.convert(view.bounds, to: nil),
                inside: card.convert(card.bounds, to: nil)
            ) { isOpen.wrappedValue = false }
    }
}

/// `Send ▾` beside a line several machines lack: its menu sends it to each of them, or to all.
struct SendMenuLink: View {
    var font: Font
    /// The items of the menu, each sending.
    var choices: [CopySendChoice]
    /// The tooltip: `Not on dev-1, nas`.
    var hint: String?
    var send: ([Int]) -> Void
    @State private var anchor = MenuAnchorBox()

    var body: some View {
        SettingsLink(
            title: WorkspaceSettingsForm.sendTitle,
            font: font,
            hovers: true,
            chevron: WorkspaceSettingsMetrics.sendChevron,
            action: open
        )
        .lineLimit(1)
        .fixedSize()
        .help(hint ?? "")
        .background(MenuAnchor(box: anchor))
    }

    private func open() {
        guard let view = anchor.view, let window = view.window else { return }
        PopupMenu(Self.entries(choices, send: send), width: WorkspaceSettingsMetrics.sendMenuWidth)
            .show(in: window, anchor: view.convert(view.bounds, to: nil), placement: .belowLeading)
    }

    /// The menu of Send: an item per choice, the one to all of them under a divider; a grey one with its reason at
    /// its right.
    static func entries(_ choices: [CopySendChoice], send: @escaping ([Int]) -> Void) -> [MenuEntry] {
        choices.flatMap { choice -> [MenuEntry] in
            var item = MenuItem(choice.title, hint: choice.hint) { send(choice.targets) }
            item.isEnabled = choice.isEnabled
            item.note = choice.note
            return choice.targets.count > 1 ? [.divider, .item(item)] : [.item(item)]
        }
    }
}
