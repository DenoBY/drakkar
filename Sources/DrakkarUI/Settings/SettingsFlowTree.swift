import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The tree of a flow on the left of Settings › Flows: sets with their lines, plugins with what they
/// hold, then the lines in no set; `+ Add ▾` at the bottom; its right edge drags its width.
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
                        ForEach(rows, id: \.id) { row in
                            Group {
                                if let naming = row.naming {
                                    FlowTreeNameRow(model: model, ui: ui, flow: flow, naming: naming, row: row)
                                } else {
                                    FlowTreeRow(model: model, ui: ui, flow: flow, row: row)
                                }
                            }
                            .id(row.id)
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
                .onChange(of: state.folderCursor) { _, row in
                    if let row { scroller.scrollTo(row) }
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
            }
        }
        // The divider is drawn under the rows, so + Add's menu, wider than the tree, covers it.
        .background(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
        .background(Theme.Color.surfaceSidebar.color)
        .overlay(alignment: .trailing) {
            if model.openMenu != FlowMenu.add { grip }
        }
        .treeKeys(isActive: model.openMenu == nil && !model.isDialogShown) { key in
            state.press(key, among: rows, in: flow.slug)
        }
        // The row it stood on went: collapsed under another, or gone from the flow.
        .onChange(of: isFolderCursorGone, initial: true) { _, isGone in
            if isGone { state.folderCursor = nil }
        }
    }

    private var isFolderCursorGone: Bool {
        guard let cursor = state.folderCursor else { return false }
        return !rows.contains { $0.id == cursor }
    }

    private var rows: [FlowTreeRowModel] {
        FlowTreeRowModel.rows(
            of: state.tree(of: flow, flows: model.app.flows),
            isExpanded: { state.isExpanded($0, in: flow.slug) },
            renaming: renaming,
            newFile: newFile
        )
    }

    /// The name typed for the file of `node`.
    private func renaming(_ node: FlowTreeNode) -> FlowFileNaming? {
        guard case .file(let line, let path) = node.item, let naming = state.fileNaming, naming.flow == flow.slug,
            naming.line == line.id, naming.path == path
        else { return nil }
        return naming
    }

    /// The name typed for a new file right under `node`, a skill or a folder of it.
    private func newFile(under node: FlowTreeNode) -> FlowFileNaming? {
        guard let naming = state.fileNaming, naming.flow == flow.slug, naming.path == nil else { return nil }
        switch node.item {
        case .line(let line): return naming.line == line.id && naming.folder.isEmpty ? naming : nil
        case .folder(let line, let path): return naming.line == line.id && naming.folder == path ? naming : nil
        default: return nil
        }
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
        FlowBorderedButton(
            isOpen: model.openMenu == FlowMenu.add,
            highlighted: model.isHighlighted(.flowLines)
        ) {
            ui.endEditing()
            model.openMenu = model.openMenu == FlowMenu.add ? nil : FlowMenu.add
        } label: {
            HStack(spacing: DesignTokens.Space.s6) {
                SettingsIcon(data: Icon.plus.pathData)
                    .icon(
                        size: FlowsSettingsMetrics.smallIcon,
                        color: Theme.Color.textBody.color,
                        lineWidth: Icon.plus.strokeWidth
                    )
                Text("Add").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                FlowChevronDown()
            }
        }
        .accessibilityLabel("Add")
        .settingsMenu(
            isOpen: model.openMenu == FlowMenu.add,
            alignment: .bottomLeading,
            below: DesignTokens.Size.control,
            opensUp: true
        ) {
            SettingsMenu(items: addItems, width: FlowsSettingsMetrics.addMenuWidth, leadingSlot: true, pick: add)
        }
        .id(SettingsKey.flowLines.rawValue)
    }

    private var addItems: [SettingsMenuItem] {
        let name = flow.name.isEmpty ? flow.slug : flow.name
        return FlowAddMenu.items(
            header: "Add to \(name)",
            product: model.app.flows.dialect.product,
            withSet: true,
            hasRoles: FlowsPage.roleForNewFinish(in: flow, selected: nil) != nil
        )
    }

    private func add(_ id: String) {
        model.openMenu = nil
        let role = FlowsPage.roleForNewFinish(in: flow, selected: state.selection)
        if let row = Self.add(id, to: flow.slug, role: role, state: state) { ui.renaming = row }
    }

    /// Adds what item `id` of + Add names at the top level of a flow, whatever the tree has selected.
    ///
    /// A set's own menu adds into the set. A "Command when it finishes" line goes under `role`, in its set.
    ///
    /// - Parameters:
    ///   - id: The item picked.
    ///   - flow: The slug of the flow.
    ///   - role: The role a "Command when it finishes" line goes under (``FlowsPage/roleForNewFinish(in:selected:)``).
    ///   - state: The page, which keeps the new line or set until it is named.
    /// - Returns: The new row, whose name takes the keyboard; `nil` for an item that adds nothing.
    static func add(_ id: String, to flow: String, role: String? = nil, state: FlowsPageState) -> FlowSelection? {
        FlowAddMenu.add(id, into: nil, of: flow, role: role, state: state)
    }
}

