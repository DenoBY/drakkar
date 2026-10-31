import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI
import os

/// Settings › Flows: the flow picked in the head, its tree on the left, what is selected in it on
/// the right.
///
/// It fills the page itself, outside the scroll view of the other pages: the head stays, the tree and
/// the right side run to the window's bottom with their footers pinned.
struct SettingsFlowsPage: View {
    var model: SettingsModel
    @State private var ui: FlowsPageUI
    /// The height of the menu at the pointer, to open it upward when it does not fit below.
    @State private var contextHeight: CGFloat = 0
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
                    FlowPane(model: model, ui: ui, flow: flow)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottomTrailing) { notice }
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
        .sheet(
            isPresented: Binding(
                get: { state.homeItems != nil },
                set: { if !$0 { state.homeItems = nil } }
            )
        ) {
            AgentHomeSheet(
                flowName: ui.shownFlow?.name ?? "",
                homeFolder: flows.dialect.homeFolder,
                items: state.homeItems ?? [],
                picked: Bindable(state).homePicked,
                add: { FlowsPageHead.addPickedHomeItems(model: model, flow: ui.shownFlow) },
                cancel: { state.homeItems = nil }
            )
            .environment(\.settingsFonts, fonts)
        }
        .onAppear(perform: selectFirstIfNone)
        .onChange(of: ui.shownFlow?.slug) { _, _ in selectFirstIfNone() }
        .onDisappear { ui.dismissDeletion(state.lastDeletion) }
    }

    private var isHeadMenuOpen: Bool {
        [FlowMenu.flow, FlowMenu.imports, FlowMenu.projects].contains(model.openMenu)
    }

    /// A flow shown with nothing selected selects its first row.
    private func selectFirstIfNone() {
        guard state.selection == nil, let flow = ui.shownFlow else { return }
        state.showFlow(flow, flows: flows)
    }

    private func duplicateSelection() {
        guard let id = state.openLine, let slug = ui.shownFlow?.slug else { return }
        ui.duplicate(id, in: slug)
    }

    /// ⌫ deletes the selection with Undo, as Delete in its menu does; typed in a field or the
    /// editor, it deletes text there instead.
    private func deleteSelection() {
        if let text = NSApp.keyWindow?.firstResponder as? NSText {
            text.deleteBackward(nil)
            return
        }
        guard let selection = state.selection, let slug = ui.shownFlow?.slug else { return }
        ui.delete(selection, in: slug)
    }

    // MARK: - Undo notice

    @ViewBuilder private var notice: some View {
        if let deletion = state.lastDeletion, deletion.flow == ui.shownFlow?.slug {
            FlowUndoNotice(deletion: deletion, undo: ui.undoDeletion) { ui.dismissDeletion(deletion) }
                .padding(.trailing, FlowsSettingsMetrics.noticeRight)
                // Above the footers, clear of their buttons.
                .padding(.bottom, FlowsSettingsMetrics.noticeBottom)
        }
    }

    // MARK: - Menu at the pointer

    @ViewBuilder private var contextMenu: some View {
        if let menu = ui.contextMenu, let flow = ui.shownFlow, let items = contextItems(menu, in: flow),
            model.openMenu == contextMenuID(menu.target)
        {
            GeometryReader { page in
                let width = contextWidth(menu.target)
                SettingsMenu(items: items, width: width, leadingSlot: true) { id in
                    pickContext(id, menu.target, in: flow)
                }
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    contextHeight = $0
                }
                .opacity(contextHeight > 0 ? 1 : 0)
                .offset(
                    Self.contextOrigin(
                        at: menu.point,
                        size: CGSize(width: width, height: contextHeight),
                        in: page.size
                    )
                )
            }
        }
    }

    /// Where a menu opened at `point` goes: below and to the right of the pointer, above it when it
    /// does not fit below, and kept `menuEdge` inside the page either way.
    static func contextOrigin(at point: CGPoint, size: CGSize, in page: CGSize) -> CGSize {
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
        case .file: FlowMenu.fileContext
        }
    }

    private func contextWidth(_ target: FlowContextMenu.Target) -> CGFloat {
        switch target {
        case .line: FlowsSettingsMetrics.lineMenuWidth
        case .set: FlowsSettingsMetrics.setMenuWidth
        case .file: FlowsSettingsMetrics.fileMenuWidth
        }
    }

    private func contextItems(_ menu: FlowContextMenu, in flow: Flow) -> [SettingsMenuItem]? {
        switch menu.target {
        case .line:
            return [
                SettingsMenuItem(id: "rename", label: "Rename", icon: Icon.pencil.pathData),
                SettingsMenuItem(id: "duplicate", label: "Duplicate", note: "⌘D", icon: Icon.copy.pathData),
                SettingsMenuItem(id: "reveal", label: "Reveal in Finder", icon: FlowIcon.reveal),
                SettingsMenuItem(
                    id: "delete",
                    label: "Delete",
                    note: "⌫",
                    isDanger: true,
                    startsSection: true,
                    icon: Icon.trash.pathData
                ),
            ]
        case .set(let id):
            let name = flow.set(id)?.name ?? ""
            return [
                SettingsMenuItem(id: "rename", label: "Rename", icon: Icon.pencil.pathData),
                SettingsMenuItem(
                    id: "add",
                    label: "Add to \(name.isEmpty ? "the set" : name)",
                    icon: Icon.plus.pathData
                ),
                SettingsMenuItem(
                    id: "export",
                    label: "Export as \(flows.dialect.pluginKind)…",
                    icon: FlowIcon.exporting
                ),
                SettingsMenuItem(
                    id: "delete",
                    label: "Delete set",
                    note: "lines stay",
                    isDanger: true,
                    startsSection: true,
                    icon: Icon.trash.pathData
                ),
                SettingsMenuItem(
                    id: "deleteAll",
                    label: "Delete set and its lines…",
                    isDanger: true,
                    icon: Icon.trash.pathData
                ),
            ]
        case .file(_, let path):
            let isMain = path == FlowFile.skillFileName
            let note = isMain ? "the skill itself" : nil
            return [
                SettingsMenuItem(
                    id: "rename",
                    label: "Rename…",
                    note: note,
                    isEnabled: !isMain,
                    icon: Icon.pencil.pathData
                ),
                SettingsMenuItem(id: "reveal", label: "Reveal in Finder", icon: FlowIcon.reveal),
                SettingsMenuItem(
                    id: "delete",
                    label: "Delete file",
                    note: note,
                    isEnabled: !isMain,
                    isDanger: true,
                    startsSection: true,
                    icon: Icon.trash.pathData
                ),
            ]
        }
    }

    private func pickContext(_ id: String, _ target: FlowContextMenu.Target, in flow: Flow) {
        model.openMenu = nil
        ui.contextMenu = nil
        switch target {
        case .line(let line): pickLine(id, line, in: flow)
        case .set(let set): pickSet(id, set, in: flow)
        case .file(let line, let path): pickFile(id, path, of: line, in: flow)
        }
    }

    private func pickLine(_ id: String, _ line: String, in flow: Flow) {
        switch id {
        case "rename": ui.renaming = .line(line)
        case "duplicate": ui.duplicate(line, in: flow.slug)
        case "reveal": ui.reveal(.line(line), in: flow)
        case "delete": ui.delete(.line(line), in: flow.slug)
        default: break
        }
    }

    private func pickSet(_ id: String, _ set: String, in flow: Flow) {
        switch id {
        case "rename": ui.renaming = .set(set)
        case "add":
            ui.addTarget = set
            model.openMenu = FlowMenu.add
        case "export": FlowsPageHead.exportSet(set, model: model, flow: flow)
        case "delete": ui.delete(.set(set), in: flow.slug)
        case "deleteAll": state.deletingSet = FlowSetRef(flow: flow.slug, set: set)
        default: break
        }
    }

    private func pickFile(_ id: String, _ path: String, of line: String, in flow: Flow) {
        switch id {
        case "rename": ui.fileNaming = FlowFileNaming(line: line, path: path)
        case "reveal": ui.reveal(.file(line: line, path: path), in: flow)
        case "delete": ui.delete(.file(line: line, path: path), in: flow.slug)
        default: break
        }
    }
}

