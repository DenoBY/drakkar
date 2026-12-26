import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The right of Settings › Flows: what the tree has selected — a line or a group.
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
                if let line = ui.actions.line(id, in: flow) {
                    FlowLinePane(model: model, ui: ui, flow: flow, line: line)
                        .id("\(flow.slug)/\(paneID(id))")
                } else {
                    empty
                }
            case .group(let id, _):
                if let group = flow.group(id) ?? groupDraft(id) {
                    FlowGroupPane(model: model, ui: ui, flow: flow, group: group).id("\(flow.slug)/\(groupPaneID(id))")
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

    private func groupPaneID(_ id: String) -> String {
        if let draft = state.groupDraft, draft.flow == flow.slug, draft.group.id == id {
            return "group/" + FlowsPage.draftID
        }
        return "group/" + id
    }

    private func groupDraft(_ id: String) -> FlowGroup? {
        guard let draft = state.groupDraft, draft.flow == flow.slug, draft.group.id == id else { return nil }
        return draft.group
    }

    private var empty: some View {
        VStack(alignment: .leading) {
            if flow.lines.isEmpty, flow.groups.isEmpty {
                Text(
                    "Nothing here yet: the agent works as it does without Drakkar. "
                        + "Ask it to change the flow, or use + Add."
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

/// The head of the right side: the icon, the name edited in place with whose the line is after it, and the About under
/// them.
struct FlowPaneHead: View {
    var icon: Icon
    var name: String
    var namePlaceholder: String
    var about = ""
    var aboutPlaceholder = ""
    var owner: Owner?
    var focusesName = false
    /// Why a name can't be saved, `nil` when it can; `nil` saves every name.
    var nameProblem: ((String) -> String?)?
    var rename: (String) -> Void = { _ in }
    var describe: (String) -> Void = { _ in }
    @Environment(\.settingsFonts) private var fonts

    enum Owner {
        case everyAgent
        case agent(AgentKind)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FlowsSettingsMetrics.aboutTop) {
            HStack(alignment: .fieldCenter, spacing: DesignTokens.Space.s8) {
                SettingsIcon(icon).icon(size: FlowsSettingsMetrics.kindIcon, color: Theme.Color.textMuted.color)
                FlowInlineField(
                    value: name,
                    placeholder: namePlaceholder,
                    font: fonts.nsFont(DesignTokens.Text.title),
                    color: Theme.Color.textPrimary,
                    focusRequest: focusesName,
                    keyHints: FlowsSettingsMetrics.renameHints,
                    problem: nameProblem,
                    accessibilityName: "Name",
                    fitsText: owner != nil
                ) { rename($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                if let owner { ownerLabel(owner).padding(.leading, DesignTokens.Space.s2) }
                Spacer(minLength: 0)
            }
            aboutLine
        }
        .padding(FlowsSettingsMetrics.paneHeadInsets)
    }

    private func ownerLabel(_ owner: Owner) -> some View {
        HStack(spacing: DesignTokens.Space.s6) {
            switch owner {
            case .everyAgent: Text("every agent")
            case .agent(let agent):
                Text.agentMark(agent, font: fonts.nsFont(DesignTokens.Text.row))
                Text(agent.displayName)
            }
        }
        .font(fonts.field)
        .foregroundStyle(Theme.Color.textMuted.color)
        .fixedSize()
        .alignmentGuide(.fieldCenter) { $0[VerticalAlignment.center] }
    }

    private var aboutLine: some View {
        FlowInlineField(
            value: about,
            placeholder: aboutPlaceholder,
            font: fonts.nsFont(DesignTokens.Text.row),
            color: Theme.Color.textMuted,
            lines: 2
        ) { describe($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        .accessibilityLabel("About")
    }
}

/// The yellow box of a flow item waiting for Allow: what changed, what it runs in its groups, and Allow.
struct FlowAllowBox: View {
    var head: String
    var rows: [AllowRow]
    var allow: () -> Void

    var body: some View {
        SettingsAllowBox(head: head, allow: allow) {
            AllowBoxScrollingRows(rows: rows)
        }
        .padding(FlowsSettingsMetrics.allowMargins)
    }
}

/// A row of properties: the label on the left, the control on the right.
struct FlowPropertyRow<Control: View>: View {
    var label: String
    @ViewBuilder var control: Control
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .top, spacing: FlowsSettingsMetrics.propColumnGap) {
            Text(label)
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .padding(.top, SettingsMetrics.labelTop)
                .frame(width: FlowsSettingsMetrics.labelWidth, alignment: .leading)
            HStack(spacing: FlowsSettingsMetrics.controlGap) {
                control
            }
            .frame(minHeight: DesignTokens.Size.control, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // As tall as its control: the editor under the properties takes what is left.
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

/// A selected line: its head, the Allow box while it waits, what stands in its way, what its file says key by key, over
/// the tabs with its files themselves; Ask agent to change…, History and Delete.
private struct FlowLinePane: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine

    @Environment(\.settingsFonts) private var fonts

    private var state: FlowsPageState { model.flowsPage }
    private var flows: FlowsStore { model.app.flows }
    private var isSaved: Bool { flow.line(line.id) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowPaneHead(
                icon: FlowIcon.of(line.kind),
                name: line.title,
                namePlaceholder: "Name",
                about: line.about,
                aboutPlaceholder: "What it does, in one line",
                owner: line.agent.map { .agent($0) } ?? .everyAgent,
                focusesName: ui.renaming == .line(line.id),
                rename: { title in change { $0.title = title } },
                describe: { about in change { $0.about = about } }
            )
            .onAppear(perform: takeRename)
            .onChange(of: ui.renaming) { _, _ in takeRename() }
            FlowLineAllowBoxes(ui: ui, flows: flows, flow: flow, line: line)
            if let refusal = flows.refusal(of: line.id, in: flow.slug) {
                ProblemBox(reason: FlowsPage.refusalReason(of: line), detail: words(of: refusal))
                    .padding(FlowsSettingsMetrics.allowMargins)
            }
            ForEach(notes, id: \.self) { note in
                KitWarning(text: AttributedString(note.text), actionTitle: actionTitle(of: note)) { act(on: note) }
                    .padding(FlowsSettingsMetrics.allowMargins)
            }
            FlowFieldsSplit(height: Bindable(state).fieldsHeight) {
                FlowFileFields(fields: FlowFileField.all(of: line))
            } note: {
                FlowProblemLine(model: model, id: line.id)
            } part: {
                VStack(spacing: 0) {
                    Theme.Color.borderDivider.color.frame(height: 1)
                    FlowFileTabs(ui: ui, flow: flow, line: line)
                    FlowFileNameRow(model: model, ui: ui, flow: flow, line: line)
                    FlowLineEditor(model: model, ui: ui, flow: flow, line: line)
                }
            }
            footer.zIndex(model.openMenu == FlowMenu.history ? 2 : 0)
        }
    }

    private func words(of refusal: String) -> AttributedString {
        var words = AttributedString(refusal)
        words.font = fonts.monoSmall
        return words
    }

    private func change(_ edit: @escaping (inout FlowLine) -> Void) {
        ui.actions.change(line.id, in: flow.slug, edit)
    }

    /// Rename from the tree's menu, or a line just added: the name takes the focus once.
    private func takeRename() {
        guard ui.renaming == .line(line.id) else { return }
        Task { ui.renaming = nil }
    }

    // MARK: - Notes

    private var notes: [FlowLineNote] {
        FlowsPage.notes(of: line, inFlow: flow.slug, missing: flows.missingPrograms(of: line.id, in: flow.slug))
    }

    private func actionTitle(of note: FlowLineNote) -> String? {
        switch note {
        // A line that waits for Allow turns on only after it, as its checkbox does.
        case .lost: line.lost == .plugin || flows.isAwaitingApproval(line.id, in: flow.slug) ? nil : "Turn on"
        case .leftBehind: "Dismiss"
        case .cannotRun: nil
        }
    }

    private func act(on note: FlowLineNote) {
        switch note {
        case .lost: change { $0.enabled = true }
        case .leftBehind: change { $0.leftBehind = nil }
        case .cannotRun: break
        }
    }

    // MARK: - Footer

    private var footer: some View {
        FlowFooter {
            KitButton(title: "Ask agent to change…", isEnabled: isSaved) { ui.askAgent(toChange: line, in: flow) }
            KitButton(title: "History", opensMenu: true, isOpen: model.openMenu == FlowMenu.history, isEnabled: isSaved)
            {
                toggleHistory()
            }
            .settingsMenu(
                isOpen: model.openMenu == FlowMenu.history,
                alignment: .bottomLeading,
                below: Metrics.dialogButtonHeight,
                opensUp: true
            ) {
                SettingsMenu(
                    items: ui.historyItems,
                    width: FlowsSettingsMetrics.historyWidth,
                    leadingSlot: true
                ) { id in
                    model.openMenu = nil
                    ui.restoreVersion(id, of: line, in: flow.slug)
                }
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
        ui.actions.loadHistory(of: line, in: flow.slug)
    }
}

private struct FlowLineAllowBoxes: View {
    var ui: FlowsPageUI
    var flows: FlowsStore
    var flow: Flow
    var line: FlowLine

    var body: some View {
        let request = flows.request(about: line.id, in: flow.slug)
        if request?.change.isAddition != true, flows.isAwaitingApproval(line.id, in: flow.slug) {
            FlowAllowBox(
                head: FlowsPage.allowHead(flows.waitReason(of: line.id, in: flow.slug)),
                rows: FlowsPage.allowRows(of: line, loading: flows.loading)
            ) { ui.actions.allow(line, in: flow.slug) }
        }
        if let request {
            AgentRequestBox(
                text: flows.requestText(request.change, over: line),
                author: request.author,
                rows: FlowsPage.requestRows(request, over: line, loading: flows.loading),
                decline: { ui.actions.decline(request) },
                allow: { ui.actions.allow(request, over: line) }
            )
            .padding(FlowsSettingsMetrics.allowMargins)
        }
    }
}

/// The editor of the file that shows: the line's own text, or another file of its folder.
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
                if let file = line.file(path) {
                    fileEditor(file, at: address)
                } else {
                    // Just gone: the page shows the line's first file next.
                    Theme.Color.surfaceTerminal.color
                }
            } else {
                ownTextEditor(at: address)
            }
        } else {
            Theme.Color.surfaceTerminal.color
        }
    }

    @ViewBuilder private func fileEditor(_ file: FlowLineFile, at address: FlowEditorAddress) -> some View {
        if let text = FlowsPage.editorText(of: file) {
            FlowCodeEditor(
                text: text,
                language: SyntaxLanguage.forPath(file.path),
                isEditable: true,
                placeholder: "",
                preview: FlowCodePreview.lineFile(
                    file.path,
                    of: line,
                    at: address,
                    modes: state.editorModes,
                    cycleKeys: cycleKeys,
                    openFile: openLinkedFile
                )
            ) { [ui, line] text in ui.actions.saveText(text, at: address, shown: line) }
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
            text: line.text,
            language: SyntaxLanguage.forPath(line.place.mainFileName),
            isEditable: true,
            placeholder: FlowsPage.placeholder(of: line),
            preview: preview
        ) { [ui, line] text in ui.actions.saveText(text, at: address, shown: line) }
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
        state.open(file: path)
    }

    /// A file the editor can't show: read only, in the words of the Files editor.
    private func unreadable(_ file: FlowLineFile) -> some View {
        let name = file.path.split(separator: "/").last.map(String.init) ?? file.path
        let why = FlowsPage.unreadable(file.data) ?? .binary
        return Text(why.sentence(name: name, use: "show") + " · read only")
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.Color.surfaceTerminal.color)
    }
}