/// The items of + Add and of Add to in a set's menu, and what picking one of them adds.
enum FlowAddMenu {
    private static let hookItem = "hook"
    private static let setItem = "set"

    /// The items of the menu: a line of each kind, Hook apart, then Set.
    ///
    /// - Parameters:
    ///   - header: The caps heading over the items; `nil` for none.
    ///   - product: The agent's program, whose events Hook takes.
    ///   - withSet: Whether Set ends the menu; a set's menu leaves it out, as sets hold no sets.
    ///   - hasRoles: Whether the flow has a role for Command when it finishes, greyed with a note without one; `nil`
    ///     leaves the item out, as a set's menu does: the line lives in the set of its role.
    /// - Returns: The items, top to bottom.
    static func items(header: String?, product: String, withSet: Bool, hasRoles: Bool? = nil) -> [SettingsMenuItem] {
        let head = header.map { [SettingsMenuItem(id: "head", label: $0, isHeader: true)] } ?? []
        let kinds = FlowAddition.allCases.enumerated().compactMap { index, addition -> SettingsMenuItem? in
            var item = SettingsMenuItem(id: "\(index)", label: addition.label, icon: FlowIcon.of(addition))
            switch addition {
            case .rawHook: return nil
            case .roleDone:
                guard let hasRoles else { return nil }
                item.isEnabled = hasRoles
                item.note = hasRoles ? nil : "add a role first"
            default: break
            }
            return item
        }
        let hook = SettingsMenuItem(
            id: hookItem,
            label: FlowAddition.rawHook.label,
            note: "any \(product) event",
            startsSection: true,
            icon: FlowIcon.hook
        )
        let set = SettingsMenuItem(id: setItem, label: "Set", startsSection: true, icon: Icon.folder.pathData)
        return head + kinds + [hook] + (withSet ? [set] : [])
    }

    /// Adds what item `id` of the menu names to a flow: a new line, or a new set at the top level.
    ///
    /// - Parameters:
    ///   - id: The item picked.
    ///   - set: The set a new line goes into; `nil` for the top level.
    ///   - flow: The slug of the flow.
    ///   - role: The role a "Command when it finishes" line goes under; without one there is none to add.
    ///   - state: The page, which keeps the new line or set until it is named.
    /// - Returns: The new row, whose name takes the keyboard; `nil` for an item that adds nothing.
    static func add(
        _ id: String,
        into set: String?,
        of flow: String,
        role: String? = nil,
        state: FlowsPageState
    ) -> FlowSelection? {
        switch id {
        case setItem:
            state.addSet(to: flow)
            return .set(FlowsPage.draftID)
        case hookItem:
            state.add(.rawHook, to: flow, set: set)
            return .line(FlowsPage.draftID)
        default:
            guard let index = Int(id), FlowAddition.allCases.indices.contains(index) else { return nil }
            let addition = FlowAddition.allCases[index]
            if addition == .roleDone {
                // It lives in its role's set, never one of its own.
                guard let role else { return nil }
                state.add(addition, to: flow, role: role)
            } else {
                state.add(addition, to: flow, set: set)
            }
            return .line(FlowsPage.draftID)
        }
    }
}

/// A row of the tree with where it stands.
struct FlowTreeRowModel {
    enum Place {
        /// A set, plugin or line, `level` steps in.
        case row
        /// A plugin's entry: no checkbox, its icon under the plugin's name.
        case pluginItem
        /// A role's finish line: its checkbox under the role's icon.
        case roleChild
        /// A file or folder of a skill folder, as the rows of the Files tree.
        case file
    }