/// `Deleted “Run swift test”` with Undo, over the bottom right of the page until closed or replaced.
private struct FlowUndoNotice: View {
    var deletion: FlowDeletion
    var undo: () -> Void
    var close: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            HStack(spacing: DesignTokens.Space.s8) {
                Circle()
                    .fill(Theme.Color.statusDone.color)
                    .frame(width: FlowsSettingsMetrics.noticeDot, height: FlowsSettingsMetrics.noticeDot)
                Text(deletion.title)
                    .font(fonts.body)
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: close) {
                    SettingsIcon(data: Icon.close.pathData)
                        .icon(
                            size: FlowsSettingsMetrics.noticeIcon,
                            color: Theme.Color.textMuted.color,
                            lineWidth: Icon.close.strokeWidth
                        )
                        .frame(width: FlowsSettingsMetrics.noticeClose, height: FlowsSettingsMetrics.noticeClose)
                        .contentShape(Rectangle())
                }
                .settingsButtonStyle()
                .accessibilityLabel("Close")
            }
            HStack(spacing: DesignTokens.Space.s4) {
                if let detail = deletion.detail {
                    Text(detail).foregroundStyle(Theme.Color.textMuted.color)
                }
                SettingsLink(title: "Undo", action: undo)
            }
            .font(fonts.small)
            .padding(.leading, FlowsSettingsMetrics.noticeDot + DesignTokens.Space.s8)
        }
        .padding(FlowsSettingsMetrics.noticeInsets)
        .frame(width: FlowsSettingsMetrics.noticeWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.lg).fill(Theme.Color.surfaceChrome.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.lg).strokeBorder(Theme.Color.borderControl.color))
        .settingsMenuShadow()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Undo notice")
    }
}

