import AppKit
import DrakkarCore
import DrakkarState
import Observation
import SwiftUI
import os

/// Sizes of Settings › Flows, from the Flows page of `Settings.dc.html`: a 180-point flow list
/// 20 points from the flow, list items `padding: 6px 10px`, New flow 30 tall; 26-point head buttons,
/// groups 18 apart; lines 34 tall in a `28px 1fr auto` grid (`column-gap: 12px`), nested 50 in; an
/// open line's fields 50 in (90 nested) with a 96-point label column, selects 220 wide, hints up to 540.
///
/// Sets (the flow sets proposal): rows 36 tall; expanded, their lines 24 in right of a dashed line,
/// rows `padding-left: 26px`, group names 10.5 points at `padding: 6px 10px 2px 50px`; the ⋯ 24 × 22,
/// its menu 280 wide; a plugin's tag `padding: 1px 6px`.
enum FlowsSettingsMetrics {
    static let listWidth: CGFloat = 180
    static let columnGap: CGFloat = 20
    static let listItemInsets = EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
    /// The name and the note under it: `gap: 1px`.
    static let listItemGap: CGFloat = 1
    static let listNoteSize: Double = 11.5
    static let newFlowHeight: CGFloat = 30
    static let plusIcon: CGFloat = 11
    static let chevron: CGFloat = 10
    static let moreIcon: CGFloat = 14
    static let headGap: CGFloat = 18
    /// Wide enough for the longest group name on the right, `When claude sees it fits`.
    static let addMenuWidth: CGFloat = 340
    static let flowMenuWidth: CGFloat = 250
    static let importMenuWidth: CGFloat = 330
    static let projectsWidth: CGFloat = 320
    static let historyWidth: CGFloat = 360
    static let linesPadding: CGFloat = 4
    static let switchColumn: CGFloat = 28
    static let rowMinHeight: CGFloat = 34
    /// A closed line's name and its About under it: 18-point lines `gap: 1px`, the About on 17.
    static let nameLineHeight: CGFloat = 18
    static let aboutLineHeight: CGFloat = 17
    static let aboutGap: CGFloat = 1
    /// An open line inside a set keeps this off the group name above it.
    static let openInSetTop: CGFloat = DesignTokens.Space.s4
    static let rowLeading: CGFloat = 10
    /// A switch and the gap after it: a nested line, and an open line's fields, start this further in.
    static let nestStep: CGFloat = switchColumn + DesignTokens.Space.s12
    static let fieldLabelWidth: CGFloat = 96
    static let selectWidth: CGFloat = 220
    /// The list of a tool check's When, wide enough for what each choice means.
    static let whenListWidth: CGFloat = 300
    /// Between the fields of an open line; the line between its two groups has as much again
    /// around it less this.
    static let fieldGap: CGFloat = DesignTokens.Space.s8
    static let fieldGroupRule: CGFloat = DesignTokens.Space.s4
    static let hintWidth: CGFloat = 540
    static let actionHeight: CGFloat = 24
    static let emptyPadding: CGFloat = 18
    static let emptyDash: [CGFloat] = [4, 3]
    static let setRowMinHeight: CGFloat = 36
    static let setIndent: CGFloat = DesignTokens.Space.s24
    /// Between the dashed line of a set and its lines, where an open line's background starts.
    ///
    /// That is 10 before the line's switch: the rows' own leading and the group names' are less by
    /// as much, so switches, titles and group names stay 26 and 50 right of the dashed line.
    static let setRuleGap: CGFloat = DesignTokens.Space.s16
    /// A set's About under its name: lined up with the name, past the switch and the chevron.
    static let setAboutLeading: CGFloat =
        rowLeading + switchColumn + DesignTokens.Space.s12 + chevron
        + DesignTokens.Space.s8
    static let setRowLeading: CGFloat = 26 - setRuleGap
    static let subgroupSize: Double = 10.5
    static let subgroupInsets = EdgeInsets(top: 6, leading: 50 - setRuleGap, bottom: 2, trailing: 10)
    static let moreSize = CGSize(width: 24, height: 22)
    static let setMenuWidth: CGFloat = 280
    static let tagInsets = EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6)
    /// The switch of a line that is on but does nothing, as in a set that is off.
    static let idleSwitchOpacity: Double = 0.5

    /// Where a line's switch starts: inside an expanded set, right of its dashed line.
    static func rowLeading(inSet: Bool) -> CGFloat {
        inSet ? setRowLeading : rowLeading
    }
}

/// Settings › Flows: the flows on the left, the one picked on the right as sentences in groups.
struct SettingsFlowsPage: View {
    var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts

