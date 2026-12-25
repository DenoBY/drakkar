import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Settings › Flows: the flow picked in the head, its tree on the left, what is selected in it on
/// the right.
///
/// It fills the page itself, outside the scroll view of the other pages: the head stays, the tree and
/// the right side run to the window's bottom with their footers pinned.
struct SettingsFlowsPage: View {
    var model: SettingsModel
    @State private var ui: FlowsPageUI
    @Environment(\.settingsFonts) private var fonts

    init(model: SettingsModel) {
        self.model = model
        _ui = State(initialValue: FlowsPageUI(model: model))
    }

    private var flows: FlowsStore { model.app.flows }
    private var state: FlowsPageState { model.flowsPage }

    /// The page's coordinate space, for menus opened at the pointer.
    static let space = "flows.page"

    var body: some View {
        VStack(spacing: 0) {
            FlowsPageHead(model: model, ui: ui, flow: ui.shownFlow)
                .zIndex(isHeadMenuOpen ? 2 : 0)
            if let flow = ui.shownFlow {
                HStack(spacing: 0) {
                    FlowTreeView(model: model, ui: ui, flow: flow)
                        .frame(width: state.treeWidth)
                        .zIndex(model.openMenu == FlowMenu.add ? 1 : 0)
                    // A tall Allow box pushes the footer off the bottom, not the name off the top.
                    FlowPane(model: model, ui: ui, flow: flow)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
        .overlay(alignment: .topLeading) { contextMenu }
        .coordinateSpace(.named(Self.space))
        .background(Theme.Color.surfaceChrome.color)
        .background(
            // ⌘D duplicates the selected line and ⌫ deletes what is selected, as the menus say.
            ZStack {
                Button("") { duplicateSelection() }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(model.isDialogShown || state.openLine == nil)
                // The Delete key types U+007F, which SwiftUI's `.delete` (U+0008) does not match.
                Button("") { deleteSelection() }
                    .keyboardShortcut(KeyEquivalent("\u{7F}"), modifiers: [])
                    .disabled(model.isDialogShown || state.selection == nil)
            }
            .hidden()
        )
        .onAppear(perform: selectFirstIfNone)
        .onChange(of: ui.shownFlow?.slug) { _, _ in selectFirstIfNone() }
        .onChange(of: ui.shownFlow.map(state.isOpenFileGone) == true, initial: true) { _, isGone in
            if isGone, let flow = ui.shownFlow { state.closeOpenFileIfGone(in: flow) }
        }
    }

    private var isHeadMenuOpen: Bool {
        [FlowMenu.flow, FlowMenu.projects].contains(model.openMenu)
    }

    /// A flow shown with nothing selected selects its first row.
    private func selectFirstIfNone() {
        guard state.selection == nil, let flow = ui.shownFlow else { return }
        state.showFlow(flow, flows: flows)
    }

    private func duplicateSelection() {
        guard let id = state.openLine, let slug = ui.shownFlow?.slug else { return }
        ui.actions.duplicate(id, in: slug)
    }

    /// ⌫ deletes the row selected with Undo, as Delete in its menu does, unless a collapsed row is lit in its place;
    /// typed in a field or the editor, it deletes text there instead.
    private func deleteSelection() {
        if let text = NSApp.keyWindow?.firstResponder as? NSText {
            text.deleteBackward(nil)
            return
        }
        guard let flow = ui.shownFlow,
            let row = state.rowToDelete(among: state.tree(of: flow, flows: flows), in: flow.slug)
        else { return }
        // An open menu is about its own row, which a right click on the selected row may leave unlit.
        if let menu = ui.contextMenu, model.openMenu == contextMenuID(menu.target), menu.selection != row { return }
        ui.delete(row, in: flow.slug)
    }

    // MARK: - Menu at the pointer

    @ViewBuilder private var contextMenu: some View {
        if let menu = ui.contextMenu, let flow = ui.shownFlow, model.openMenu == contextMenuID(menu.target) {
            SettingsContextMenuPlacement(point: menu.point) {
                SettingsMenu(
                    items: contextItems(of: menu.target, in: flow),
                    width: contextWidth(menu.target),
                    leadingSlot: true,
                    submenuWidth: FlowsSettingsMetrics.addMenuWidth
                ) { id in
                    pickContext(id, menu, in: flow)
                }
                .fixedSize()
            }
        }
    }

    /// Where a menu opened at `point` goes: below and to the right of the pointer, above it when it
    /// does not fit below, and kept `menuEdge` inside the page either way. Nonisolated for
    /// ``SettingsContextMenuPlacement``: a `Layout`'s methods are.
    nonisolated static func contextOrigin(at point: CGPoint, size: CGSize, in page: CGSize) -> CGSize {
        let edge = FlowsSettingsMetrics.menuEdge
        let x = min(max(point.x, edge), page.width - size.width - edge)
        var y = point.y
        if y + size.height + edge > page.height { y = point.y - size.height }
        y = max(edge, min(y, page.height - size.height - edge))
        return CGSize(width: max(edge, x), height: y)
    }

    private func contextMenuID(_ target: FlowContextMenu.Target) -> String {
        switch target {
        case .line: FlowMenu.lineContext
        case .set: FlowMenu.setContext
        case .folder: FlowMenu.folderContext
        case .file: FlowMenu.fileContext
        case .history: FlowMenu.fileHistory
        }
    }

    private func contextWidth(_ target: FlowContextMenu.Target) -> CGFloat {
        switch target {
        case .line: FlowsSettingsMetrics.lineMenuWidth
        case .set: FlowsSettingsMetrics.setMenuWidth
        case .folder, .file: FlowsSettingsMetrics.fileMenuWidth
        case .history: FlowsSettingsMetrics.historyWidth
        }
    }

    private func contextItems(of target: FlowContextMenu.Target, in flow: Flow) -> [SettingsMenuItem] {
        guard case .history(let line, let path) = target else {
            return Self.contextItems(target, in: flow)
        }
        return ui.historyItems(file: FlowsPage.isMainFile(path, of: line) ? nil : path)
    }

    /// The items of the menu of `target`: an action is called the same in every menu, with `…` only
    /// where it asks for more.
    static func contextItems(_ target: FlowContextMenu.Target, in flow: Flow) -> [SettingsMenuItem] {
        switch target {
        case .line(let id):
            return newFileItems(of: flow.line(id)) + [
                SettingsMenuItem(
                    id: "rename",
                    label: "Rename",
                    startsSection: flow.line(id)?.isFolder == true,
                    icon: .pencil
                ),
                SettingsMenuItem(id: "duplicate", label: "Duplicate", key: "⌘D", icon: .copy),
                SettingsMenuItem(id: "reveal", label: "Reveal in Finder", icon: .reveal),
                SettingsMenuItem(
                    id: "delete",
                    label: "Delete",
                    key: "⌫",
                    isDanger: true,
                    startsSection: true,
                    icon: .trash
                ),
            ]
        case .set(let id):
            let name = flow.group(id)?.name ?? ""
            return [
                SettingsMenuItem(id: "rename", label: "Rename", icon: .pencil),
                SettingsMenuItem(
                    id: "add",
                    label: "Add to \(name.isEmpty ? "the set" : name)",
                    icon: .plus,
                    submenu: FlowAddMenu.items(header: nil, withSet: false).map { item in
                        var item = item
                        item.id = addInSetPrefix + item.id
                        return item
                    }
                ),
                SettingsMenuItem(
                    id: "delete",
                    label: "Delete set",
                    note: "lines stay",
                    isDanger: true,
                    startsSection: true,
                    icon: .trash
                ),
                SettingsMenuItem(
                    id: "deleteAll",
                    label: "Delete set and its lines…",
                    isDanger: true,
                    icon: .trash
                ),
            ]
        case .folder:
            return [newFileItem, SettingsMenuItem(id: "reveal", label: "Reveal in Finder", icon: .reveal)]
        case .file(let line, let path):
            let isMain = FlowsPage.isMainFile(path, of: line)
            let note =
                isMain
                ? "the \(flow.line(line).map { FlowsPage.kindLabel(of: $0).lowercased() } ?? "line") itself" : nil
            return [
                newFileItem,
                SettingsMenuItem(
                    id: "rename",
                    label: "Rename",
                    note: note,
                    isEnabled: !isMain,
                    startsSection: true,
                    icon: .pencil
                ),
                SettingsMenuItem(id: "history", label: "History", icon: .history),
                SettingsMenuItem(id: "reveal", label: "Reveal in Finder", icon: .reveal),
                SettingsMenuItem(
                    id: "delete",
                    label: "Delete",
                    note: note,
                    isEnabled: !isMain,
                    isDanger: true,
                    startsSection: true,
                    icon: .trash
                ),
            ]
        case .history:
            return []
        }
    }

    private static let newFileItem = SettingsMenuItem(id: "newFile", label: "New file", icon: .newFile)

    /// `New file` for a line with a folder of its own.
    private static func newFileItems(of line: FlowLine?) -> [SettingsMenuItem] {
        line?.isFolder == true ? [newFileItem] : []
    }

    private func pickContext(_ id: String, _ menu: FlowContextMenu, in flow: Flow) {
        model.openMenu = nil
        ui.contextMenu = nil
        switch menu.target {
        case .line(let line): pickLine(id, line, in: flow)
        case .set(let set): pickSet(id, set, in: flow)
        case .folder(let line, let path): pickFolder(id, path, of: line, in: flow)
        case .file(let line, let path) where id == "history":
            openHistory(ofFile: path, line: line, at: menu.point, in: flow)
        case .file(let line, let path): pickFile(id, path, of: line, in: flow)
        case .history(let line, let path): ui.restoreVersion(id, ofFile: path, line: line, in: flow.slug)
        }
    }

    private func pickLine(_ id: String, _ line: String, in flow: Flow) {
        switch id {
        case "newFile": state.startFileNaming(line: line, in: flow.slug)
        case "rename":
            state.select(.line(line))
            ui.renaming = .line(line)
        case "duplicate": ui.actions.duplicate(line, in: flow.slug)
        case "reveal": ui.reveal(.line(line), in: flow)
        case "delete": ui.delete(.line(line), in: flow.slug)
        default: break
        }
    }

    /// The start of the id of an item of Add to in a set's menu; the rest is the id of the item of + Add.
    private static let addInSetPrefix = "add:"

    /// Adds what item `id` of Add to in a set's menu names into that set.
    ///
    /// - Parameters:
    ///   - id: The item picked in the set's menu.
    ///   - set: The set the menu is of.
    ///   - flow: The slug of the flow.
    ///   - state: The page, which keeps the new line until it is named.
    /// - Returns: The new row, whose name takes the keyboard; `nil` for an item not of Add to.
    static func addInSet(_ id: String, _ set: String, of flow: String, state: FlowsPageState) -> FlowSelection? {
        guard id.hasPrefix(addInSetPrefix) else { return nil }
        return FlowAddMenu.add(String(id.dropFirst(addInSetPrefix.count)), into: set, of: flow, state: state)
    }

    private func pickSet(_ id: String, _ set: String, in flow: Flow) {
        if let row = Self.addInSet(id, set, of: flow.slug, state: state) {
            ui.renaming = row
            return
        }
        switch id {
        case "rename": ui.renaming = .set(set)
        case "delete": ui.delete(.set(set), in: flow.slug)
        case "deleteAll": state.deletingSet = FlowSetRef(flow: flow.slug, set: set)
        default: break
        }
    }

    /// Opens the earlier versions of a file where its menu stood; the row showed the file as its menu opened.
    private func openHistory(ofFile path: String, line: String, at point: CGPoint, in flow: Flow) {
        ui.endEditing()
        ui.actions.loadHistory(of: line, file: FlowsPage.isMainFile(path, of: line) ? nil : path, in: flow.slug)
        ui.contextMenu = FlowContextMenu(target: .history(line: line, path: path), point: point)
        model.openMenu = FlowMenu.fileHistory
    }

    private func pickFolder(_ id: String, _ path: String, of line: String, in flow: Flow) {
        switch id {
        case "newFile": state.startFileNaming(line: line, in: flow.slug, folder: path)
        case "reveal": ui.reveal(.file(line: line, path: path), in: flow)
        default: break
        }
    }

    private func pickFile(_ id: String, _ path: String, of line: String, in flow: Flow) {
        switch id {
        case "newFile": state.startFileNaming(line: line, in: flow.slug, folder: FolderTreeNode.folder(of: path))
        case "rename": state.startFileNaming(line: line, in: flow.slug, path: path)
        case "reveal": ui.reveal(.file(line: line, path: path), in: flow)
        case "delete": ui.delete(.file(line: line, path: path), in: flow.slug)
        default: break
        }
    }
}

/// The page's head: `Flows` with the flow select and its menu, what the page is for, then notes
/// about the flow: a change that failed, broken files.
private struct FlowsPageHead: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow?
    @Environment(\.settingsFonts) private var fonts

    private var flows: FlowsStore { model.app.flows }
    private var state: FlowsPageState { model.flowsPage }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            HStack(spacing: DesignTokens.Space.s12) {
                Text(SettingsPage.flows.title)
                    .font(fonts.title)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                flowSelect
            }
            // The flow select's menus hang over the words under it.
            .zIndex(1)
            Text(
                "How the agent works in a project: what it always keeps in mind, who it hands work to, what must pass "
                    + "before it finishes. Each project starts the agent with one flow."
            )
            .font(fonts.field)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: SettingsMetrics.leadWidth, alignment: .leading)
            if let flow { notes(flow) }
        }
        .padding(FlowsSettingsMetrics.headInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Under the head's content: the flow select's menus hang over it.
        .background(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    // MARK: - Flow select

    private var isDefault: Bool { flow?.slug == flows.defaultFlow?.slug }

    private var flowSelect: some View {
        SettingsSelect(
            options: [],
            selected: "",
            width: FlowsSettingsMetrics.flowSelectWidth,
            fieldLabel: AnyView(flowLabel),
            matchesSearch: model.isHighlighted(.flowList) || model.isHighlighted(.flowProjects),
            voiceOverName: SettingsKey.flowList.label,
            voiceOverValue: flow?.name ?? "",
            isOpen: .constant(isOpen(FlowMenu.flow)),
            opensMenu: { _ in toggle(FlowMenu.flow) },
            pick: { _ in }
        )
        .settingsMenu(isOpen: isOpen(FlowMenu.flow), alignment: .topTrailing, below: DesignTokens.Size.control) {
            SettingsMenu(
                items: flowItems,
                width: FlowsSettingsMetrics.flowMenuWidth,
                leadingSlot: true,
                pick: pickFlowItem
            )
        }
        .settingsMenu(isOpen: isOpen(FlowMenu.projects), alignment: .topTrailing, below: DesignTokens.Size.control) {
            if let flow {
                SettingsMenu(
                    items: projectItems(flow),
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
        .id(SettingsKey.flowList.rawValue)
        .background(Color.clear.id(SettingsKey.flowProjects.rawValue))
    }

    @ViewBuilder private var flowLabel: some View {
        Text(flow?.name ?? "No flow")
            .font(fonts.field)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .lineLimit(1)
            .layoutPriority(1)
        if isDefault {
            Text("★").font(fonts.font(DesignTokens.Text.caption)).foregroundStyle(Theme.Color.accentText.color)
        }
        if let flow {
            Text("· " + listNote(of: flow))
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func isOpen(_ menu: String) -> Bool { model.openMenu == menu }

    private func toggle(_ menu: String) {
        ui.endEditing()
        model.openMenu = isOpen(menu) ? nil : menu
    }

    private func listNote(of flow: Flow) -> String {
        FlowsPage.listNote(
            of: flow,
            isDefault: flow.slug == flows.defaultFlow?.slug,
            projects: flows.projectNames(following: flow.slug)
        )
    }

    private static let flowPrefix = "flow:"

    private var flowItems: [SettingsMenuItem] {
        let defaultSlug = flows.defaultFlow?.slug
        var items = FlowsPage.ordered(flows.flows, default: defaultSlug).map { other in
            SettingsMenuItem(
                id: Self.flowPrefix + other.slug,
                label: other.name,
                note: listNote(of: other),
                isCurrent: other.slug == flow?.slug,
                star: other.slug == defaultSlug
            )
        }
        items.append(SettingsMenuItem(id: "new", label: "New flow", startsSection: true, icon: .plus))
        guard let flow else { return items }
        items += [
            SettingsMenuItem(id: "head", label: flow.name, startsSection: true, isHeader: true),
            SettingsMenuItem(
                id: "projects",
                label: SettingsKey.flowProjects.label,
                note: listNote(of: flow),
                icon: .folder
            ),
            SettingsMenuItem(id: "duplicate", label: "Duplicate", icon: .copy),
            SettingsMenuItem(id: "rename", label: "Rename…", icon: .pencil),
            SettingsMenuItem(
                id: "default",
                label: "Set as default",
                isEnabled: !isDefault,
                icon: .star
            ),
            SettingsMenuItem(
                id: "delete",
                label: isDefault ? "Delete" : "Delete…",
                note: isDefault ? "the default flow" : nil,
                isEnabled: !isDefault,
                isDanger: true,
                icon: .trash
            ),
        ]
        return items
    }

    private func pickFlowItem(_ id: String) {
        model.openMenu = nil
        if id.hasPrefix(Self.flowPrefix) {
            let slug = String(id.dropFirst(Self.flowPrefix.count))
            guard let picked = flows.flow(slug), picked.slug != flow?.slug else { return }
            state.showFlow(picked, flows: flows)
            return
        }
        switch id {
        case "new": newFlow()
        default: if let flow { act(id, on: flow) }
        }
    }

    /// An action of the shown flow from its menu.
    private func act(_ id: String, on flow: Flow) {
        switch id {
        case "projects":
            model.openMenu = FlowMenu.projects
        case "rename":
            state.newName = flow.name
            state.renamingFlow = flow.slug
        case "duplicate":
            let name = FlowsPage.unusedName(flow.name + " copy", among: flows.flows)
            model.flowDialogs.performFlowChange("duplicate", noteIn: flow.slug) { [state, flows] in
                let slug = try await flows.duplicateFlow(flow.slug, named: name)
                if let copy = flows.flow(slug) { state.showFlow(copy, flows: flows) }
            }
        case "default":
            Task { [flows] in await flows.setDefaultFlow(flow.slug) }
        case "delete":
            state.deletingFlow = flow.slug
        default:
            break
        }
    }

    private func projectItems(_ flow: Flow) -> [SettingsMenuItem] {
        flows.projectChoices(for: flow.slug).map { choice in
            SettingsMenuItem(
                id: choice.id,
                label: choice.name,
                note: choice.note.isEmpty ? nil : choice.note,
                help: choice.canToggle ? nil : "Give it a flow of its own to add to the default",
                isTicked: choice.isTicked
            )
        }
    }

    private func newFlow() {
        model.flowDialogs.performFlowChange("create", noteIn: flow?.slug) { [state, flows] in
            try await state.createFlow(flows: flows)
        }
    }

    // MARK: - Notes

    @ViewBuilder private func notes(_ flow: Flow) -> some View {
        if let note = state.importNote, note.flow == flow.slug {
            Text(note.text)
                .font(fonts.small)
                .foregroundStyle((note.isProblem ? Theme.Color.statusError : Theme.Color.textMuted).color)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(FlowsPage.issues(flows.issues, of: flow.slug, flows: flows.flows), id: \.self) { issue in
            HStack(spacing: DesignTokens.Space.s10) {
                Text(
                    "\(issue.file): \(issue.message)"
                        + (issue.isSkippedFile ? "" : " · the last good version is in use")
                )
                .foregroundStyle(Theme.Color.statusWaiting.color)
                .fixedSize(horizontal: false, vertical: true)
                if let folder = model.flowsFolder {
                    SettingsLink(title: "Reveal in Finder") { model.reveal(folder.appending(path: issue.file)) }
                }
            }
            .font(fonts.small)
        }
    }
}

extension SettingsModel {
    /// Shows a flow file in Finder, or the nearest folder of it that exists.
    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([FinderPaths.nearestItem(to: url)])
    }
}
