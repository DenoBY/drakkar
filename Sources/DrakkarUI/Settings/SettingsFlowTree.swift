import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The tree of a flow on the left of Settings › Flows: what every agent gets, then a section of each agent, its lines
/// over its groups; `+ Add ▾` at the bottom, beside it which agent's section shows; its right edge drags its width.
struct FlowTreeView: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    @State private var dragStart: Double?
    @Environment(\.settingsFonts) private var fonts

    private var state: FlowsPageState { model.flowsPage }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(sections) { section in
                            FlowTreeHeader(section: section, isFirst: section.id == sections.first?.id)
                            ForEach(rows(of: section), id: \.node.id) { row in
                                FlowTreeRow(model: model, ui: ui, flow: flow, row: row).id(row.node.id)
                            }
                        }
                    }
                    .padding(FlowsSettingsMetrics.treeInsets)
                    .chromeScrollers()
                }
                // A row selected from the right side or a menu comes into view, as in a tree.
                .onChange(of: state.selection) { _, selection in
                    guard let selection else { return }
                    scroller.scrollTo(selection.key)
                }
                .onAppear {
                    guard let selection = state.selection else { return }
                    // After the first layout, which has no rows to scroll to yet.
                    Task { scroller.scrollTo(selection.key) }
                }
            }
            FlowFooter {
                addButton
                Spacer(minLength: 0)
                if agents.count > 1 { filterButton }
            }
        }
        // The divider is drawn under the rows, so + Add's menu, wider than the tree, covers it.
        .background(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
        .background(Theme.Color.surfaceSidebar.color)
        .overlay(alignment: .trailing) {
            if ![FlowMenu.add, FlowMenu.agents].contains(model.openMenu) { grip }
        }
        .treeKeys(isActive: model.openMenu == nil && !model.isDialogShown) { key in
            state.press(key, among: sections.flatMap(rows), in: flow.slug)
        }
    }

    private var agents: [AgentKind] { model.app.flows.sectionAgents(of: flow) }

    private var sections: [FlowTreeSection] { state.tree(of: flow, flows: model.app.flows) }

    private func rows(of section: FlowTreeSection) -> [FlowTreeRowModel] {
        FlowTreeRowModel.rows(of: section.rows) { state.isExpanded($0, in: flow.slug) }
    }

    private var grip: some View {
        Color.clear
            .frame(width: FlowsSettingsMetrics.grip)
            .contentShape(Rectangle())
            .offset(x: FlowsSettingsMetrics.grip / 2)
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { drag in
                        let start = dragStart ?? state.treeWidth
                        dragStart = start
                        state.resizeTree(to: start + drag.translation.width)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .accessibilityHidden(true)
    }

    // MARK: - + Add

    private var addButton: some View {
        KitButton(
            title: SettingsKey.flowLines.label,
            icon: .plus,
            opensMenu: true,
            isOpen: model.openMenu == FlowMenu.add,
            highlighted: model.isHighlighted(.flowLines)
        ) {
            ui.endEditing()
            model.openMenu = model.openMenu == FlowMenu.add ? nil : FlowMenu.add
        }
        .accessibilityLabel(SettingsKey.flowLines.label)
        .settingsMenu(
            isOpen: model.openMenu == FlowMenu.add,
            alignment: .bottomLeading,
            below: Metrics.dialogButtonHeight,
            opensUp: true
        ) {
            SettingsMenu(
                items: FlowAddMenu.items(agents: agents) + [FlowAddMenu.group],
                width: FlowsSettingsMetrics.addMenuWidth,
                leadingSlot: true,
                pick: add
            )
        }
        .id(SettingsKey.flowLines.rawValue)
    }

    private static let allAgents = "all"

    /// Which agent's section shows beside Shared: together, all that agent gets.
    private var filterButton: some View {
        KitButton(
            title: state.agentFilter?.displayName ?? "All agents",
            style: .plain,
            size: .small,
            opensMenu: true,
            isOpen: model.openMenu == FlowMenu.agents
        ) {
            ui.endEditing()
            model.openMenu = model.openMenu == FlowMenu.agents ? nil : FlowMenu.agents
        }
        .settingsMenu(
            isOpen: model.openMenu == FlowMenu.agents,
            alignment: .bottomTrailing,
            below: DesignTokens.Size.s24,
            opensUp: true
        ) {
            SettingsMenu(items: filterItems, width: FlowsSettingsMetrics.agentsMenuWidth, leadingSlot: true) { id in
                model.openMenu = nil
                state.filter(by: agents.first { $0.rawValue == id }, in: flow, flows: model.app.flows)
            }
        }
    }

    private var filterItems: [SettingsMenuItem] {
        [SettingsMenuItem(id: Self.allAgents, label: "All agents", isCurrent: state.agentFilter == nil)]
            + agents.map { agent in
                SettingsMenuItem(
                    id: agent.rawValue,
                    label: agent.displayName,
                    isCurrent: state.agentFilter == agent
                )
            }
    }

    private func add(_ id: String) {
        model.openMenu = nil
        if let row = Self.add(id, to: flow.slug, state: state) { ui.renaming = row }
    }

    /// Adds what item `id` of + Add names at the top level of a flow, whatever the tree has selected.
    ///
    /// A group's own menu adds into the group.
    ///
    /// - Parameters:
    ///   - id: The item picked.
    ///   - flow: The slug of the flow.
    ///   - state: The page, which keeps the new line or group until it is named.
    /// - Returns: The new row, whose name takes the keyboard; `nil` for an item that adds nothing.
    static func add(_ id: String, to flow: String, state: FlowsPageState) -> FlowSelection? {
        FlowAddMenu.add(id, into: nil, of: flow, state: state)
    }
}