    private var flows: FlowsStore { model.app.flows }
    private var state: FlowsPageState { model.flowsPage }

    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    var body: some View {
        HStack(alignment: .top, spacing: FlowsSettingsMetrics.columnGap) {
            list
                .frame(width: FlowsSettingsMetrics.listWidth)
                .id(SettingsKey.flowList.rawValue)
            if let flow = shownFlow {
                FlowDetail(model: model, flow: flow)
            }
        }
        .alert("Rename flow", isPresented: Bindable(state).isRenaming) {
            TextField("Name", text: Bindable(state).newName)
            Button("Rename") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete the flow “\(shownFlow?.name ?? "")”?", isPresented: Bindable(state).isDeleting) {
            Button("Delete", role: .destructive) { deleteShown() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its projects go back to the default flow. Its files are kept in the history.")
        }
    }

    private var shownFlow: Flow? {
        state.flow.flatMap(flows.flow(_:)) ?? flows.defaultFlow
    }

    // MARK: - List

    private var list: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            let defaultSlug = flows.defaultFlow?.slug
            ForEach(FlowsPage.ordered(flows.flows, default: defaultSlug)) { flow in
                listItem(flow, isDefault: flow.slug == defaultSlug)
            }
            Button(action: newFlow) {
                HStack(spacing: DesignTokens.Space.s6) {
                    SettingsIcon(data: Icon.plus.pathData)
                        .icon(
                            size: FlowsSettingsMetrics.plusIcon,
                            color: Theme.Color.textMuted.color,
                            lineWidth: Icon.plus.strokeWidth
                        )
                    Text("New flow")
                        .font(fonts.field)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .background(model.isHighlighted(.flowList) ? Theme.Color.searchMatch.color : Color.clear)
                }
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(maxWidth: .infinity, minHeight: FlowsSettingsMetrics.newFlowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .settingsButtonStyle()
            .help("An empty flow; ⋯ › Duplicate copies the one shown")
        }
    }

    private func listItem(_ flow: Flow, isDefault: Bool) -> some View {
        let isCurrent = flow.slug == shownFlow?.slug
        return Button {
            state.flow = flow.slug
            state.open(nil)
            model.openMenu = nil
        } label: {
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.listItemGap) {
                HStack(spacing: DesignTokens.Space.s6) {
                    Text(flow.name)
                        .font(fonts.body)
                        .foregroundStyle((isCurrent ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                        .lineLimit(1)
                    if isDefault {
                        Text("★")
                            .font(fonts.font(DesignTokens.Text.caption))
                            .foregroundStyle(Theme.Color.statusWaiting.color)
                            .help("Default flow")
                    }
                }
                Text(
                    FlowsPage.listNote(
                        of: flow,
                        isDefault: isDefault,
                        projects: flows.projectNames(following: flow.slug),
                        elsewhere: isDefault
                            ? flows.flows.filter { $0.slug != flow.slug }.flatMap {
                                flows.projectNames(following: $0.slug)
                            }
                            : []
                    )
                )
                .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.listNoteSize))
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .padding(FlowsSettingsMetrics.listItemInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .fill(isCurrent ? Theme.Color.surfaceSelected.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    // MARK: - Flow actions

    private func newFlow() {
        let name = FlowsPage.unusedName("New flow", among: flows.flows)
        perform("create") { [state, flows] in
            let slug = try await flows.createFlow(named: name)
            state.flow = slug
            state.open(nil)
        }
    }

    private func rename() {
        guard let flow = shownFlow else { return }
        let name = state.newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != flow.name else { return }
        perform("rename") { [flows] in try await flows.renameFlow(flow.slug, to: name) }
    }

    private func deleteShown() {
        guard let flow = shownFlow, flow.slug != flows.defaultFlow?.slug else { return }
        perform("delete") { [state, flows] in
            try await flows.deleteFlow(flow.slug)
            state.flow = nil
            state.open(nil)
        }
    }

    private func perform(_ action: String, _ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch {
                Self.log.error(
                    "Flow \(action, privacy: .public) failed: \(String(describing: error), privacy: .private)"
                )
            }
        }
    }
}

/// The flow picked: its head with where it is used and its menus, broken files, then its lines.
private struct FlowDetail: View {
    var model: SettingsModel
    var flow: Flow
    @Environment(\.settingsFonts) private var fonts

    private var flows: FlowsStore { model.app.flows }
    private var state: FlowsPageState { model.flowsPage }
    private var isDefault: Bool { flow.slug == flows.defaultFlow?.slug }

    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    var body: some View {
        VStack(alignment: .leading, spacing: FlowsSettingsMetrics.headGap) {
            head.zIndex(
                isOpen(Menu.add) || isOpen(Menu.imports) || isOpen(Menu.actions) || isOpen(Menu.projects) ? 1 : 0
            )
            if let opened = state.agentOpened, opened.flow == flow.slug {
                agentOpenedLine(opened)
            }
            if let note = state.importNote, note.flow == flow.slug {
                Text(note.text)
                    .font(fonts.small)
                    .foregroundStyle((note.isProblem ? Theme.Color.statusError : Theme.Color.textMuted).color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let issues = FlowsPage.issues(flows.issues, of: flow.slug, flows: flows.flows)
            if !issues.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
                    ForEach(issues, id: \.self) { issue in
                        issueLine(issue)
                    }
                }
            }
            let layout = FlowsPage.layout(of: shownLines)
            if layout.hasSets {
                setsGroup(layout)
            }
            ForEach(layout.sections) { section in
                SettingsGroup(title: section.group.title, spacing: DesignTokens.Space.s6) {
                    VStack(spacing: DesignTokens.Space.s2) {
                        ForEach(keyedRows(section), id: \.key) { keyed in
                            FlowLineRow(model: model, flow: flow, row: keyed.row, actions: lineActions)
                                .zIndex(state.openLine == keyed.row.line.id ? 1 : 0)
                        }
                    }
                    .flowLinesBox()
                }
                .zIndex(section.rows.contains { $0.line.id == state.openLine } ? 1 : 0)
            }
            if layout.isEmpty {
                Text(
                    "Nothing here yet: claude works as it does without Drakkar. Talk it through with ✻ Edit with claude, or use + Add or Import."
                )
                .font(fonts.field)
                .lineSpacing(SettingsMetrics.editorLine - DesignTokens.Text.small.lineHeight)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(FlowsSettingsMetrics.emptyPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
                        .strokeBorder(
                            Theme.Color.borderControl.color,
                            style: StrokeStyle(lineWidth: 1, dash: FlowsSettingsMetrics.emptyDash)
                        )
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alert(
            "Delete the set “\(deletingSet?.name ?? "")” and its lines?",
            isPresented: Binding(
                get: { deletingSet != nil },
                set: { if !$0 { state.deletingSet = nil } }
            )
        ) {
            Button("Delete", role: .destructive) { deleteSet() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Their texts stay in the history. Ungroup keeps the lines instead.")
        }
        .alert("Import a Claude plugin from git", isPresented: Bindable(state).isAskingGit) {
            TextField("URL or owner/repo", text: Bindable(state).gitSource)
            Button("Import") { importFromGit() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A repository with .claude-plugin/plugin.json at the top. Update pulls it again later.")
        }
        .alert(
            state.pluginQuestion?.title ?? "",
            isPresented: Binding(
                get: { state.pluginQuestion != nil },
                set: { if !$0 { state.pluginQuestion = nil } }
            ),
            presenting: state.pluginQuestion
        ) { question in
            Button("Allow") { answer(question, allowing: true) }
            Button("Cancel", role: .cancel) { answer(question, allowing: false) }
        } message: { question in
            Text(question.message)
        }
        .sheet(
            isPresented: Binding(
                get: { state.homeItems != nil },
                set: { if !$0 { state.homeItems = nil } }
            )
        ) {
            ClaudeHomeSheet(
                flowName: flow.name,
                items: state.homeItems ?? [],
                picked: Bindable(state).homePicked,
                add: addPickedHomeItems,
                cancel: { state.homeItems = nil }
            )
            .environment(\.settingsFonts, fonts)
        }
    }

    /// The flow's lines and sets with the new line or set + Add opened, until the flow has it.
    private var shownLines: Flow {
        var shown = flow
        if let draft = state.draft, draft.flow == flow.slug, flow.line(draft.line.id) == nil {
            shown.lines.append(draft.line)
        }
        if let draft = state.setDraft, draft.flow == flow.slug, flow.set(draft.set.id) == nil {
            shown.sets.append(draft.set)
        }
        return shown
    }

    private func keyedRows(_ section: FlowSection) -> [FlowKeyedRow] {
        section.rows.map { FlowKeyedRow(row: $0, flow: flow.slug, state: state) }
    }

    private var lineActions: FlowLineActions {
        FlowLineActions(save: save, allow: allow, remove: remove, revert: revert)
    }

    /// SETS: the sets, then the imported plugins, in one box.
    private func setsGroup(_ layout: FlowLayout) -> some View {
        let setActions = FlowSetActions(
            save: saveSet,
            ungroup: ungroupSet,
            delete: { state.deletingSet = $0.id },
            export: exportSet
        )
        let lines = layout.sets.flatMap(\.lines).map(\.id)
        let isRaised =
            state.openSet != nil || state.openLine.map(lines.contains) == true
            || model.openMenu?.hasPrefix(FlowBlockMenu.prefix) == true
        return SettingsGroup(title: "SETS", spacing: DesignTokens.Space.s6) {
            VStack(spacing: DesignTokens.Space.s2) {
                ForEach(layout.sets.map { (key: setKey($0.set), block: $0) }, id: \.key) { keyed in
                    FlowSetBlockView(
                        model: model,
                        flow: flow,
                        block: keyed.block,
                        actions: lineActions,
                        setActions: setActions
                    )
                    .zIndex(isBlockRaised(keyed.block.set.id, lines: keyed.block.lines) ? 1 : 0)
                }
                ForEach(layout.plugins) { block in
                    FlowPluginBlockView(model: model, flow: flow, block: block, actions: lineActions)
                        .zIndex(model.openMenu == FlowBlockMenu.prefix + "plugin:" + block.line.id ? 1 : 0)
                }
            }
            .flowLinesBox()
        }
        .zIndex(isRaised ? 1 : 0)
    }

    private func isBlockRaised(_ set: String, lines: [FlowLine]) -> Bool {
        state.openSet == set || lines.contains { $0.id == state.openLine }
            || model.openMenu?.hasPrefix(FlowBlockMenu.prefix + set) == true
    }

    /// The set's identity: a new set keeps its block once saved, so the Name field keeps focus.
    private func setKey(_ set: FlowSet) -> String {
        guard let draft = state.setDraft, draft.flow == flow.slug, draft.set.id == set.id else { return set.id }
        return FlowsPage.draftID
    }

    private var deletingSet: FlowSet? {
        state.deletingSet.flatMap(flow.set)
    }

    // MARK: - Head

    private enum Menu {
        static let add = "flows.add"
        static let imports = "flows.import"
        static let actions = "flows.actions"
        static let projects = "flows.projects"
    }

    private func isOpen(_ menu: String) -> Bool { model.openMenu == menu }

    private func toggle(_ menu: String) {
        model.openMenu = isOpen(menu) ? nil : menu
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s10) {
            HStack(spacing: DesignTokens.Space.s8) {
                Text(flow.name).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color).lineLimit(1)
                Spacer(minLength: DesignTokens.Space.s8)
                editWithAgentButton
                headButton(Menu.add, highlighted: model.isHighlighted(.flowLines)) {
                    HStack(spacing: DesignTokens.Space.s6) {
                        Text("+ Add").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                        chevron
                    }
                    .padding(.horizontal, DesignTokens.Space.s10)
                }
                .settingsMenu(isOpen: isOpen(Menu.add), alignment: .topTrailing, below: DesignTokens.Size.controlSm) {
                    SettingsMenu(items: addItems, width: FlowsSettingsMetrics.addMenuWidth, pick: add)
                }
                .id(SettingsKey.flowLines.rawValue)
                headButton(Menu.imports, highlighted: false) {
                    HStack(spacing: DesignTokens.Space.s6) {
                        Text("Import").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                        chevron
                    }
                    .padding(.horizontal, DesignTokens.Space.s10)
                }
                .settingsMenu(
                    isOpen: isOpen(Menu.imports),
                    alignment: .topTrailing,
                    below: DesignTokens.Size.controlSm
                ) {
                    SettingsMenu(items: importItems, width: FlowsSettingsMetrics.importMenuWidth, pick: importFrom)
                }
                headButton(Menu.actions, highlighted: false) {
                    SettingsIcon(data: Icon.more.pathData)
                        .icon(
                            size: FlowsSettingsMetrics.moreIcon,
                            color: Theme.Color.textBody.color,
                            lineWidth: Icon.more.strokeWidth
                        )
                        .frame(width: DesignTokens.Size.controlSm)
                }
                .help("Rename, duplicate, default, export, delete")
                .settingsMenu(
                    isOpen: isOpen(Menu.actions),
                    alignment: .topTrailing,
                    below: DesignTokens.Size.controlSm
                ) {
                    SettingsMenu(items: actionItems, width: FlowsSettingsMetrics.flowMenuWidth, pick: act)
                }
            }
            // The head's menus hang over the Projects… line below.
            .zIndex(isOpen(Menu.add) || isOpen(Menu.imports) || isOpen(Menu.actions) ? 1 : 0)
            HStack(spacing: DesignTokens.Space.s10) {
                Text(FlowsPage.usedText(isDefault: isDefault, projects: flows.projectNames(following: flow.slug)))
                    .foregroundStyle(Theme.Color.textMuted.color)
                Button {
                    toggle(Menu.projects)
                } label: {
                    Text("Projects…")
                        .foregroundStyle(Theme.Color.accentText.color)
                        .background(model.isHighlighted(.flowProjects) ? Theme.Color.searchMatch.color : Color.clear)
                }
                .settingsButtonStyle()
                .help("Which projects start claude with this flow")
                .settingsMenu(
                    isOpen: isOpen(Menu.projects),
                    below: DesignTokens.Text.small.lineHeight,
                    gap: DesignTokens.Space.s6
                ) {
                    SettingsMenu(
                        items: projectItems,
                        width: FlowsSettingsMetrics.projectsWidth,
                        footnote: FlowsPage.projectsFootnote(isDefault: isDefault)
                    ) { id in
                        guard let choice = flows.projectChoices(for: flow.slug).first(where: { $0.id == id }),
                            choice.canToggle
                        else { return }
                        flows.toggleProject(choice.root, in: flow.slug)
                    }
                }
            }
            .font(fonts.small)
            .id(SettingsKey.flowProjects.rawValue)
        }
    }

    /// `✻ Edit with claude`: the accent button of the head, built from the agent it opens; grey
    /// without a project window to open in.
    private var editWithAgentButton: some View {
        let enabled = model.app.hasProjectWindow
        let agent = FlowEditor.agent
        return Button {
            model.openMenu = nil
            model.edit(flow, with: agent)
        } label: {
            HStack(spacing: DesignTokens.Space.s6) {
                Text(agent.mark).font(fonts.field)
                Text(FlowEditor.buttonTitle(agent: agent)).font(fonts.field).fontWeight(.semibold)
            }
            .foregroundStyle((enabled ? Theme.Color.backdrop : Theme.Color.textFaint).color)
            .padding(.horizontal, DesignTokens.Space.s12)
            .frame(height: DesignTokens.Size.controlSm)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .fill((enabled ? Theme.Color.accent : Theme.Color.surfaceSelected).color)
            )
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .disabled(!enabled)
        .help(
            enabled
                ? "Opens \(agent.name) in the project window to change this flow together" : "Open a project first"
        )
    }

    /// `✻ claude opened in drakkar, new tab “flow: Mine” · Go to tab`.
    private func agentOpenedLine(_ opened: FlowsPageState.AgentTab) -> some View {
        HStack(spacing: DesignTokens.Space.s8) {
            Text(opened.agent.mark).foregroundStyle(Theme.Color.accent.color)
            Text(
                "\(opened.agent.name) opened in \(opened.project), new tab “\(FlowEditor.tabTitle(flowName: flow.name))”"
            )
            .foregroundStyle(Theme.Color.textBody.color)
            SettingsLink(title: "Go to tab") { model.showAgentTab(opened) }
                .help("Brings that window and tab to the front")
        }
        .font(fonts.small)
    }

    private var chevron: some View {
        SettingsIcon(data: Icon.chevronDown.pathData)
            .icon(
                size: FlowsSettingsMetrics.chevron,
                color: Theme.Color.textMuted.color,
                lineWidth: Icon.chevronDown.strokeWidth
            )
    }

    private func headButton(
        _ menu: String,
        highlighted: Bool,
        @ViewBuilder label: () -> some View
    ) -> some View {
        Button {
            toggle(menu)
        } label: {
            label()
                .frame(height: DesignTokens.Size.controlSm)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .fill(
                            isOpen(menu)
                                ? Theme.Color.surfaceSelected.color
                                : highlighted ? Theme.Color.searchMatch.color : Color.clear
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
    }

    private var addItems: [SettingsMenuItem] {
        FlowDetailMenus.addItems + [
            SettingsMenuItem(
                id: FlowDetailMenus.setItem,
                label: "A set",
                note: "Sets",
                help: "An empty set, open to name; lines join it with their Set field",
                startsSection: true
            )
        ]
    }

    private var actionItems: [SettingsMenuItem] {
        [
            SettingsMenuItem(id: "rename", label: "Rename…"),
            SettingsMenuItem(id: "duplicate", label: "Duplicate", help: "A copy of this flow with all its lines"),
            SettingsMenuItem(
                id: "default",
                label: isDefault ? "Default flow" : "Set as default",
                help: "Projects without their own flow start with it",
                isEnabled: !isDefault
            ),
            SettingsMenuItem(
                id: "export",
                label: "Export as Claude plugin…",
                help: "A plugin folder that works without Drakkar; share it or put it in a marketplace",
                startsSection: true
            ),
            SettingsMenuItem(
                id: "delete",
                label: "Delete flow…",
                help: isDefault
                    ? "The default flow stays; make another the default first"
                    : "Asks first. Its projects go back to the default",
                isEnabled: !isDefault,
                isDanger: true,
                startsSection: true
            ),
        ]
    }

    private var projectItems: [SettingsMenuItem] {
        flows.projectChoices(for: flow.slug).map { choice in
            SettingsMenuItem(
                id: choice.id,
                label: choice.name,
                note: choice.note.isEmpty ? nil : choice.note,
                help: choice.canToggle ? nil : "Give it a flow of its own to take it off the default",
                isTicked: choice.isTicked
            )
        }
    }

    private func add(_ id: String) {
        model.openMenu = nil
        if id == FlowDetailMenus.setItem {
            state.addSet(to: flow.slug)
            return
        }
        guard let addition = FlowDetailMenus.addition(id) else { return }
        state.add(addition, to: flow.slug)
    }

    private func act(_ id: String) {
        model.openMenu = nil
        let flow = flow
        switch id {
        case "rename":
            state.newName = flow.name
            state.isRenaming = true
        case "duplicate":
            let name = FlowsPage.unusedName(flow.name + " copy", among: flows.flows)
            perform("duplicate") { [state, flows] in
                state.flow = try await flows.duplicateFlow(flow.slug, named: name)
                state.open(nil)
            }
        case "default":
            Task { [flows] in await flows.setDefaultFlow(flow.slug) }
        case "delete":
            state.isDeleting = true
        case "export":
            exportFlow()
        default:
            break
        }
    }

    // MARK: - Import and Export

    private var importItems: [SettingsMenuItem] {
        [
            SettingsMenuItem(
                id: "folder",
                label: "Claude plugin from a folder…",
                note: "Added to this flow under Sets, as it is.",
                noteBelow: true
            ),
            SettingsMenuItem(
                id: "git",
                label: "Claude plugin from git…",
                note: "A repository URL or owner/repo; Update pulls it again.",
                noteBelow: true
            ),
            SettingsMenuItem(
                id: "home",
                label: "Agents and skills from ~/.claude…",
                note: "Pick which become roles and skills here; the originals stay.",
                noteBelow: true
            ),
        ]
    }

    private func importFrom(_ id: String) {
        model.openMenu = nil
        state.importNote = nil
        switch id {
        case "folder":
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = "Import"
            panel.message = "A Claude plugin: a folder with .claude-plugin/plugin.json"
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            let slug = flow.slug
            stage(in: slug) { [flows] in try await flows.stagePlugin(folder: folder) }
        case "git":
            state.gitSource = ""
            state.isAskingGit = true
        case "home":
            let slug = flow.slug
            Task { [state, flows] in
                let items = await flows.claudeHomeItems()
                guard !items.isEmpty else {
                    state.importNote = .init(
                        flow: slug,
                        text: "Nothing in ~/.claude/agents, skills or commands.",
                        isProblem: false
                    )
                    return
                }
                state.homePicked = []
                state.homeItems = items
            }
        default:
            break
        }
    }

    /// Clones the repository typed in the git question.
    func importFromGit() {
        let source = state.gitSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        state.importNote = .init(flow: flow.slug, text: "Getting \(source)…", isProblem: false)
        stage(in: flow.slug) { [flows] in try await flows.stagePlugin(git: source) }
    }

    /// Stages a plugin, then adds it, or first asks Allow when it runs something.
    private func stage(in slug: String, _ work: @escaping () async throws -> FlowPluginStage) {
        Task { [state, flows] in
            do {
                let stage = try await work()
                if stage.contents.needsAllow {
                    state.importNote = nil
                    state.pluginQuestion = FlowPluginQuestion(flow: slug, stage: stage)
                } else {
                    try await flows.addPlugin(stage, to: slug, allowing: false)
                    state.importNote = .init(flow: slug, text: "Added \(stage.contents.name).", isProblem: false)
                }
            } catch {
                Self.log.error("Flow import failed: \(String(describing: error), privacy: .private)")
                state.importNote = .init(
                    flow: slug,
                    text: FlowsPage.importProblem(error, action: "import"),
                    isProblem: true
                )
            }
        }
    }

    /// The answer to the Allow question: add or allow, or drop the staged copy.
    func answer(_ question: FlowPluginQuestion, allowing: Bool) {
        state.pluginQuestion = nil
        Task { [state, flows] in
            do {
                if let stage = question.stage {
                    guard allowing else {
                        await flows.discardPlugin(stage)
                        return
                    }
                    try await flows.addPlugin(stage, to: question.flow, allowing: true)
                    state.importNote = .init(
                        flow: question.flow,
                        text: "Added \(stage.contents.name).",
                        isProblem: false
                    )
                } else if let plugin = question.plugin, allowing {
                    try await flows.allowPlugin(plugin)
                }
            } catch {
                Self.log.error("Flow import failed: \(String(describing: error), privacy: .private)")
                if let stage = question.stage { await flows.discardPlugin(stage) }
                state.importNote = .init(
                    flow: question.flow,
                    text: FlowsPage.importProblem(error, action: "import"),
                    isProblem: true
                )
            }
        }
    }

    /// Copies the picked agents and skills of `~/.claude` into the flow.
    func addPickedHomeItems() {
        let picked = (state.homeItems ?? []).filter { state.homePicked.contains($0.id) }
        state.homeItems = nil
        guard !picked.isEmpty else { return }
        let slug = flow.slug
        Task { [state, flows] in
            do {
                try await flows.add(picked, to: slug)
                state.importNote = .init(
                    flow: slug,
                    text: "Added \(picked.count) from ~/.claude; the originals stay as they are.",
                    isProblem: false
                )
            } catch {
                Self.log.error("Flow import failed: \(String(describing: error), privacy: .private)")
                state.importNote = .init(
                    flow: slug,
                    text: FlowsPage.importProblem(error, action: "add"),
                    isProblem: true
                )
            }
        }
    }

    private func exportFlow() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = flow.slug
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "A Claude plugin folder that works without Drakkar"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let slug = flow.slug
        Task { [state, flows] in
            do {
                try await flows.export(slug, to: folder)
                state.importNote = .init(
                    flow: slug,
                    text: "Exported to \(folder.path(percentEncoded: false)).",
                    isProblem: false
                )
            } catch {
                Self.log.error("Flow export failed: \(String(describing: error), privacy: .private)")
                state.importNote = .init(
                    flow: slug,
                    text: FlowsPage.importProblem(error, action: "export"),
                    isProblem: true
                )
            }
        }
    }

    // MARK: - Sets

    /// Saves `set` from the page; a new set gets its id from its name first, and the line New set…
    /// was picked in moves into it.
    private func saveSet(_ set: FlowSet) {
        let flow = flow
        guard let save = state.setToSave(set, in: flow) else { return }
        let moving = save.moving.flatMap(flow.line)
        setChange("save", set: save.set.id) { [flows] in
            try await flows.saveSet(save.set, in: flow.slug)
            if var line = moving {
                line.set = save.set.id
                try await flows.saveLine(line, in: flow.slug, approvedByUser: false)
            }
        }
    }

    private func ungroupSet(_ set: FlowSet) {
        state.removeSet(set.id, in: flow.slug)
        guard flow.set(set.id) != nil else { return }
        let slug = flow.slug
        setChange("ungroup", set: set.id) { [flows] in try await flows.deleteSet(set.id, in: slug, keepLines: true) }
    }

    private func deleteSet() {
        guard let id = state.deletingSet else { return }
        state.deletingSet = nil
        state.removeSet(id, in: flow.slug)
        guard flow.set(id) != nil else { return }
        let slug = flow.slug
        setChange("delete", set: id) { [flows] in try await flows.deleteSet(id, in: slug, keepLines: false) }
    }

    private func exportSet(_ set: FlowSet) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = set.id
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "“\(set.name)” as a Claude plugin folder that works without Drakkar"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let slug = flow.slug
        Task { [state, flows] in
            do {
                try await flows.export(set: set.id, in: slug, to: folder)
                state.importNote = .init(
                    flow: slug,
                    text: "Exported \(set.name) to \(folder.path(percentEncoded: false)).",
                    isProblem: false
                )
            } catch {
                Self.log.error("Set export failed: \(String(describing: error), privacy: .private)")
                state.importNote = .init(
                    flow: slug,
                    text: FlowsPage.importProblem(error, action: "export"),
                    isProblem: true
                )
            }
        }
    }

    /// Runs a change of set `id`; a failure opens the set and shows why under its fields.
    private func setChange(_ action: String, set id: String, _ work: @escaping () async throws -> Void) {
        let problemID = FlowSetActions.problemID(id)
        let slug = flow.slug
        Task { [state, model] in
            do {
                try await work()
                if state.problem?.line == problemID { state.problem = nil }
            } catch {
                Self.log.error(
                    "Set \(action, privacy: .public) failed: \(String(describing: error), privacy: .private)"
                )
                if state.openSet != id { state.openSet(id, in: slug) }
                state.problem = FlowsPage.problem(
                    error,
                    action: action,
                    line: problemID,
                    flowsFolder: model.flowsFolder
                )
            }
        }
    }

    // MARK: - Lines

    /// Saves `line` from the page; a new line gets its file name from its title first.
    ///
    /// Only a change of what the line runs allows it to run: a line waiting for Allow stays waiting
    /// when its name, switch or time limit changes.
    private func save(_ line: FlowLine) {
        let flow = flow
        guard let line = state.lineToSave(line, in: flow) else { return }
        let approves = FlowsPage.approves(line, replacing: flow.line(line.id), inFlow: flow.slug)
        change("save", line: line.id) { [flows] in
            try await flows.saveLine(line, in: flow.slug, approvedByUser: approves)
        }
    }

    /// Saves `line` as its editor opened it; one that was waiting for Allow then waits again.
    private func revert(_ line: FlowLine, wasWaiting: Bool) {
        let flow = flow
        guard let line = state.lineToSave(line, in: flow) else { return }
        let approves = FlowsPage.revertApproves(
            line,
            replacing: flow.line(line.id),
            inFlow: flow.slug,
            wasWaiting: wasWaiting
        )
        change("save", line: line.id) { [flows] in
            try await flows.saveLine(line, in: flow.slug, approvedByUser: approves)
        }
    }

    private func allow(_ line: FlowLine) {
        if case .plugin = line.kind {
            // A plugin is allowed after the question that shows what it runs.
            if let plugin = flows.pluginStatuses(of: flow)[line.id]?.plugin {
                state.pluginQuestion = FlowPluginQuestion(flow: flow.slug, plugin: plugin)
            }
            return
        }
        let slug = flow.slug
        // The row's own line: Allow approves only the command the row shows.
        change("allow", line: line.id) { [flows] in try await flows.approveLine(line.id, in: slug, as: line) }
    }

    private func remove(_ line: FlowLine) {
        state.remove(line.id, in: flow.slug)
        guard flow.line(line.id) != nil else { return }
        let slug = flow.slug
        if case .plugin = line.kind {
            change("remove", line: line.id) { [flows] in try await flows.removePlugin(line: line.id, in: slug) }
            return
        }
        change("delete", line: line.id) { [flows] in try await flows.deleteLine(line.id, in: slug) }
    }

    /// Runs a change of line `id`; a failure opens the line and shows why in it.
    private func change(_ action: String, line id: String, _ work: @escaping () async throws -> Void) {
        Task { [state, model] in
            do {
                try await work()
                if state.problem?.line == id { state.problem = nil }
            } catch {
                Self.log.error(
                    "Flow \(action, privacy: .public) failed: \(String(describing: error), privacy: .private)"
                )
                if state.openLine != id { state.open(id) }
                state.problem = FlowsPage.problem(error, action: action, line: id, flowsFolder: model.flowsFolder)
            }
        }
    }

    private func issueLine(_ issue: FlowIssue) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text("\(issue.file): \(issue.message)" + (issue.isSkippedFile ? "" : " · the last good version is in use"))
                .foregroundStyle(Theme.Color.statusWaiting.color)
                .fixedSize(horizontal: false, vertical: true)
            if let folder = model.flowsFolder {
                SettingsLink(title: "Reveal in Finder") { model.reveal(folder.appending(path: issue.file)) }
            }
        }
        .font(fonts.small)
    }

    private func perform(_ action: String, _ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch {
                Self.log.error(
                    "Flow \(action, privacy: .public) failed: \(String(describing: error), privacy: .private)"
                )
            }
        }
    }
}

/// Menus of the flow shared by its head and its sets.
enum FlowDetailMenus {
    /// The id of + Add › A set.
    static let setItem = "set"

    /// + Add's kinds of line, by index.
    static var addItems: [SettingsMenuItem] {
        FlowAddition.allCases.enumerated().map { index, addition in
            SettingsMenuItem(
                id: "\(index)",
                label: addition.label,
                note: addition.group.name,
                help: "An empty line under “\(addition.group.name)”, open to fill in",
                startsSection: addition.startsSection
            )
        }
    }

    /// The kind of line of item `id` of ``addItems``.
    static func addition(_ id: String) -> FlowAddition? {
        guard let index = Int(id), FlowAddition.allCases.indices.contains(index) else { return nil }
        return FlowAddition.allCases[index]
    }
}

extension View {
    /// The box around a group's lines: dark, with a hairline border.
    func flowLinesBox() -> some View {
        padding(FlowsSettingsMetrics.linesPadding)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color)
            )
    }
}

extension SettingsModel {
    /// Shows a flow file in Finder, or the nearest folder of it that exists.
    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([app.flows.nearestExisting(to: url)])
    }
}
