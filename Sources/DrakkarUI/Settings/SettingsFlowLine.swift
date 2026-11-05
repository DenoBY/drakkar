import DrakkarCore
import DrakkarState
import SwiftUI

/// The right of Settings › Flows: what the tree has selected — a line, a set, a plugin or one of its
/// entries.
struct FlowPane: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    @Environment(\.settingsFonts) private var fonts

    private var state: FlowsPageState { model.flowsPage }

    var body: some View {
        Group {
            switch state.selection {
            case .line(let id), .file(let id, _):
                if let line = ui.line(id, in: flow) {
                    FlowLinePane(model: model, ui: ui, flow: flow, line: line)
                        .id(paneID(id))
                } else {
                    empty
                }
            case .set(let id):
                if let set = flow.set(id) ?? setDraft(id) {
                    FlowSetPane(model: model, ui: ui, flow: flow, set: set).id(setPaneID(id))
                } else {
                    empty
                }
            case .plugin(let id):
                if let line = flow.line(id) {
                    FlowPluginPane(model: model, ui: ui, flow: flow, line: line)
                } else {
                    empty
                }
            case .pluginItem(let plugin, let item):
                if let line = flow.line(plugin), let status = model.app.flows.pluginStatuses(of: flow)[plugin],
                    let entry = status.plugin.flatMap({
                        FlowsPage.pluginEntries($0.contents, dialect: model.app.flows.dialect).first { $0.id == item }
                    })
                {
                    FlowPluginItemPane(model: model, flow: flow, line: line, plugin: status.plugin, entry: entry)
                        .id("\(plugin)/\(item)")
                } else {
                    empty
                }
            case nil:
                empty
            }
        }
        .background(Theme.Color.surfaceChrome.color)
    }

    /// A new line keeps its pane once saved, so the field being typed in keeps focus.
    private func paneID(_ id: String) -> String {
        if let draft = state.draft, draft.flow == flow.slug, draft.line.id == id { return FlowsPage.draftID }
        return id
    }

    private func setPaneID(_ id: String) -> String {
        if let draft = state.setDraft, draft.flow == flow.slug, draft.set.id == id { return "set/" + FlowsPage.draftID }
        return "set/" + id
    }

    private func setDraft(_ id: String) -> FlowSet? {
        guard let draft = state.setDraft, draft.flow == flow.slug, draft.set.id == id else { return nil }
        return draft.set
    }

    private var empty: some View {
        VStack(alignment: .leading) {
            if flow.lines.isEmpty, flow.sets.isEmpty {
                Text(
                    "Nothing here yet: the agent works as it does without Drakkar. "
                        + "Ask it to change the flow, or use + Add or Import."
                )
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(FlowsSettingsMetrics.paneHeadInsets)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The head of the right side: the icon, the name edited in place, and the About under it.
struct FlowPaneHead: View {
    var icon: String
    var name: String
    var namePlaceholder: String
    var about: String
    var aboutPlaceholder: String
    /// Read only, as a plugin's: no fields.
    var isReadOnly = false
    var focusesName = false
    /// Why a name can't be saved, `nil` when it can; `nil` saves every name.
    var nameProblem: ((String) -> String?)?
    var rename: (String) -> Void = { _ in }
    var describe: (String) -> Void = { _ in }
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: FlowsSettingsMetrics.aboutTop) {
            HStack(alignment: .fieldCenter, spacing: DesignTokens.Space.s8) {
                SettingsIcon(data: icon).icon(size: FlowsSettingsMetrics.kindIcon, color: Theme.Color.textMuted.color)
                if isReadOnly {
                    Text(name)
                        .font(fonts.title)
                        .foregroundStyle(Theme.Color.textPrimary.color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    FlowInlineField(
                        value: name,
                        placeholder: namePlaceholder,
                        font: fonts.title,
                        color: Theme.Color.textPrimary,
                        focusRequest: focusesName,
                        keyHints: FlowsSettingsMetrics.renameHints,
                        problem: nameProblem,
                        accessibilityName: "Name"
                    ) { rename($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if isReadOnly {
                Text(about)
                    .font(fonts.field)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                FlowInlineField(
                    value: about,
                    placeholder: aboutPlaceholder,
                    font: fonts.field,
                    color: Theme.Color.textMuted,
                    lines: 2
                ) { describe($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .accessibilityLabel("About")
            }
        }
        .padding(FlowsSettingsMetrics.paneHeadInsets)
    }
}

/// The yellow box of a flow item waiting for Allow: what changed, all it runs, when, and Allow.
struct FlowAllowBox: View {
    var head: String
    var runs: String
    var when: String?
    var allow: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        SettingsAllowBox(head: head, allow: allow) {
            Text(runs)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let when { AllowBoxCaption(text: when) }
        }
        .padding(FlowsSettingsMetrics.allowMargins)
    }
}

/// A row of properties: the label on the left, the control and the muted line under it on the right.
struct FlowPropertyRow<Control: View>: View {
    var label: String
    var caption: FlowCaption?
    var captionColor = Theme.Color.textMuted
    @ViewBuilder var control: Control
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .top, spacing: FlowsSettingsMetrics.propColumnGap) {
            Text(label)
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .padding(.top, SettingsMetrics.labelTop)
                .frame(width: FlowsSettingsMetrics.labelWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                HStack(spacing: FlowsSettingsMetrics.controlGap) {
                    control
                }
                .frame(minHeight: DesignTokens.Size.control, alignment: .leading)
                .zIndex(1)
                if let caption {
                    FlowCaptionText(caption: caption, color: captionColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // As tall as its control and caption: the editor under the properties takes what is left.
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The failed change of what the right side shows, with Reveal in Finder on a file.
struct FlowProblemLine: View {
    var model: SettingsModel
    var id: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        if let problem = model.flowsPage.problem, problem.line == id {
            HStack(spacing: DesignTokens.Space.s10) {
                Text(problem.text)
                    .foregroundStyle(Theme.Color.statusError.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let file = problem.file {
                    SettingsLink(title: "Reveal in Finder") { model.reveal(file) }
                }
            }
            .font(fonts.small)
            .padding(.horizontal, FlowsSettingsMetrics.propsInsets.leading)
            .padding(.bottom, DesignTokens.Space.s12)
        }
    }
}

/// A selected line: its head, the Allow box while it waits, its properties over the tabs of its files
/// and the editor, History and Delete.
private struct FlowLinePane: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine
    @Environment(\.settingsFonts) private var fonts

    private var state: FlowsPageState { model.flowsPage }
    private var flows: FlowsStore { model.app.flows }
    private var isWaiting: Bool { flows.isAwaitingApproval(line.id, in: flow.slug) }
    private var isSaved: Bool { flow.line(line.id) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowPaneHead(
                icon: FlowIcon.of(line),
                name: line.title,
                namePlaceholder: "Name",
                about: line.about,
                aboutPlaceholder: "What it does, in one line",
                focusesName: ui.renaming == .line(line.id),
                rename: { title in change { $0.title = title } },
                describe: { about in change { $0.about = about } }
            )
            .onAppear(perform: takeRename)
            .onChange(of: ui.renaming) { _, _ in takeRename() }
            if isWaiting {
                FlowAllowBox(
                    head: FlowsPage.allowHead(flows.waitReason(of: line.id, in: flow.slug), dialect: flows.dialect),
                    runs: FlowsPage.allowText(of: line, loading: flows.loading),
                    when: FlowsPage.allowWhen(of: line, in: flow, dialect: flows.dialect)
                ) { ui.allow(line, in: flow.slug) }
            }
            FlowFieldsSplit(height: Bindable(state).fieldsHeight) {
                FlowLineProperties(model: model, ui: ui, flow: flow, line: line)
            } note: {
                FlowProblemLine(model: model, id: line.id)
            } part: {
                VStack(spacing: 0) {
                    FlowFileTabs(model: model, ui: ui, flow: flow, line: line)
                    editor
                }
            }
            // An open list of the fields hangs over the footer.
            .zIndex(1)
            footer.zIndex(model.openMenu == FlowMenu.history ? 2 : 0)
        }
    }

    private func change(_ edit: @escaping (inout FlowLine) -> Void) {
        ui.change(line.id, in: flow.slug, edit)
    }

    /// Rename from the tree's menu, or a line just added: the name takes the focus once.
    private func takeRename() {
        guard ui.renaming == .line(line.id) else { return }
        Task { ui.renaming = nil }
    }

    // MARK: - Editor

    /// The skill's file open in its tab, `nil` for the line's own text.
    private var openFile: FlowSkillFile? {
        guard case .skill(let skill) = line.kind, skill.isFolder, state.tab != FlowFile.skillFileName else {
            return nil
        }
        return skill.files.first { $0.path == state.tab }
    }

    @ViewBuilder private var editor: some View {
        if let address = state.editorAddress(in: flow) {
            if let file = openFile {
                if let text = FlowsPage.editorText(of: file) {
                    FlowCodeEditor(
                        text: text,
                        language: SyntaxLanguage.forPath(file.path),
                        isEditable: true,
                        placeholder: "",
                        preview: filePreview(file, at: address)
                    ) { [ui, line] text in ui.saveText(text, at: address, shown: line) }
                    .id(address)
                } else {
                    unreadable(file)
                }
            } else {
                let preview = FlowCodePreview.line(
                    line,
                    at: address,
                    modes: state.editorModes,
                    cycleKeys: cycleKeys,
                    openFile: openLinkedFile
                )
                FlowCodeEditor(
                    text: FlowsPage.editorText(of: line),
                    language: language,
                    isEditable: true,
                    placeholder: FlowsPage.placeholder(of: line),
                    preview: preview
                ) { [ui, line] text in ui.saveText(text, at: address, shown: line) }
                .id(preview == nil ? address : state.editorID(of: address))
            }
        } else {
            Theme.Color.surfaceTerminal.color
        }
    }

    private var cycleKeys: String? {
        Keymap.keys(ofCommand: "markdownPreview", in: model.app.settings.keymap)
    }

    private func filePreview(_ file: FlowSkillFile, at address: FlowEditorAddress) -> FlowCodePreview? {
        guard case .skill(let skill) = line.kind else { return nil }
        return FlowCodePreview.skillFile(
            file.path,
            of: skill,
            at: address,
            modes: state.editorModes,
            cycleKeys: cycleKeys,
            openFile: openLinkedFile
        )
    }

    /// Opens the file a link in the preview names, as a click on its tab does.
    private func openLinkedFile(_ path: String) {
        guard state.mayOpenLink(to: path, in: line) else { return }
        ui.endEditing()
        model.openMenu = nil
        state.selectTab(path)
    }

    /// A file the editor can't show: read only, in the words of the Files editor.
    private func unreadable(_ file: FlowSkillFile) -> some View {
        let name = file.path.split(separator: "/").last.map(String.init) ?? file.path
        let why = FlowsPage.unreadable(file.data) ?? .binary
        return Text(why.sentence(name: name, use: "show") + " · read only")
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.Color.surfaceTerminal.color)
    }

    private var language: SyntaxLanguage? {
        switch line.kind {
        case .roleDone, .messageCommand: return SyntaxLanguage.forPath("command.sh")
        case .toolCheck(let check):
            if case .command = check.action { return SyntaxLanguage.forPath("command.sh") }
        case .finishCheck(let check):
            if case .command = check.action { return SyntaxLanguage.forPath("command.sh") }
        case .rawHook: return SyntaxLanguage.forPath("hook.json")
        case .rule, .ruleWhenFits, .skill, .role, .plugin: break
        }
        return SyntaxLanguage.forPath(FlowFile.skillFileName)
    }

    // MARK: - Footer

    private var footer: some View {
        FlowFooter {
            FlowBorderedButton(isOpen: model.openMenu == FlowMenu.history, isEnabled: isSaved) {
                toggleHistory()
            } label: {
                FlowMenuButtonLabel(title: "History")
            }
            .accessibilityLabel("History")
            .settingsMenu(
                isOpen: model.openMenu == FlowMenu.history,
                alignment: .bottomLeading,
                below: DesignTokens.Size.control,
                opensUp: true
            ) {
                SettingsMenu(
                    items: historyItems,
                    width: FlowsSettingsMetrics.historyWidth,
                    leadingSlot: true,
                    pick: restore
                )
            }
            Spacer(minLength: 0)
            FlowDeleteButton(title: deleteTitle) { ui.delete(.line(line.id), in: flow.slug) }
        }
    }

    /// `Delete skill` while a file of the skill is open: the button takes the whole skill.
    private var deleteTitle: String {
        if case .skill = line.kind, state.tab != FlowFile.skillFileName { return "Delete skill" }
        return "Delete"
    }

    private func toggleHistory() {
        guard model.openMenu != FlowMenu.history else {
            model.openMenu = nil
            return
        }
        ui.endEditing()
        model.openMenu = FlowMenu.history
        ui.loadHistory(of: line.id, file: openFile?.path, in: flow.slug)
    }

    private var historyItems: [SettingsMenuItem] {
        let head = SettingsMenuItem(id: "head", label: "Earlier versions", isHeader: true)
        let rows: [SettingsMenuItem]
        if openFile != nil {
            let notes = FlowsPage.historyNotes(ui.fileHistory.map(\.changedBy))
            rows = ui.fileHistory.enumerated().map { index, entry in
                SettingsMenuItem(
                    id: "\(index)",
                    label: Self.dateText(entry.date),
                    note: notes[index],
                    icon: FlowIcon.history
                )
            }
        } else {
            let notes = FlowsPage.historyNotes(state.history.map(\.changedBy))
            rows = state.history.enumerated().map { index, entry in
                SettingsMenuItem(
                    id: "\(index)",
                    label: Self.dateText(entry.date),
                    note: entry.line == nil ? "no longer reads" : notes[index],
                    isEnabled: entry.line != nil,
                    icon: FlowIcon.history
                )
            }
        }
        guard !rows.isEmpty else {
            return [head, SettingsMenuItem(id: "none", label: "No earlier versions", isEnabled: false)]
        }
        return [head] + rows
    }

    private static func dateText(_ date: Date?) -> String {
        guard let date else { return "An earlier version" }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private func restore(_ id: String) {
        model.openMenu = nil
        guard let index = Int(id) else { return }
        if let file = openFile {
            guard ui.fileHistory.indices.contains(index) else { return }
            ui.restore(ui.fileHistory[index].text, file: file.path, of: line.id, in: flow.slug)
        } else {
            guard state.history.indices.contains(index), let old = state.history[index].line else { return }
            ui.restore(old, of: line.id, in: flow.slug)
        }
    }
}

/// The tabs over the editor: the line's own file, or a skill's `SKILL.md` and its files with `+`;
/// and the bar under them for a file that runs as a command.
private struct FlowFileTabs: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine
    @FocusState private var isNameFocused: Bool
    @Environment(\.settingsFonts) private var fonts

    private var state: FlowsPageState { model.flowsPage }
    /// The name typed in a tab of this line.
    private var naming: FlowFileNaming? {
        state.fileNaming.flatMap { $0.line == line.id ? $0 : nil }
    }

    private var skill: FlowSkill? {
        guard case .skill(let skill) = line.kind, skill.isFolder else { return nil }
        return skill
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let skill {
                    tab(FlowFile.skillFileName, isExecutable: false)
                    ForEach(skill.files, id: \.path) { file in
                        tab(file.path, isExecutable: file.executable)
                    }
                    if let naming, naming.path == nil {
                        nameField(naming)
                    } else if flow.line(line.id) != nil {
                        addButton
                    }
                } else {
                    tab(
                        flow.filePath(of: line).split(separator: "/").last.map(String.init) ?? line.id,
                        isExecutable: false
                    )
                }
                Spacer(minLength: 0)
            }
            .frame(height: FlowsSettingsMetrics.tabsHeight)
            .background(Theme.Color.surfaceSidebar.color)
            .overlay(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
            .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
            // The tabs keep their height: the key hint of a name typed in one goes on a row under them.
            if let naming {
                nameHint(naming)
            } else if let file = skill?.files.first(where: { $0.path == state.tab }), file.executable {
                scriptBar(file.path)
            }
        }
    }

    /// `the skill already has template.md   ↵ create · Esc cancel`.
    private func nameHint(_ naming: FlowFileNaming) -> some View {
        HStack(spacing: DesignTokens.Space.s12) {
            if let problem = naming.problem {
                Text(problem)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.statusError.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            KeyHintText(
                naming.path == nil ? FlowsSettingsMetrics.createHints : FlowsSettingsMetrics.renameHints,
                font: fonts.monoSmall
            )
            .layoutPriority(1)
        }
        .padding(FlowsSettingsMetrics.renameHintInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Color.surfaceSidebar.color)
        .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    private func isCurrent(_ path: String) -> Bool {
        skill == nil || state.tab == path
    }

    @ViewBuilder private func tab(_ path: String, isExecutable: Bool) -> some View {
        if let naming, naming.path == path {
            nameField(naming)
        } else {
            let current = isCurrent(path)
            HStack(spacing: FlowsSettingsMetrics.tabGap) {
                FlowFileIcon(path: path, isExecutable: isExecutable)
                Text(path)
                    .font(fonts.field)
                    .foregroundStyle((current ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, FlowsSettingsMetrics.tabPadding)
            .frame(maxWidth: FlowsSettingsMetrics.tabMaxWidth, maxHeight: .infinity)
            .background(current ? Theme.Color.surfaceTerminal.color : Color.clear)
            .overlay(alignment: .top) {
                if current { Theme.Color.accent.color.frame(height: FlowsSettingsMetrics.tabAccent) }
            }
            .overlay(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
            .pointerStyle(skill != nil ? .link : nil)
            .onTapGesture { open(path) }
            .overlay {
                if skill != nil {
                    GeometryReader { geometry in
                        FlowRowMenuArea(label: "Menu for \(path)") { point in
                            let origin = geometry.frame(in: .named(SettingsFlowsPage.space)).origin
                            openMenu(path, at: CGPoint(x: origin.x + point.x, y: origin.y + point.y))
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(path)
            .accessibilityAddTraits(current ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction { open(path) }
        }
    }

    /// Opens the tab `path`; while a name is being typed the tabs wait for it.
    private func open(_ path: String) {
        guard skill != nil, state.tab != path, naming == nil else { return }
        ui.endEditing()
        model.openMenu = nil
        state.selectTab(path)
    }

    private func openMenu(_ path: String, at point: CGPoint) {
        ui.endEditing()
        if state.tab != path { state.selectTab(path) }
        ui.contextMenu = FlowContextMenu(target: .file(line: line.id, path: path), point: point)
        model.openMenu = FlowMenu.fileContext
    }

    private var addButton: some View {
        Button {
            ui.endEditing()
            model.openMenu = nil
            state.startFileNaming(line: line.id)
        } label: {
            SettingsIcon(data: Icon.plus.pathData)
                .icon(
                    size: FlowsSettingsMetrics.smallIcon,
                    color: Theme.Color.textMuted.color,
                    lineWidth: Icon.plus.strokeWidth
                )
                .frame(width: FlowsSettingsMetrics.tabAddWidth, height: FlowsSettingsMetrics.tabsHeight)
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel("Add a file")
    }

    /// The name of a new or renamed file, typed in its tab: Return gives it, Esc or an empty name drops it,
    /// leaving the field gives it too; a name the skill can't take stays here with the reason.
    private func nameField(_ naming: FlowFileNaming) -> some View {
        HStack(spacing: FlowsSettingsMetrics.tabGap) {
            FlowFileIcon(path: naming.name.isEmpty ? (naming.path ?? "name.md") : naming.name)
            TextField(
                "",
                text: Binding(get: { state.fileNaming?.name ?? "" }, set: { state.typeFileName($0) }),
                prompt: Text("name.md").foregroundStyle(Theme.Color.textFaint.color)
            )
            .textFieldStyle(.plain)
            .font(fonts.mono)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .focused($isNameFocused)
            .frame(minWidth: FlowsSettingsMetrics.tabNameMinWidth)
            .fixedSize()
            .overlay(alignment: .bottom) { Theme.Color.accent.color.frame(height: 1) }
            .onAppear { isNameFocused = true }
            .onSubmit {
                ui.applyFileName(naming.id, in: flow.slug)
                isNameFocused = true
            }
            .onExitCommand { state.cancelFileNaming() }
            .onChange(of: isNameFocused) { _, focused in
                if !focused { ui.applyFileName(naming.id, in: flow.slug) }
            }
            .onDisappear { ui.applyFileName(naming.id, in: flow.slug) }
            .accessibilityLabel(naming.path == nil ? "New file name" : "File name")
        }
        .padding(.horizontal, FlowsSettingsMetrics.tabPadding)
        .frame(maxHeight: .infinity)
        .background(Theme.Color.surfaceTerminal.color)
        .overlay(alignment: .top) { Theme.Color.accent.color.frame(height: FlowsSettingsMetrics.tabAccent) }
        .overlay(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
        // Opened again, the field takes the focus again.
        .id(naming.id)
    }

    /// `>_ scripts/collect.sh runs as a command; the agent’s changes to it wait for Allow`.
    private func scriptBar(_ path: String) -> some View {
        HStack(spacing: DesignTokens.Space.s8) {
            SettingsIcon(data: Icon.terminal.pathData)
                .icon(
                    size: FlowsSettingsMetrics.smallIcon,
                    color: Theme.Color.textMuted.color,
                    lineWidth: Icon.terminal.strokeWidth
                )
            Text(path)
                .font(fonts.monoSmall)
                .foregroundStyle(Theme.Color.textBody.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            // Wraps rather than cuts off: “wait for Allow” is what the bar is for.
            Text("runs as a command; the agent’s changes to it wait for Allow")
                .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, DesignTokens.Space.s12)
        .padding(.vertical, DesignTokens.Space.s4)
        .frame(minHeight: FlowsSettingsMetrics.scriptBarHeight)
        .background(Theme.Color.surfaceTerminal.color)
        .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }
}