/// The items of + Add and of Add to in a group's menu, and what picking one of them adds.
enum FlowAddMenu {
    static let group = SettingsMenuItem(id: "group", label: "Group", startsSection: true, icon: .folder)

    /// A line of each kind under the name of the section it goes to: Shared, then each of `agents`.
    static func items(agents: [AgentKind]) -> [SettingsMenuItem] {
        ([nil] + agents.map(Optional.some)).enumerated().flatMap { index, agent in
            let title = FlowsPage.sectionTitle(agent)
            let head = SettingsMenuItem(id: "head/\(title)", label: title, startsSection: index > 0, isHeader: true)
            return [head]
                + FlowAddition.all(of: agent).map { addition in
                    SettingsMenuItem(id: id(of: addition), label: addition.label, icon: FlowIcon.of(addition.kind))
                }
        }
    }

    private static func id(of addition: FlowAddition) -> String {
        FlowPlace.folder(of: addition.kind, for: addition.agent)
    }

    /// Adds what item `id` of the menu names to a flow: a new line, or a new group.
    ///
    /// - Parameters:
    ///   - id: The item picked.
    ///   - group: The group a new line goes into; `nil` for none.
    ///   - flow: The slug of the flow.
    ///   - state: The page, which keeps the new line or group until it is named.
    /// - Returns: The new row, whose name takes the keyboard; `nil` for an item that adds nothing.
    static func add(_ id: String, into group: String?, of flow: String, state: FlowsPageState) -> FlowSelection? {
        if id == Self.group.id {
            state.addGroup(to: flow)
            return state.selection
        }
        let additions = ([nil] + AgentKind.agents.map(Optional.some)).flatMap(FlowAddition.all)
        guard let addition = additions.first(where: { Self.id(of: $0) == id }) else { return nil }
        state.add(addition, to: flow, group: group)
        return state.selection
    }
}