    var node: FlowTreeNode
    var level: Int
    var place: Place
    /// How many folders of the skill a ``Place/file`` lies in.
    var depth = 0
    /// The name typed in the row: of its file, or of a new file under `node`.
    var naming: FlowFileNaming?
    /// How many rows it lies under, on whatever place it stands.
    var nesting = 0
    /// Whether it shows the rows under it.
    var isExpanded = false

    var id: String {
        if isNewName { return "new/\(node.id)" }
        return node.id
    }

    /// True for the field of a new file's name, which `node` only tells the place of.
    var isNewName: Bool {
        naming != nil && naming?.path == nil
    }

    /// The row as the keys of the tree see it.
    var keyNode: TreeNode {
        TreeNode(depth: nesting, isFolder: !node.children.isEmpty, isExpanded: isExpanded)
    }

    /// Collects the rows of a tree.
    ///
    /// A type of its own: a local function capturing the closures doesn't build in release.
    private struct RowWalk {
        let isExpanded: (FlowTreeNode) -> Bool
        let renaming: (FlowTreeNode) -> FlowFileNaming?
        let newFile: (FlowTreeNode) -> FlowFileNaming?
        var shown: [FlowTreeRowModel] = []

        mutating func add(_ node: FlowTreeNode, nesting: Int, level: Int, place: Place, depth: Int) {
            let expanded = !node.children.isEmpty && isExpanded(node)
            shown.append(
                FlowTreeRowModel(
                    node: node,
                    level: level,
                    place: place,
                    depth: depth,
                    naming: renaming(node),
                    nesting: nesting,
                    isExpanded: expanded
                )
            )
            guard expanded else { return }
            let inner = node.isFolder ? depth + 1 : 0
            let new = newFile(node).map {
                FlowTreeRowModel(node: node, level: level, place: .file, depth: inner, naming: $0)
            }
            if node.isFolder, let new { shown.append(new) }
            for (index, child) in node.children.enumerated() {
                switch child.item {
                case .file, .folder: add(child, nesting: nesting + 1, level: level, place: .file, depth: inner)
                case .pluginItem: add(child, nesting: nesting + 1, level: level, place: .pluginItem, depth: 0)
                case .line where node.item.isLine:
                    add(child, nesting: nesting + 1, level: level, place: .roleChild, depth: 0)
                default: add(child, nesting: nesting + 1, level: level + 1, place: .row, depth: 0)
                }
                // After `SKILL.md`, the first of a skill's rows.
                if index == 0, !node.isFolder, let new { shown.append(new) }
            }
        }
    }

    /// The rows shown of a tree, depth first, without the rows of collapsed ones: the one list the tree draws and its
    /// keys walk.
    ///
    /// - Parameters:
    ///   - tree: The top level of the tree.
    ///   - isExpanded: Whether a row shows the rows under it.
    ///   - renaming: The name typed for a row's own file.
    ///   - newFile: The name typed for a new file right under a row.
    /// - Returns: The rows, top to bottom.
    static func rows(
        of tree: [FlowTreeNode],
        isExpanded: @escaping (FlowTreeNode) -> Bool,
        renaming: @escaping (FlowTreeNode) -> FlowFileNaming? = { _ in nil },
        newFile: @escaping (FlowTreeNode) -> FlowFileNaming? = { _ in nil }
    ) -> [FlowTreeRowModel] {
        var walk = RowWalk(isExpanded: isExpanded, renaming: renaming, newFile: newFile)
        for node in tree {
            walk.add(node, nesting: 0, level: 0, place: .row, depth: 0)
        }
        return walk.shown
    }

    /// Where the row's content starts.
    var leading: CGFloat {
        let base = FlowsSettingsMetrics.rowLeading + FlowsSettingsMetrics.levelStep * CGFloat(level)
        switch place {
        case .row: return base
        case .roleChild: return base + FlowsSettingsMetrics.roleChildIndent
        case .pluginItem: return base + FlowsSettingsMetrics.fileIndent
        case .file: return base + FlowsSettingsMetrics.skillFileIndent + FilesMetrics.treeIndent * CGFloat(depth)
        }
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
        let shown = rows.filter { !$0.isNewName }
        let current = shown.firstIndex { isLit($0.node, in: flow) }
        switch TreeNavigation.step(key, from: current, in: shown.map(\.keyNode)) {
        case .move(let target):
            move(to: shown[target].node)
        case .expand(let row), .collapse(let row):
            toggle(shown[row].node, in: flow)
        case nil:
            break
        }
    }
}