/// The page's head: `Flows` with the flow select and its menu, what the page is for, then notes
/// about the flow: the tab Edit with claude opened, an import or export, broken files.
private struct FlowsPageHead: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow?
    @Environment(\.settingsFonts) private var fonts

    private var flows: FlowsStore { model.app.flows }
    private var state: FlowsPageState { model.flowsPage }
    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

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
        Button {
            toggle(FlowMenu.flow)
        } label: {
            HStack(spacing: DesignTokens.Space.s6) {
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
                Spacer(minLength: 0)
                FlowChevronDown()
            }
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(width: FlowsSettingsMetrics.flowSelectWidth, height: DesignTokens.Size.control)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .fill(selectFill.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
            )
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel("Flow")
        .accessibilityValue(flow?.name ?? "")
        .settingsMenu(isOpen: isOpen(FlowMenu.flow), alignment: .topTrailing, below: DesignTokens.Size.control) {
            SettingsMenu(
                items: flowItems,
                width: FlowsSettingsMetrics.flowMenuWidth,
                leadingSlot: true,
                pick: pickFlowItem
            )
        }
        .settingsMenu(isOpen: isOpen(FlowMenu.imports), alignment: .topTrailing, below: DesignTokens.Size.control) {
            SettingsMenu(items: importItems, width: FlowsSettingsMetrics.importMenuWidth, pick: importFrom)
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

    private var selectFill: RGBA {
        if isOpen(FlowMenu.flow) { return Theme.Color.surfaceSelected }
        return model.isHighlighted(.flowList) || model.isHighlighted(.flowProjects)
            ? Theme.Color.searchMatch : Theme.Color.surfaceTerminal
    }

    private func isOpen(_ menu: String) -> Bool { model.openMenu == menu }

    private func toggle(_ menu: String) {
        ui.endEditing()
        model.openMenu = isOpen(menu) ? nil : menu
    }

    private func listNote(of flow: Flow) -> String {
        let isDefault = flow.slug == flows.defaultFlow?.slug
        return FlowsPage.listNote(
            of: flow,
            isDefault: isDefault,
            projects: flows.projectNames(following: flow.slug),
            elsewhere: isDefault
                ? flows.flows.filter { $0.slug != flow.slug }.flatMap { flows.projectNames(following: $0.slug) } : []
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
        items.append(SettingsMenuItem(id: "new", label: "New flow…", startsSection: true, icon: Icon.plus.pathData))
        items.append(
            SettingsMenuItem(
                id: "import",
                label: "Import…",
                note: "plugin, \(flows.dialect.homeFolder)",
                icon: FlowIcon.importing
            )
        )
        guard let flow else { return items }
        items += [
            SettingsMenuItem(id: "head", label: flow.name, startsSection: true, isHeader: true),
            SettingsMenuItem(id: "projects", label: "Projects…", note: listNote(of: flow), icon: Icon.folder.pathData),
            SettingsMenuItem(id: "duplicate", label: "Duplicate", icon: Icon.copy.pathData),
            SettingsMenuItem(id: "rename", label: "Rename…", icon: Icon.pencil.pathData),
            SettingsMenuItem(
                id: "default",
                label: "Set as default",
                isEnabled: !isDefault,
                icon: Icon.star.pathData
            ),
            SettingsMenuItem(id: "export", label: "Export as \(flows.dialect.pluginKind)…", icon: FlowIcon.exporting),
            SettingsMenuItem(
                id: "delete",
                label: isDefault ? "Delete" : "Delete…",
                note: isDefault ? "the default flow" : nil,
                isEnabled: !isDefault,
                isDanger: true,
                icon: Icon.trash.pathData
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
        case "import": model.openMenu = FlowMenu.imports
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
            model.performFlowChange("duplicate", noteIn: flow.slug) { [state, flows] in
                let slug = try await flows.duplicateFlow(flow.slug, named: name)
                if let copy = flows.flow(slug) { state.showFlow(copy, flows: flows) }
            }
        case "default":
            Task { [flows] in await flows.setDefaultFlow(flow.slug) }
        case "export":
            exportFlow(flow)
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
                help: choice.canToggle ? nil : "Give it a flow of its own to take it off the default",
                isTicked: choice.isTicked
            )
        }
    }

    private func newFlow() {
        let name = FlowsPage.unusedName("New flow", among: flows.flows)
        model.performFlowChange("create", noteIn: flow?.slug) { [state, flows] in
            let slug = try await flows.createFlow(named: name)
            if let created = flows.flow(slug) {
                state.showFlow(created, flows: flows)
            } else {
                state.show(nil, in: slug)
            }
        }
    }

    // MARK: - Notes

    @ViewBuilder private func notes(_ flow: Flow) -> some View {
        if let opened = state.agentOpened, opened.flow == flow.slug {
            HStack(spacing: DesignTokens.Space.s8) {
                Text(opened.agent.mark).foregroundStyle(Theme.Color.accent.color)
                Text("\(opened.agent.name) opened in \(opened.project), new tab “\(opened.title)”")
                    .foregroundStyle(Theme.Color.textBody.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                SettingsLink(title: "Go to tab") { model.showAgentTab(opened) }
            }
            .font(fonts.small)
        }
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

    // MARK: - Import and Export

    private var importItems: [SettingsMenuItem] {
        let dialect = flows.dialect
        return [
            SettingsMenuItem(
                id: "folder",
                label: "\(dialect.pluginKind) from a folder…",
                note: "Added to this flow as it is; its lines are read only here.",
                noteBelow: true
            ),
            SettingsMenuItem(
                id: "git",
                label: "\(dialect.pluginKind) from git…",
                note: "A repository URL or owner/repo; Update pulls it again.",
                noteBelow: true
            ),
            SettingsMenuItem(
                id: "home",
                label: "Agents and skills from \(dialect.homeFolder)…",
                note: "Pick which become roles and skills here; the originals stay.",
                noteBelow: true
            ),
        ]
    }

    private func importFrom(_ id: String) {
        model.openMenu = nil
        state.importNote = nil
        guard let flow else { return }
        let slug = flow.slug
        switch id {
        case "folder":
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = "Import"
            panel.message = "A \(flows.dialect.pluginKind): a folder with \(flows.dialect.pluginManifest)"
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            model.stagePlugin(in: slug) { [flows] in try await flows.stagePlugin(folder: folder) }
        case "git":
            state.gitSource = ""
            state.gitImportFlow = slug
        case "home":
            Task { [state, flows] in
                let items = await flows.homeItems()
                guard !items.isEmpty else {
                    state.importNote = .init(
                        flow: slug,
                        text: "Nothing in \(flows.dialect.homeFolder)/agents, skills or commands.",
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

    /// Copies the picked agents and skills of the agent's home folder into `flow`.
    static func addPickedHomeItems(model: SettingsModel, flow: Flow?) {
        let state = model.flowsPage
        let picked = (state.homeItems ?? []).filter { state.homePicked.contains($0.id) }
        state.homeItems = nil
        guard !picked.isEmpty, let slug = flow?.slug else { return }
        Task { [flows = model.app.flows] in
            do {
                try await flows.add(picked, to: slug)
                state.importNote = .init(
                    flow: slug,
                    text: "Added \(picked.count) from \(flows.dialect.homeFolder); the originals stay as they are.",
                    isProblem: false
                )
            } catch {
                log.error("Flow import failed: \(String(describing: error), privacy: .private)")
                state.importNote = .init(
                    flow: slug,
                    text: FlowsPage.importProblem(error, action: "add", dialect: flows.dialect),
                    isProblem: true
                )
            }
        }
    }

    private func exportFlow(_ flow: Flow) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = flow.slug
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "A \(flows.dialect.pluginKind) folder that works without Drakkar"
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
                    text: FlowsPage.importProblem(error, action: "export", dialect: flows.dialect),
                    isProblem: true
                )
            }
        }
    }

    /// Export as plugin… of set `id`: its lines that are on and allowed, in a folder the user picks.
    static func exportSet(_ id: String, model: SettingsModel, flow: Flow) {
        guard let set = flow.set(id) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = set.id
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "“\(set.name)” as a \(model.app.flows.dialect.pluginKind) folder that works without Drakkar"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let slug = flow.slug
        let state = model.flowsPage
        Task { [flows = model.app.flows] in
            do {
                try await flows.export(set: set.id, in: slug, to: folder)
                state.importNote = .init(
                    flow: slug,
                    text: "Exported \(set.name) to \(folder.path(percentEncoded: false)).",
                    isProblem: false
                )
            } catch {
                log.error("Set export failed: \(String(describing: error), privacy: .private)")
                state.importNote = .init(
                    flow: slug,
                    text: FlowsPage.importProblem(error, action: "export", dialect: flows.dialect),
                    isProblem: true
                )
            }
        }
    }
}

extension SettingsModel {
    /// Shows a flow file in Finder, or the nearest folder of it that exists.
    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([app.flows.nearestExisting(to: url)])
    }
}