private struct FlowTreeHeader: View {
    var section: FlowTreeSection
    var isFirst: Bool
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            if let agent = section.agent { Text.agentMark(agent, font: fonts.nsFont(DesignTokens.Text.row)) }
            Text(section.title.uppercased())
                .font(fonts.caps)
                .tracking(DesignTokens.Text.labelCaps.kern)
                .foregroundStyle(Theme.Color.textMuted.color)
            Spacer(minLength: DesignTokens.Space.s8)
            Text(section.folders)
                .font(fonts.monoSmall)
                .foregroundStyle(Theme.Color.textMuted.color)
        }
        .lineLimit(1)
        .padding(.leading, FlowsSettingsMetrics.rowLeading)
        .padding(.trailing, FlowsSettingsMetrics.rowTrailing)
        .padding(.top, isFirst ? DesignTokens.Space.s2 : DesignTokens.Space.s12)
        .padding(.bottom, DesignTokens.Space.s4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A row of the tree with where it stands.
struct FlowTreeRowModel {
    var node: FlowTreeNode
    var level: Int
    /// Whether it shows the rows under it.
    var isExpanded = false

    /// The row as the keys of the tree see it.
    var keyNode: TreeNode {
        TreeNode(depth: level, isFolder: !node.children.isEmpty, isExpanded: isExpanded)
    }

    /// The rows shown of a section, without the lines of collapsed groups: the one list the tree draws and its keys
    /// walk.
    static func rows(of nodes: [FlowTreeNode], isExpanded: (FlowTreeNode) -> Bool) -> [FlowTreeRowModel] {
        nodes.flatMap { node -> [FlowTreeRowModel] in
            guard !node.children.isEmpty, isExpanded(node) else { return [FlowTreeRowModel(node: node, level: 0)] }
            return [FlowTreeRowModel(node: node, level: 0, isExpanded: true)]
                + node.children.map { FlowTreeRowModel(node: $0, level: 1) }
        }
    }

    /// Where the row's content starts.
    var leading: CGFloat {
        FlowsSettingsMetrics.rowLeading + FlowsSettingsMetrics.levelStep * CGFloat(level)
    }
}

extension FlowsPageState {
    /// Acts on a key of the tree, from the row lit.
    ///
    /// - Parameters:
    ///   - key: The key pressed.
    ///   - rows: The rows the tree draws, top to bottom.
    ///   - flow: The flow they are of.
    func press(_ key: TreeKey, among rows: [FlowTreeRowModel], in flow: String) {
        let current = rows.firstIndex { isLit($0.node, in: flow) }
        switch TreeNavigation.step(key, from: current, in: rows.map(\.keyNode)) {
        case .move(let target):
            select(rows[target].node.selection)
        case .expand(let row), .collapse(let row):
            toggle(rows[row].node, in: flow)
        case nil:
            break
        }
    }
}

/// A row of the tree: chevron, checkbox, icon, the name and what it is under it; a click selects it, a right click
/// opens its menu.
private struct FlowTreeRow: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var row: FlowTreeRowModel
    @Environment(\.settingsFonts) private var fonts

    private var state: FlowsPageState { model.flowsPage }
    private var node: FlowTreeNode { row.node }
    private var isSelected: Bool { state.isLit(node, in: flow.slug) }
    private var name: String { node.name.isEmpty ? "New group" : node.name }

    var body: some View {
        HStack(spacing: 0) {
            chevron
                .frame(width: FlowsSettingsMetrics.chevron)
                .padding(.trailing, FlowsSettingsMetrics.chevronGap)
            KitCheckbox(check: node.check, waitingHelp: waitingHelp) {
                ui.endEditing()
                toggle()
            }
            .padding(.trailing, FlowsSettingsMetrics.iconGap)
            SettingsIcon(icon)
                .icon(size: FlowsSettingsMetrics.icon, color: faded(Theme.Color.textMuted).color)
                .padding(.trailing, FlowsSettingsMetrics.iconGap)
            words
            // A group's count stands at the row's right edge, as a folder's in Review: next to the
            // name it read as part of it.
            if case .group = node.item {
                Spacer(minLength: DesignTokens.Space.s8)
                Text("\(node.children.count)")
                    .font(fonts.monoSmall)
                    .foregroundStyle(faded(isSelected ? Theme.Color.textBody : Theme.Color.textMuted).color)
            }
        }
        .padding(.leading, row.leading)
        .padding(.trailing, FlowsSettingsMetrics.rowTrailing)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isSelected ? Theme.Color.surfaceSelected.color : Color.clear)
        )
        .contentShape(Rectangle())
        .clickablePointer()
        .onTapGesture { select() }
        .overlay { menuArea }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { select() }
    }

    private var height: CGFloat {
        switch node.item {
        case .line: FlowsSettingsMetrics.lineRowHeight
        case .group: FlowsSettingsMetrics.rowHeight
        }
    }

    @ViewBuilder private var chevron: some View {
        if !node.children.isEmpty {
            Button {
                ui.endEditing()
                state.toggle(node, in: flow.slug)
            } label: {
                SettingsIcon(row.isExpanded ? .chevronDown : .chevronRight)
                    .icon(size: FlowsSettingsMetrics.chevron, color: faded(Theme.Color.textMuted).color)
                    .frame(height: height)
                    .contentShape(Rectangle())
            }
            .settingsButtonStyle()
            .accessibilityLabel(row.isExpanded ? "Collapse" : "Expand")
        } else {
            Color.clear.frame(height: 1)
        }
    }

    private var icon: Icon {
        switch node.item {
        case .group: .folder
        case .line(let line): FlowIcon.of(line.kind)
        }
    }

    private var isGroup: Bool {
        if case .group = node.item { true } else { false }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: FlowsSettingsMetrics.nameGap) {
            Text(name)
                .font(fonts.font(isGroup ? DesignTokens.Text.rowStrong : DesignTokens.Text.row))
                .foregroundStyle((node.name.isEmpty ? Theme.Color.textFaint : faded(Theme.Color.textBody)).color)
                .lineLimit(1)
                .truncationMode(.tail)
            if !node.detail.isEmpty {
                Text(node.detail)
                    .font(fonts.font(DesignTokens.Text.caption))
                    .foregroundStyle(detailColor.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var detailColor: RGBA {
        if node.isWaiting { return Theme.Color.statusWaiting }
        if node.isRefused { return Theme.Color.statusError }
        return faded(isSelected ? Theme.Color.textBody : Theme.Color.textMuted)
    }

    /// `color`, or faint for a row that does nothing.
    private func faded(_ color: RGBA) -> RGBA {
        node.isOff ? Theme.Color.textFaint : color
    }

    private var waitingHelp: String {
        guard case .line(let line) = node.item else { return "Allow it first" }
        return FlowsPage.waitingSwitchHelp(model.app.flows.waitReason(of: line.id, in: flow.slug))
    }

    private func select() {
        ui.endEditing()
        model.openMenu = nil
        state.select(node.selection)
    }

    private func toggle() {
        switch node.item {
        case .group(let group):
            guard flow.group(group.id) != nil else { return }
            ui.actions.changeGroup(group.id, in: flow.slug) { $0.enabled.toggle() }
        case .line(let line):
            ui.actions.change(line.id, in: flow.slug) { $0.enabled.toggle() }
        }
    }

    // MARK: - Menu

    @ViewBuilder private var menuArea: some View {
        if let target {
            GeometryReader { geometry in
                FlowRowMenuArea(label: "Menu for \(name)") { point in
                    let origin = geometry.frame(in: .named(SettingsFlowsPage.space)).origin
                    state.selectForMenu(node)
                    ui.openMenu(of: target, at: CGPoint(x: origin.x + point.x, y: origin.y + point.y))
                }
            }
        }
    }

    private var target: FlowContextMenu.Target? {
        switch node.item {
        case .group(let group): flow.group(group.id) == nil ? nil : .group(group.id)
        case .line(let line): flow.line(line.id) == nil ? nil : .line(line.id)
        }
    }
}