/// The name of a file of a skill, typed in its row.
private struct FlowTreeNameRow: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var naming: FlowFileNaming
    var row: FlowTreeRowModel

    private var state: FlowsPageState { model.flowsPage }

    var body: some View {
        SettingsTreeNameRow(
            name: Binding(get: { state.fileNaming?.name ?? "" }, set: { state.typeFileName($0) }),
            isNew: naming.path == nil,
            problem: naming.problem,
            leading: row.leading,
            give: { ui.actions.applyFileName(naming.id, in: flow.slug) },
            cancel: { state.cancelFileNaming() }
        )
        .onDisappear { ui.actions.applyFileName(naming.id, in: flow.slug) }
        // Opened again, the field takes the focus again.
        .id(naming.id)
    }
}

/// A row of the tree: chevron, checkbox, icon, the name and when it acts under it; a click selects
/// it, a right click opens its menu.
private struct FlowTreeRow: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var row: FlowTreeRowModel
    @Environment(\.settingsFonts) private var fonts

    private var state: FlowsPageState { model.flowsPage }
    private var node: FlowTreeNode { row.node }
    private var isSelected: Bool { state.isLit(node, in: flow.slug) }
    /// The path in the skill of a file or folder.
    private var path: String? {
        switch node.item {
        case .file(_, let path), .folder(_, let path): path
        default: nil
        }
    }
    private var label: String { path ?? (node.name.isEmpty ? placeholderName : node.name) }

    var body: some View {
        HStack(spacing: 0) {
            if row.place == .row || row.place == .file {
                chevron
                    .frame(width: FlowsSettingsMetrics.chevron)
                    .padding(.trailing, FlowsSettingsMetrics.chevronGap)
            }
            if let check = node.check {
                FlowCheckbox(check: check, waitingHelp: waitingHelp) {
                    ui.endEditing()
                    toggle()
                }
                .padding(.trailing, FlowsSettingsMetrics.iconGap)
            }
            icon.padding(.trailing, row.place == .file ? FileIcon.nameGap : FlowsSettingsMetrics.iconGap)
            words
            // A set's count stands at the row's right edge, as a folder's in Review: next to the
            // name it read as part of it.
            if case .set = node.item {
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
        .pointerStyle(.link)
        .onTapGesture { select() }
        .overlay { menuArea }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(path ?? node.name)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { select() }
        .padding(.top, row.place == .file ? FilesMetrics.treeRowSpacing : 0)
    }

    private var height: CGFloat {
        switch node.item {
        case .line, .pluginItem: FlowsSettingsMetrics.lineRowHeight
        case .plugin: node.when.isEmpty ? FlowsSettingsMetrics.rowHeight : FlowsSettingsMetrics.lineRowHeight
        case .set, .file, .folder: FlowsSettingsMetrics.rowHeight
        }
    }

    @ViewBuilder private var chevron: some View {
        if !node.children.isEmpty {
            let isExpanded = state.isExpanded(node, in: flow.slug)
            let icon = isExpanded ? Icon.chevronDown : Icon.chevronRight
            Button {
                ui.endEditing()
                state.toggle(node, in: flow.slug)
            } label: {
                SettingsIcon(data: icon.pathData)
                    .icon(
                        size: FlowsSettingsMetrics.chevron,
                        color: faded(Theme.Color.textMuted).color,
                        lineWidth: icon.strokeWidth
                    )
                    .frame(height: height)
                    .contentShape(Rectangle())
            }
            .settingsButtonStyle()
            .accessibilityLabel(isExpanded ? "Collapse" : "Expand")
        } else {
            Color.clear.frame(height: 1)
        }
    }

    @ViewBuilder private var icon: some View {
        switch node.item {
        case .file(_, let path):
            FlowFileIcon(path: path, isExecutable: node.isExecutable, lineIcon: FilesMetrics.treeIcon)
        case .folder:
            SettingsIcon(data: Icon.folder.pathData).icon(
                size: FilesMetrics.treeIcon,
                color: faded(Theme.Color.textMuted).color
            )
        default:
            SettingsIcon(data: iconPath).icon(
                size: FlowsSettingsMetrics.icon,
                color: faded(Theme.Color.textMuted).color
            )
        }
    }

    private var iconPath: String {
        switch node.item {
        case .set, .folder: Icon.folder.pathData
        case .line(let line): FlowIcon.of(line)
        case .plugin: FlowIcon.plugin
        case .pluginItem(let entry): FlowIcon.of(entry)
        case .file: Icon.file.pathData
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: FlowsSettingsMetrics.nameGap) {
            // The tag stands 6 after the name.
            HStack(spacing: DesignTokens.Space.s4) {
                Text(node.name.isEmpty ? placeholderName : node.name)
                    .font(fonts.field)
                    .fontWeight(isBlock ? .medium : nil)
                    .foregroundStyle(nameColor.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(path ?? "")
                if let tag = node.tag {
                    Text(tag)
                        .font(fonts.font(DesignTokens.Text.monoTiny))
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .padding(FlowsSettingsMetrics.tagInsets)
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                                .strokeBorder(Theme.Color.borderControl.color)
                        )
                        .fixedSize()
                        .padding(.leading, DesignTokens.Space.s6)
                }
            }
            if !node.when.isEmpty, height == FlowsSettingsMetrics.lineRowHeight {
                Text(node.when)
                    .font(fonts.font(DesignTokens.Text.caption))
                    .foregroundStyle(whenColor.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var nameColor: RGBA {
        if node.name.isEmpty { return Theme.Color.textFaint }
        return faded(row.place == .file && isSelected ? Theme.Color.textPrimary : Theme.Color.textBody)
    }

    private var isBlock: Bool {
        switch node.item {
        case .set, .plugin: true
        default: false
        }
    }

    private var placeholderName: String {
        if case .set = node.item { return "New set" }
        return "Untitled"
    }

    private var whenColor: RGBA {
        if node.isWaiting { return Theme.Color.statusWaiting }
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
        if node.isFolder {
            state.toggle(node, in: flow.slug)
        } else {
            state.select(node.selection)
        }
    }

    private func toggle() {
        switch node.item {
        case .set(let set):
            guard flow.set(set.id) != nil else { return }
            ui.actions.changeSet(set.id, in: flow.slug) { $0.enabled.toggle() }
        case .line(let line), .plugin(let line, _):
            ui.actions.change(line.id, in: flow.slug) { $0.enabled.toggle() }
        case .pluginItem, .file, .folder:
            break
        }
    }

    // MARK: - Menu

    @ViewBuilder private var menuArea: some View {
        if let target {
            GeometryReader { geometry in
                FlowRowMenuArea(label: "Menu for \(label)") { point in
                    let origin = geometry.frame(in: .named(SettingsFlowsPage.space)).origin
                    openMenu(target, at: CGPoint(x: origin.x + point.x, y: origin.y + point.y))
                }
            }
        }
    }

    private var target: FlowContextMenu.Target? {
        switch node.item {
        case .set(let set): flow.set(set.id) == nil ? nil : .set(set.id)
        case .line(let line): flow.line(line.id) == nil ? nil : .line(line.id)
        case .file(let line, let path): flow.line(line.id) == nil ? nil : .file(line: line.id, path: path)
        case .folder(let line, let path): .folder(line: line.id, path: path)
        case .plugin, .pluginItem: nil
        }
    }

    private func openMenu(_ target: FlowContextMenu.Target, at point: CGPoint) {
        ui.endEditing()
        state.selectForMenu(node)
        ui.contextMenu = FlowContextMenu(target: target, point: point)
        switch target {
        case .line: model.openMenu = FlowMenu.lineContext
        case .set: model.openMenu = FlowMenu.setContext
        case .folder: model.openMenu = FlowMenu.folderContext
        case .file: model.openMenu = FlowMenu.fileContext
        case .history: break
        }
    }
}

extension FlowTreeNode.Item {
    /// Whether it is a line, a role among them.
    var isLine: Bool {
        if case .line = self { return true }
        return false
    }
}
