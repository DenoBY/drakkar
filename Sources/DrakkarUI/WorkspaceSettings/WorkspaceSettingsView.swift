import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of Workspace settings: a 470-wide card, title row 44 tall, fields of a part 14 apart, Committed select
/// 120×26, fields `padding: 7px 10px` with 19-point lines, copy rows 28 tall; its mode segments 18 tall in a 1-point
/// inset track.
///
/// The card is 880 wide in two columns, FILES and COMMANDS 340 wide, while the window holds it.
package enum WorkspaceSettingsMetrics {
    static let width = Scale.length(470)
    /// The wide card: the copy list at the left, a divider, the column of the machine's settings at the right.
    static let wideWidth = Scale.length(880)
    static let machineColumnWidth = Scale.length(340)
    static let titleHeight = Scale.length(44)
    /// Between the fields of a part.
    static let fieldGap = Scale.length(14)
    static let footerPadding = Scale.length(14)
    static let sharingWidth = Scale.length(120)
    static let sharingHeight = Scale.length(26)
    static let fieldInsets = EdgeInsets(
        top: Scale.length(7),
        leading: DesignTokens.Space.s10,
        bottom: Scale.length(7),
        trailing: DesignTokens.Space.s10
    )
    static let fieldLine = Scale.length(19)
    /// Setup, full setup and teardown start one line tall and grow with their text.
    static let fieldMinHeight: CGFloat = DesignTokens.Space.s28
    static let copyRowHeight: CGFloat = DesignTokens.Space.s28
    static let copyRowInsets = EdgeInsets(
        top: Scale.length(0),
        leading: DesignTokens.Space.s10,
        bottom: Scale.length(0),
        trailing: DesignTokens.Space.s8
    )
    static let copyClose: CGFloat = 11
    /// The warning under a synced line git sees: `padding: 0 8px 7px 10px`, a 13-point icon.
    static let visibleBottom = Scale.length(7)
    static let visibleIcon: CGFloat = 13
    static let visibleCaptionSize = DesignTokens.Text.hint.size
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
    /// The parts of the card: the machine's settings, `padding: 12px 16px 16px`, under `MACHINE` with the select on
    /// several machines; the copy list 10 under `ALL MACHINES` there; each head 28 tall.
    static let machinePartInsets = EdgeInsets(
        top: DesignTokens.Space.s12,
        leading: DesignTokens.Space.s16,
        bottom: DesignTokens.Space.s16,
        trailing: DesignTokens.Space.s16
    )
    static let sharedPartSpacing: CGFloat = DesignTokens.Space.s10
    static let partHeadHeight: CGFloat = DesignTokens.Space.s28
    /// The copy list in its column or over the machine's settings: `padding: 12px 16px 16px`.
    static let filesPartInsets = EdgeInsets(
        top: DesignTokens.Space.s12,
        leading: DesignTokens.Space.s16,
        bottom: DesignTokens.Space.s16,
        trailing: DesignTokens.Space.s16
    )
    /// ⓘ beside a field's name: a 16 square, its help 320 wide.
    static let infoSide: CGFloat = DesignTokens.Space.s16
    static let infoWidth = Scale.length(320)
    /// The menu of Send of a line, and the chevron of Send ▾ that opens it.
    static let sendMenuWidth = Scale.length(240)
    /// The widest it grows to show an item whole with the note at its right: `nothing to share`.
    static let sendMenuMaxWidth = Scale.length(360)
    /// A press moves this far before a line follows the pointer; its copy stands this far right of the pointer.
    static let dragThreshold: CGFloat = 4
    static let ghostOffset: CGFloat = DesignTokens.Space.s10
    /// A line inside the folder of another line stands this far in under it, as the Files tree's steps.
    package static let treeIndent = FilesMetrics.treeIndent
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
    /// The line of the copy list whose menu a right click opened, lit while it is open.
    @State private var menuRow: WorkspaceCopyRow.ID?
    /// The line being dragged to the other group, while it is.
    @State private var drag: CopyDrag?
    /// The cursor pushed while a line is dragged: the closed hand, or not allowed over a group it cannot go to.
    @State private var dragCursor: NSCursor?
    /// The boxes of the shared lines and of the machine's own, in ``filesSpace``.
    @State private var sharedBox: CGRect = .zero
    @State private var ownBox: CGRect = .zero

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

    /// The files for workspaces and agent copies under `FILES`: on several machines those on every machine, then
    /// those only on the machine picked.
    private var filesPart: some View {
        VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.sharedPartSpacing) {
            partHead("FILES") { EmptyView() }
            copyList
        }
        .padding(WorkspaceSettingsMetrics.filesPartInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(.named(Self.filesSpace))
        .overlay(alignment: .topLeading) { dragGhost }
        // Gone mid-drag, the card hears no end of it: the cursor and the held line go with it.
        .onDisappear { endDrag() }
    }

    /// Where the machine's settings are, its commands and its language servers, under `COMMANDS`.
    private var commandsPart: some View {
        VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.fieldGap) {
            partHead("COMMANDS") { EmptyView() }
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
        // The line is a part's own, as in the rest of the part.
        VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.fieldGap) {
            HStack(spacing: DesignTokens.Space.s10) {
                Text("Stored in").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color).fixedSize()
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
                .font(fonts.font(DesignTokens.Text.caption))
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

    /// A field's name, its ⓘ after it, and its note under it as a line of its own.
    private func header(_ label: String, note: String, help: WorkspaceSettingsHelp? = nil) -> some View {
        header(label, caption: WorkspaceSettingsForm.noteSentence(note), help: help)
    }

    /// A field's name, its ⓘ after it, and its caption under it; no line for an empty caption.
    private func header(_ label: String, caption: String, help: WorkspaceSettingsHelp?) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            HStack(spacing: DesignTokens.Space.s6) {
                Text(label).font(fonts.small).foregroundStyle(Theme.Color.textBody.color)
                if let help { WorkspaceSettingsHelpButton(help: help, form: form) }
            }
            if !caption.isEmpty {
                Text(caption)
                    .font(fonts.font(DesignTokens.Text.caption))
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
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

    /// The files: on several machines those kept the same everywhere, then those only on the machine picked; on one
    /// machine one list.
    @ViewBuilder
    private var copyList: some View {
        if isSplit {
            VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.sharedPartSpacing) {
                // What copy, sync and the shared files do waits behind ⓘ.
                header(
                    WorkspaceSettingsForm.sharedGroupTitle,
                    caption: WorkspaceSettingsForm.sharedGroupCaption,
                    help: .sharedCopy
                )
                copyBox(form.sharedRows, shared: true)
                header(WorkspaceSettingsForm.ownGroupTitle(machineName), caption: ownCaption, help: nil)
                    .padding(.top, DesignTokens.Space.s6)
                copyBox(form.ownRows, shared: false)
            }
        } else {
            VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.sharedPartSpacing) {
                // What copy and sync do waits behind ⓘ.
                header(
                    form.place == .folder ? "Files for workspaces" : "Files for workspaces and agent copies",
                    caption: copyCaption,
                    help: .copy
                )
                copyBox(form.copyRows, shared: false)
            }
        }
    }

    /// The machine picked, as the head of its own files names it.
    private var machineName: String {
        machines.machine?.name ?? "this machine"
    }

    /// One group of lines in its box, with Add file or folder at its end; the box a dragged line would go to is lit.
    private func copyBox(_ rows: [WorkspaceCopyRow], shared: Bool) -> some View {
        let canAdd = shared ? form.canEditShared : form.canEditCopy
        let isDropTarget = drag.map { $0.row.isShared != shared && $0.target == shared && $0.canDrop } ?? false
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                copyRow(row)
                if index < rows.count - 1 ? WorkspaceSettingsForm.partsFromNext(index, of: rows) : canAdd {
                    Theme.Color.borderDivider.color.frame(height: 1)
                }
            }
            if shared, rows.isEmpty {
                Text(WorkspaceSettingsForm.emptySharedHint)
                    .font(fonts.font(DesignTokens.Text.caption, size: WorkspaceSettingsMetrics.visibleCaptionSize))
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
                    .padding(.vertical, DesignTokens.Space.s8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canAdd { Theme.Color.borderDivider.color.frame(height: 1) }
            }
            if canAdd {
                addRow(shared: shared)
            } else if rows.isEmpty, !shared {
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
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .strokeBorder((isDropTarget ? Theme.Color.accent : Theme.Color.borderControl).color)
        )
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm))
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(Self.filesSpace))
        } action: { frame in
            if shared { sharedBox = frame } else { ownBox = frame }
        }
    }

    /// The caption under the name of the copy list on one machine: where the list comes from.
    private var copyCaption: String {
        if form.place == .folder { return "" }
        return WorkspaceSettingsForm.copySource(
            fromRepository: form.snapshot.copyFromRepository,
            copyListFiles: form.snapshot.copyListFiles
        )
    }

    /// The caption under the head of the files only on the machine picked: who gets them, then where the list comes
    /// from.
    private var ownCaption: String {
        WorkspaceSettingsForm.ownGroupCaption(
            machines.machine?.inSentence ?? "this machine",
            fromRepository: form.snapshot.copyFromRepository,
            copyListFiles: form.place == .folder ? [] : form.snapshot.copyListFiles
        )
    }

    /// Add file or folder of a group: what it suggests in a menu under it, else the system's open panel.
    private func addRow(shared: Bool) -> some View {
        AddCopyRow(shared: shared) { anchor in add(shared: shared, at: anchor) }
    }

    private func add(shared: Bool, at anchor: NSView?) {
        // On one machine the agent's suggestion of the shared files goes there too: the list is one.
        let common = shared || !isSplit ? machines.sharedSuggestions : []
        let own = shared ? [] : form.suggestions
        guard !common.isEmpty || !own.isEmpty, let anchor, let window = anchor.window else {
            addFiles(shared)
            return
        }
        let form = form
        var entries: [MenuEntry] = [.header("SUGGESTED")]
        for (row, toShared) in common.map({ ($0, true) }) + own.map({ ($0, false) }) {
            let hint = toShared ? WorkspaceSettingsForm.sharedSuggestionHint : WorkspaceSettingsForm.suggestionHint
            var item = MenuItem(row.title, hint: hint) {
                if toShared { form.sharePart(row.pattern) } else { form.addSuggestion(row) }
            }
            let icon = row.title.hasSuffix("/") ? FileIconContent.folder : FileIconContent(fileName: row.title)
            item.makeLeading = { FileIconView(icon, outlineColor: Theme.Color.textMuted) }
            item.monoTitle = true
            item.tag = row.preset?.agent
            entries.append(.item(item))
        }
        var choose = MenuItem(WorkspaceSettingsForm.chooseFilesTitle, icon: .folderOpen) { addFiles(shared) }
        choose.iconColor = Theme.Color.textMuted
        entries += [.divider, .item(choose)]
        PopupMenu(entries, width: WorkspaceSettingsMetrics.addMenuWidth)
            .show(in: window, anchor: anchor.convert(anchor.bounds, to: nil), placement: .belowLeading)
    }

    /// A line of the copy list, where a shared one stands under it in a narrow card, what of an agent's settings folder
    /// is left to share and what git sees of it; a right click opens its menu on several machines, and a press that
    /// moves takes it to the other group.
    private func copyRow(_ row: WorkspaceCopyRow) -> some View {
        let status = machines.statusText(of: row)
        let statusUnder = status != nil && !isSideBySide
        return VStack(spacing: 0) {
            copyLine(row, status: isSideBySide ? status : nil)
            if statusUnder, let status {
                statusView(row, text: status)
                    .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
                    .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
                    .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
            }
            if let parts = machines.partsToShare(of: row) {
                sharePartsLine(row, parts)
            } else if let own = machines.nothingToShare(of: row) {
                nothingToShareLine(own)
            }
            if row.isVisibleToGit { visibleToGitLine(row) }
            if row.isAsked { askedLine(row) }
        }
        .background(menuRow == row.id ? Theme.Color.surfaceSelected.color : Color.clear)
        .overlay {
            if isSplit, form.canMove(row) || machines.sendChoices(of: row) != nil {
                MenuClickArea(label: row.title, passesOtherClicks: true) { window, point in
                    showRowMenu(of: row, in: window, at: point)
                }
            }
        }
        .opacity(drag?.row.id == row.id ? PaneDragMetrics.fadedAlpha : 1)
    }

    /// What a shared line says of the machines: `syncing to HardBox`, `HardBox offline · will sync`, `changed on this
    /// Mac and HardBox · Choose`, Choose asking which version every machine keeps.
    private func statusView(_ row: WorkspaceCopyRow, text: String) -> some View {
        let font = fonts.font(DesignTokens.Text.caption, size: WorkspaceSettingsMetrics.visibleCaptionSize)
        let isConflict = !machines.conflictSides(of: row).isEmpty
        let machines = machines
        return HStack(spacing: DesignTokens.Space.s6) {
            Text(text)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(WorkspaceSettingsForm.statusHint(of: machines.syncStatus(of: row)) ?? "")
            if isConflict {
                Text("·").foregroundStyle(Theme.Color.textMuted.color)
                SettingsLink(title: WorkspaceSettingsForm.chooseTitle, font: font, hovers: true) {
                    machines.askToChoose(row)
                }
                .lineLimit(1)
                .fixedSize()
                .help(WorkspaceSettingsForm.chooseHint)
                .accessibilityLabel("\(WorkspaceSettingsForm.chooseTitle) \(row.title)")
            }
            if !isSideBySide { Spacer(minLength: 0) }
        }
        .font(font)
    }

    /// The note and the link under `.claude/` of the machine's own files.
    ///
    /// `Includes settings.local.json, each machine's own`, and under it `Share skills, agents and commands with all
    /// machines`, which opens Share parts of `.claude/`. Each wraps rather than cut short: on one line the note lost
    /// its end to the link.
    private func sharePartsLine(_ row: WorkspaceCopyRow, _ parts: [SharePart]) -> some View {
        let font = fonts.font(DesignTokens.Text.caption, size: WorkspaceSettingsMetrics.visibleCaptionSize)
        let form = form
        let machines = machines
        return VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            Text(WorkspaceSettingsForm.includesOwnNote(form.ownFiles(inside: row)))
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            SettingsLink(title: WorkspaceSettingsForm.sharePartsLink(parts.map(\.name)), font: font, hovers: true) {
                machines.askToShare(row)
            }
            .fixedSize(horizontal: false, vertical: true)
            .help(WorkspaceSettingsForm.sharePartsHint(row.title))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(font)
        .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
        .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
        .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
    }

    /// `Nothing to share yet: settings.local.json and worktrees/ stay on each machine.` under `.claude/` of the
    /// machine's own files, when all that lies in it is each machine's own.
    private func nothingToShareLine(_ own: [String]) -> some View {
        Text(WorkspaceSettingsForm.nothingToShareNote(own))
            .font(fonts.font(DesignTokens.Text.caption, size: WorkspaceSettingsMetrics.visibleCaptionSize))
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
            .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
            .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
    }

    /// The menu of `row` at `point` of `window`, the row lit while it is open: Choose… and Keep on this machine only for
    /// a shared line; Send to each other machine and Share with all machines for one of the machine's
    /// own.
    private func showRowMenu(of row: WorkspaceCopyRow, in window: NSWindow, at point: NSPoint) {
        let machines = machines
        let form = form
        var entries: [MenuEntry] = []
        if row.isShared {
            if !machines.conflictSides(of: row).isEmpty {
                let choose = MenuItem(WorkspaceSettingsForm.chooseItemTitle, hint: WorkspaceSettingsForm.chooseHint) {
                    machines.askToChoose(row)
                }
                entries.append(.item(choose))
            }
            var keep = MenuItem(
                WorkspaceSettingsForm.keepOwnTitle,
                hint: WorkspaceSettingsForm.keepOwnHint(machineName)
            ) {
                form.move(row, shared: false)
            }
            keep.isEnabled = form.canMove(row)
            if !entries.isEmpty { entries.append(.divider) }
            entries.append(.item(keep))
        } else {
            let choices = machines.sendChoices(of: row) ?? []
            entries += SendMenuLink.entries(choices) { targets in Task { await machines.send(row, to: targets) } }
            var share: MenuItem
            if let folder = form.settingsFolder(of: row) {
                // The folder stays this machine's own: what lies in it goes to the files on every machine.
                let title = WorkspaceSettingsForm.sharePartsItemTitle
                share = MenuItem(title, hint: WorkspaceSettingsForm.sharePartsItemHint) { machines.askToShare(row) }
                let parts = machines.partChoices(of: folder)
                share.isEnabled = parts.contains { !$0.isShared }
                if !parts.isEmpty, !share.isEnabled { share.note = WorkspaceSettingsForm.allPartsSharedNote }
                if let own = machines.nothingToShare(of: row) {
                    share.note = WorkspaceSettingsForm.nothingToShareItemNote
                    share.hint = WorkspaceSettingsForm.nothingToShareNote(own)
                }
            } else {
                share = MenuItem(WorkspaceSettingsForm.shareTitle, hint: WorkspaceSettingsForm.shareHint) {
                    machines.askToShare(row)
                }
                share.isEnabled = form.canShare(row)
                if let own = form.machineOwn(row) {
                    share.note = WorkspaceSettingsForm.machineOwnItemNote
                    share.hint = WorkspaceSettingsForm.machineOwnHint(own, isFolder: row.namesFolder, path: row.pattern)
                }
            }
            if !entries.isEmpty { entries.append(.divider) }
            entries.append(.item(share))
        }
        let menuRow = $menuRow
        menuRow.wrappedValue = row.id
        let items = entries.compactMap { entry -> MenuItem? in if case .item(let item) = entry { item } else { nil } }
        let width = PopupMenu.width(
            fitting: items,
            in: WorkspaceSettingsMetrics.sendMenuWidth...WorkspaceSettingsMetrics.sendMenuMaxWidth
        )
        PopupMenu(entries, width: width)
            .show(in: window, anchor: nil, placement: .at(point)) { menuRow.wrappedValue = nil }
    }

    // MARK: - Drag between the groups

    /// The coordinate space of the files' part, where a drag and the groups' boxes are measured.
    nonisolated static let filesSpace = "workspace-settings-files"

    /// A press that moved on the name of `row`: a line follows the pointer to the other group.
    private func dragGesture(of row: WorkspaceCopyRow) -> some Gesture {
        DragGesture(minimumDistance: WorkspaceSettingsMetrics.dragThreshold, coordinateSpace: .named(Self.filesSpace))
            .onChanged { value in
                guard isSplit, form.canMove(row) else { return }
                let target: Bool? =
                    sharedBox.contains(value.location) ? true : ownBox.contains(value.location) ? false : nil
                let canDrop = machines.canDrop(row)
                // The closed hand while a line is held, as macOS shows a drag; not allowed over the other group when
                // a drop there would do nothing.
                showDragCursor(target == !row.isShared && !canDrop ? .operationNotAllowed : .closedHand)
                drag = CopyDrag(row: row, point: value.location, target: target, canDrop: canDrop)
            }
            .onEnded { value in
                defer { endDrag() }
                guard isSplit, form.canMove(row), machines.canDrop(row) else { return }
                if !row.isShared, sharedBox.contains(value.location) {
                    machines.askToShare(row)
                } else if row.isShared, ownBox.contains(value.location) {
                    form.move(row, shared: false)
                }
            }
    }

    /// Shows `cursor` while a line is dragged in place of the one pushed before; `nil` takes it off.
    private func showDragCursor(_ cursor: NSCursor?) {
        guard cursor !== dragCursor else { return }
        if dragCursor != nil { NSCursor.pop() }
        cursor?.push()
        dragCursor = cursor
    }

    /// Ends a drag of a line: its cursor goes, and the line stands where it was.
    private func endDrag() {
        showDragCursor(nil)
        drag = nil
    }

    /// The copy of the dragged line under the pointer, as a pane's while it is dragged.
    @ViewBuilder
    private var dragGhost: some View {
        if let drag {
            Text(drag.row.shownName)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .lineLimit(1)
                .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
                .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.dragGhostFill.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .strokeBorder(Theme.Color.dragGhostBorder.color)
                )
                .fixedSize()
                .position(x: drag.point.x + WorkspaceSettingsMetrics.ghostOffset, y: drag.point.y)
                .allowsHitTesting(false)
        }
    }

    /// `⚠ Waits for you: git sees it · Ignore on this Mac` under a line an agent saved,
    /// `⚠ Visible to git: new workspaces don't get it · Ignore on this Mac` under the user's own synced one
    /// (``WorkspaceSettingsForm/visibleToGitWarning(_:)``), `Ignore everywhere` or `Ignore on HardBox` on several
    /// machines (``WorkspaceSettingsMachines/ignoreTitle(for:)``); a link, not a button, so nothing stands out of
    /// the row's columns.
    private func visibleToGitLine(_ row: WorkspaceCopyRow) -> some View {
        let font = fonts.font(DesignTokens.Text.caption, size: WorkspaceSettingsMetrics.visibleCaptionSize)
        let machines = machines
        return HStack(spacing: DesignTokens.Space.s6) {
            SettingsIcon(data: Icon.warning.pathData)
                .icon(size: WorkspaceSettingsMetrics.visibleIcon, color: Theme.Color.statusWaiting.color)
            Text(WorkspaceSettingsForm.visibleToGitWarning(row))
                .foregroundStyle(Theme.Color.statusWaiting.color)
                .lineLimit(1)
            Text("·").foregroundStyle(Theme.Color.textMuted.color)
            SettingsLink(title: machines.ignoreTitle(for: row), font: font, hovers: true) {
                Task { await machines.ignore(row) }
            }
            .lineLimit(1)
            .fixedSize()
            .help(machines.ignoreHint(for: row))
            Spacer(minLength: 0)
        }
        .font(font)
        .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
        .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
        .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
    }

    /// `⚠ Waits for you: the agent asks to share it · Allow` under a line an agent asked every machine to keep the same,
    /// as under the lines an agent saved that wait (``visibleToGitLine(_:)``).
    private func askedLine(_ row: WorkspaceCopyRow) -> some View {
        let font = fonts.font(DesignTokens.Text.caption, size: WorkspaceSettingsMetrics.visibleCaptionSize)
        let form = form
        return HStack(spacing: DesignTokens.Space.s6) {
            SettingsIcon(data: Icon.warning.pathData)
                .icon(size: WorkspaceSettingsMetrics.visibleIcon, color: Theme.Color.statusWaiting.color)
            Text(WorkspaceSettingsForm.askedWarning)
                .foregroundStyle(Theme.Color.statusWaiting.color)
                .lineLimit(1)
            // While the project's file took over, the shared lines cannot change here: Allow would do nothing.
            if form.canEditShared {
                Text("·").foregroundStyle(Theme.Color.textMuted.color)
                SettingsLink(title: WorkspaceSettingsForm.allowSharedTitle, font: font, hovers: true) {
                    form.allowShared(row)
                }
                .lineLimit(1)
                .fixedSize()
                .help(WorkspaceSettingsForm.allowSharedHint)
                .accessibilityLabel("\(WorkspaceSettingsForm.allowSharedTitle) \(row.title)")
            }
            Spacer(minLength: 0)
        }
        .font(font)
        .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
        .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
        .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
    }

    /// The row of a line: its name, where a shared one stands right after it in the wide card, its label,
    /// `copy | sync`, ×.
    private func copyLine(_ row: WorkspaceCopyRow, status: String?) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            HStack(spacing: DesignTokens.Space.s10) {
                Text(row.shownName)
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(nameHint(of: row))
                // The name gives way first.
                if let status { statusView(row, text: status).fixedSize() }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(dragGesture(of: row))
            switch row.kind {
            case .scripts:
                rowLabel(
                    "scripts",
                    help:
                        "Drakkar keeps .drakkar/workspace/ out of git and gives every workspace and agent copy its scripts"
                )
                // The labels stand in one column: this row keeps the room of `copy | sync`.
                modeSlot(row) { EmptyView() }
            case .line:
                if let preset = row.preset {
                    rowLabel(preset.agent, help: WorkspaceSettingsForm.tagHint(preset))
                } else if !row.meta.isEmpty {
                    Text(row.meta)
                        .font(fonts.font(DesignTokens.Text.caption))
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(1)
                        .fixedSize()
                }
                modeSlot(row) {
                    if form.canEdit(row) {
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
                if form.canEdit(row) || row.isAsked, row.kind == .line {
                    Button {
                        if row.isAsked { form.dismissShared(row) } else { form.removeCopy(row) }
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
        // A line inside another's folder stands a step in per level; its label, modes and × stay in their columns.
        .padding(.leading, WorkspaceSettingsMetrics.treeIndent * CGFloat(row.depth))
        .padding(WorkspaceSettingsMetrics.copyRowInsets)
        .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
    }

    /// The tooltip of a line's name: why each machine keeps it its own, else under its folder the whole path, and
    /// where a shared one is the same.
    private func nameHint(of row: WorkspaceCopyRow) -> String {
        switch isSplit && !row.isShared ? form.machineOwn(row) : nil {
        // The settings folder whole says under it what of it is the machine's own.
        case .settingsFolder?, nil: break
        case let own?: return WorkspaceSettingsForm.machineOwnHint(own, isFolder: row.namesFolder, path: row.pattern)
        }
        let same = machines.sameHint(of: row)
        guard row.depth > 0 else { return same ?? "" }
        return same.map { "\(row.title)\n\($0)" } ?? row.title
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

    /// The place of `copy | sync` in a row: as wide as the control in every row, so the labels before it stand in
    /// one column.
    private func modeSlot(_ row: WorkspaceCopyRow, @ViewBuilder content: () -> some View) -> some View {
        ZStack(alignment: .trailing) {
            modeSegments(row).hidden().accessibilityHidden(true)
            content()
        }
    }

    /// The grey label of a line: the agent that reads a preset, `scripts` of `.drakkar/workspace/`, plain as `folder`
    /// is.
    private func rowLabel(_ text: String, help: String) -> some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.caption))
            .foregroundStyle(Theme.Color.textMuted.color)
            .lineLimit(1)
            .fixedSize()
            .help(help)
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
                .foregroundStyle(Theme.Color.onAccent.color)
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

/// The help behind an ⓘ beside a field's name.
enum WorkspaceSettingsHelp {
    /// Beside Setup: the ports each workspace gets and the variables the commands get.
    case commands
    /// Beside the copy list: what copy and sync do.
    case copy
    /// Beside the files on every machine: what copy and sync do, and how those files stay the same.
    case sharedCopy

    /// What VoiceOver reads the ⓘ and its help as.
    var title: String {
        switch self {
        case .commands: WorkspaceSettingsForm.commandsHelpTitle
        case .copy, .sharedCopy: WorkspaceSettingsForm.copyHelpTitle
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
        case .sharedCopy:
            (form.place == .folder
                ? [WorkspaceSettingsForm.folderCopyNote(form.projectName)] : WorkspaceSettingsForm.copyHelp)
                + [WorkspaceSettingsForm.sharedHelp]
        }
    }
}

/// ⓘ after a field's name: the pointer resting on it shows its help under it, a click keeps the help; it stays lit
/// while the help is shown.
private struct WorkspaceSettingsHelpButton: View {
    var help: WorkspaceSettingsHelp
    var form: WorkspaceSettingsForm
    @State private var trigger = InfoPopoverTrigger()

    var body: some View {
        SettingsIconButton(
            icon: .info,
            name: help.title,
            side: WorkspaceSettingsMetrics.infoSide,
            iconSize: WorkspaceSettingsMetrics.portsIcon,
            isLit: trigger.isOpen,
            hasTooltip: false,
            action: trigger.click
        )
        .background(InfoAnchor(trigger: trigger, name: help.title, popover: popover))
    }

    private func popover() -> InfoPopover {
        InfoPopover(title: help.title, paragraphs: help.paragraphs(form), width: WorkspaceSettingsMetrics.infoWidth)
    }
}

/// The line being dragged to the other group of the files.
struct CopyDrag: Equatable {
    var row: WorkspaceCopyRow
    /// The pointer, in ``WorkspaceSettingsView/filesSpace``.
    var point: CGPoint
    /// The group a drop now goes to: true for the shared lines, false for the machine's own, `nil` for neither.
    var target: Bool?
    /// True when a drop on the other group does something (``WorkspaceSettingsMachines/canDrop(_:)``): only then it
    /// is lit.
    var canDrop = true
}

/// Add file or folder at the end of a group of the files, its menu opening under it.
private struct AddCopyRow: View {
    var shared: Bool
    var open: (NSView?) -> Void
    @Environment(\.settingsFonts) private var fonts
    @State private var anchor = MenuAnchorBox()

    var body: some View {
        Button {
            open(anchor.view)
        } label: {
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
        .help(shared ? WorkspaceSettingsForm.addSharedHint : WorkspaceSettingsForm.addHint)
        .accessibilityLabel(shared ? WorkspaceSettingsForm.addSharedLabel : "Add file or folder")
        .background(MenuAnchor(box: anchor))
    }
}

/// The items of Send to of a line of a machine's own list.
enum SendMenuLink {
    /// An item per choice, the one to all of them under a divider.
    static func entries(_ choices: [CopySendChoice], send: @escaping ([Int]) -> Void) -> [MenuEntry] {
        choices.flatMap { choice -> [MenuEntry] in
            let item = MenuItem(choice.title, hint: choice.hint) { send(choice.targets) }
            return choice.targets.count > 1 ? [.divider, .item(item)] : [.item(item)]
        }
    }
}
