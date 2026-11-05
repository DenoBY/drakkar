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
            case .line(let id):
                if let line = ui.line(id, in: flow) {
                    FlowLinePane(model: model, ui: ui, flow: flow, line: line)
                        .id(paneID(id))
                } else {
                    empty
                }
            case .file(let id, _):
                if let line = ui.line(id, in: flow) {
                    FlowFilePane(model: model, ui: ui, flow: flow, line: line)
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
    var about = ""
    var aboutPlaceholder = ""
    /// False over a file of a skill: only the name.
    var showsAbout = true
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
            if showsAbout { aboutLine }
        }
        .padding(FlowsSettingsMetrics.paneHeadInsets)
    }

    @ViewBuilder private var aboutLine: some View {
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

/// A selected line: its head, the Allow box while it waits, its properties, over its text unless it is a skill with a
/// folder, whose text is a file in the tree; History and Delete.
private struct FlowLinePane: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine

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
            if isWaiting { FlowLineAllowBox(ui: ui, flows: flows, flow: flow, line: line) }
            // An open list of the fields hangs over the footer.
            fields.zIndex(1)
            footer.zIndex(model.openMenu == FlowMenu.history ? 2 : 0)
        }
    }

    @ViewBuilder private var fields: some View {
        if line.isSkillFolder {
            FlowFieldsPane {
                FlowLineProperties(model: model, ui: ui, flow: flow, line: line)
            } note: {
                FlowProblemLine(model: model, id: line.id)
            }
        } else {
            FlowFieldsSplit(height: Bindable(state).fieldsHeight) {
                FlowLineProperties(model: model, ui: ui, flow: flow, line: line)
            } note: {
                FlowProblemLine(model: model, id: line.id)
            } part: {
                VStack(spacing: 0) {
                    Theme.Color.borderDivider.color.frame(height: 1)
                    FlowLineEditor(model: model, ui: ui, flow: flow, line: line)
                }
            }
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
            FlowDeleteButton(title: "Delete") { ui.delete(.line(line.id), in: flow.slug) }
        }
    }

    private func toggleHistory() {
        guard model.openMenu != FlowMenu.history else {
            model.openMenu = nil
            return
        }
        ui.endEditing()
        model.openMenu = FlowMenu.history
        ui.loadHistory(of: line.id, in: flow.slug)
    }

    private var historyItems: [SettingsMenuItem] {
        let head = SettingsMenuItem(id: "head", label: "Earlier versions", isHeader: true)
        let notes = FlowsPage.historyNotes(state.history.map(\.changedBy))
        let rows = state.history.enumerated().map { index, entry in
            SettingsMenuItem(
                id: "\(index)",
                label: Self.dateText(entry.date),
                note: entry.line == nil ? "no longer reads" : notes[index],
                isEnabled: entry.line != nil,
                icon: FlowIcon.history
            )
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
        guard let index = Int(id), state.history.indices.contains(index), let old = state.history[index].line else {
            return
        }
        ui.restore(old, of: line.id, in: flow.slug)
    }
}

/// A file of a skill open in the place of its settings: over its editor only the skill's name, and the Allow box while
/// the skill waits; History and Delete stand on the skill's own row.
private struct FlowFilePane: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine

    private var flows: FlowsStore { model.app.flows }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowPaneHead(
                icon: FlowIcon.of(line),
                name: line.title,
                namePlaceholder: "Name",
                showsAbout: false,
                rename: { title in ui.change(line.id, in: flow.slug) { $0.title = title } }
            )
            if flows.isAwaitingApproval(line.id, in: flow.slug) {
                FlowLineAllowBox(ui: ui, flows: flows, flow: flow, line: line)
            }
            FlowProblemLine(model: model, id: line.id)
            FlowLineEditor(model: model, ui: ui, flow: flow, line: line)
        }
    }
}

/// The yellow box of a line waiting for Allow.
private struct FlowLineAllowBox: View {
    var ui: FlowsPageUI
    var flows: FlowsStore
    var flow: Flow
    var line: FlowLine

    var body: some View {
        FlowAllowBox(
            head: FlowsPage.allowHead(flows.waitReason(of: line.id, in: flow.slug), dialect: flows.dialect),
            runs: FlowsPage.allowText(of: line, loading: flows.loading),
            when: FlowsPage.allowWhen(of: line, in: flow, dialect: flows.dialect)
        ) { ui.allow(line, in: flow.slug) }
    }
}

/// The editor of the selection: the line's own text, or the skill's file selected.
private struct FlowLineEditor: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine
    @Environment(\.settingsFonts) private var fonts

    private var state: FlowsPageState { model.flowsPage }

    var body: some View {
        if let address = state.editorAddress(in: flow) {
            if let path = address.file {
                if case .skill(let skill) = line.kind, let file = skill.files.first(where: { $0.path == path }) {
                    fileEditor(file, of: skill, at: address)
                } else {
                    // Just gone: the page shows the skill's settings next.
                    Theme.Color.surfaceTerminal.color
                }
            } else {
                ownTextEditor(at: address)
            }
        } else {
            Theme.Color.surfaceTerminal.color
        }
    }

    @ViewBuilder private func fileEditor(
        _ file: FlowSkillFile,
        of skill: FlowSkill,
        at address: FlowEditorAddress
    ) -> some View {
        if let text = FlowsPage.editorText(of: file) {
            FlowCodeEditor(
                text: text,
                language: SyntaxLanguage.forPath(file.path),
                isEditable: true,
                placeholder: "",
                preview: FlowCodePreview.skillFile(
                    file.path,
                    of: skill,
                    at: address,
                    modes: state.editorModes,
                    cycleKeys: cycleKeys,
                    openFile: openLinkedFile
                )
            ) { [ui, line] text in ui.saveText(text, at: address, shown: line) }
            .id(address)
        } else {
            unreadable(file)
        }
    }

    private func ownTextEditor(at address: FlowEditorAddress) -> some View {
        let preview = FlowCodePreview.line(
            line,
            at: address,
            modes: state.editorModes,
            cycleKeys: cycleKeys,
            openFile: openLinkedFile
        )
        return FlowCodeEditor(
            text: FlowsPage.editorText(of: line),
            language: language,
            isEditable: true,
            placeholder: FlowsPage.placeholder(of: line),
            preview: preview
        ) { [ui, line] text in ui.saveText(text, at: address, shown: line) }
        .id(preview == nil ? address : state.editorID(of: address))
    }

    private var cycleKeys: String? {
        Keymap.keys(ofCommand: "markdownPreview", in: model.app.settings.keymap)
    }

    /// Opens the file a link in the preview names, as a click on its row does.
    private func openLinkedFile(_ path: String) {
        guard state.mayOpenLink(to: path, in: line) else { return }
        ui.endEditing()
        model.openMenu = nil
        state.select(.file(line: line.id, path: path))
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
}
