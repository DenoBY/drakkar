import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the inner tab strip; the × of a tab is the one of the editor's file tabs, so every
/// tab closes the same way; the window of a host's log draws its one tab with them too.
enum StripMetrics {
    /// Split buttons: 32×28.
    static let splitWidth: CGFloat = DesignTokens.Size.s32
    static let button: CGFloat = DesignTokens.Space.s28
    /// The "+" button: 28×26, 4 points after the last tab.
    static let newHeight: CGFloat = DesignTokens.Size.s26
    static let newGap: CGFloat = DesignTokens.Space.s4
    static let icon: CGFloat = 13
    /// After "+" of a strip that scrolls, before the split buttons; the ▾ before it is 26 tall,
    /// as "+".
    static let overflowTrailing: CGFloat = DesignTokens.Space.s2
    /// A tab: `padding: 0 14px`, glyph column 14 points.
    static let tabPadding: CGFloat = DesignTokens.Space.s14
    static let glyphColumn: CGFloat = DesignTokens.Size.s14
    /// The longest a tab's name gets before it ends in "…": a long agent title would take the strip from the others.
    static let nameMaxWidth = Scale.length(160)
    /// The rename field inside a tab.
    static let renameMinWidth = Scale.length(180)
    static let renameHeight: CGFloat = DesignTokens.Size.s24
    static let renamePull: CGFloat = DesignTokens.Space.s4
    static let renameRight: CGFloat = DesignTokens.Space.s10
    /// The × of a tab: a 20-point button with a 12-point icon, 6 after the name, 8 from the
    /// right edge (`padding: 0 8px 0 14px; gap: 6px`, as the editor's file tab).
    static let closeButton: CGFloat = 20
    static let closeIcon: CGFloat = 12
    static let closeGap: CGFloat = DesignTokens.Space.s6
    static let closeRightPadding: CGFloat = DesignTokens.Space.s8
    /// A tab pulled past the edge of its group goes this share of the way the mouse goes, and at
    /// most `resistanceLimit` points: it shows there is nowhere to go and springs back on release.
    static let resistance: CGFloat = 0.3
    static let resistanceLimit: CGFloat = 24
}

/// The tabs of a project above its panes: tab buttons, "+" for a new tab and split buttons.
package final class TabStripView: Surface {
    private weak var project: ProjectStore?
    private let hooks: WindowHooks
    /// Tells × and Close tab what runs in the tabs' terminals.
    private let pool: TerminalPool
    private var strip = PlaceStrip(tabs: [])
    private let row = TabStripRow()
    private let splitRightButton = ChromeButton(icon: .splitRight, style: .toolbar)
    private let splitDownButton = ChromeButton(icon: .splitDown, style: .toolbar)
    private var draggedPane: PaneModel?
    private var paneDrop: PaneDrop = .none
    /// The tab a dragged pane rests on and how far its wait to open has gone, from 0 to 1.
    private var hoverProgress: (tab: UUID, fraction: CGFloat)?
    private var loop: ObservationLoop?

    init(project: ProjectStore, pool: TerminalPool, hooks: WindowHooks) {
        self.project = project
        self.pool = pool
        self.hooks = hooks
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        row.delegate = self
        splitRightButton.onPress = { [weak self] in self?.showSplitMenu(.sideBySide) }
        splitDownButton.onPress = { [weak self] in self?.showSplitMenu(.stacked) }
        [row, splitRightButton, splitDownButton].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        // The tabs of every place of the project's tab; those of this one act here, the others show their place.
        strip = project.strip
        row.show(strip.tabs.map { face(of: $0, in: project) }, activeID: project.activeTabID)
        let keymap = project.windowApp?.settings.keymap ?? [:]
        let agents = project.agentChoices
        let agent = agents.count > 1 ? "an agent" : project.mainAgent.displayName
        let folder = ": a shell or \(agent) in this tab's folder"
        row.newButton.toolTip = Keymap.tip("New tab", command: "newTab", in: keymap)
        splitRightButton.toolTip = Keymap.tip("Split right", command: "splitr", in: keymap) + folder
        splitDownButton.toolTip = Keymap.tip("Split down", command: "splitd", in: keymap) + folder
        let hasPanes = project.activeTab?.content == .panes
        splitRightButton.isEnabled = hasPanes
        splitDownButton.isEnabled = hasPanes
        let showsFile = project.activeTab?.isFile == true
        splitRightButton.isHidden = showsFile
        splitDownButton.isHidden = showsFile
        applyPaneDrag()
    }

    private func face(of entry: PlaceTab, in project: ProjectStore) -> TabFace {
        let (tab, store) = (entry.tab, entry.store)
        let document = tab.isFile ? store.files?.document(id: tab.id) : nil
        let diff = DiffTabLook(tab)
        let mark: TabFace.Mark =
            switch tab.content {
            case .custom where document != nil || diff != nil: .file(document?.name ?? diff?.name ?? "")
            case .custom(let content): .glyph(content.glyph)
            case .panes: tab.primaryKind.isAgent ? .agent(tab.primaryKind) : .shell
            }
        var face = TabFace(id: tab.id, mark: mark, name: store.tabState.title(of: tab))
        face.isPreview = tab.isPreview
        if let document, let files = store.files {
            face.note = TabFace.Note(text: FileTabLook.copyName(of: document, in: files))
            face.tip = FileTabLook.toolTip(of: document, in: files)
            face.hasUnsavedEdits = document.isDirty
        } else if let diff {
            // Where a file's tab names its copy.
            face.note = TabFace.Note(text: diff.mark)
            face.tip = diff.toolTip
        } else {
            face.note = TabMachineMark(of: store, marks: hooks.machines).map(TabFace.Note.init)
            face.tip = store.tabState.titleTip(of: tab)
        }
        let unseen = store.unseenEvent(of: tab)
        face.status = tab.status
        face.dot = tab.agentPane == nil ? .hidden : Self.dot(of: tab, in: store, marks: hooks.machines)
        face.unseenRing = unseen?.dotStyle
        face.dotTip = tab.statusPane.map { $0.displayStatus.dotTip(word: $0.statusWord, unseen: unseen) }
        face.paneCount = tab.orderedPanes.count
        let isOwn = store === project
        // Close pane's key closes this tab only when it is the one in front and has one pane.
        if isOwn, project.activeTabID == tab.id, tab.orderedPanes.count == 1, let app = project.windowApp {
            face.closeTip = Keymap.tip("Close tab", command: "closep", in: app.settings.keymap)
        }
        if store.viewState.renaming == .tab(tab.id) {
            face.renamePlaceholder = store.tabState.automaticTitle(of: tab)
        }
        // The strip that drags a tab of another place is that place's, on screen once the click showed it.
        face.reach = isOwn ? strip.span(of: tab).map { .places($0) } ?? .fixed : .fixed
        return face
    }

    /// The dot of an agent's tab: its status, grey while the machine of its copy does not answer, red once the
    /// agent's session there is lost or its sign-in expired, as the copy's row in the sidebar.
    private static func dot(of tab: TabModel, in project: ProjectStore, marks: MachineMarks?) -> DotStyle {
        let status = tab.status.dotStyle
        guard let marks, tab.content == .panes else { return status }
        if tab.orderedPanes.contains(where: { $0.launch.endedWithMachine != nil && $0.exit != nil }) { return .error }
        let path = tab.workspacePath
        let isMain = path == project.main.path
        let root = project.project.root.path
        if let link = marks.link(
            ofCopy: path.path,
            place: root,
            onServer: project.isServerPlace,
            running: tab.agentPane?.kind
        ) {
            switch link {
            case .lost, .signInExpired, .serverIsNewer: return .error
            case .detached: return .quiet
            case .reconnecting, .updating: return status
            }
        }
        let thing: MarkedThing = isMain ? .branch(root) : .workspace(path.path)
        return marks.isOffline(thing) ? .quiet : status
    }

    private func perform(_ action: TabAction, on entry: PlaceTab) {
        let (tab, store) = (entry.tab, entry.store)
        switch action {
        case .activate:
            if store === project { store.tabState.activate(tab) } else { project?.activate(entry) }
            store.returnReviewToChatInFront()
        case .keep:
            store.tabState.keep(tab)
        case .close:
            if store === project { close(tab) } else { closeInOtherPlace(tab, store: store) }
        case .showMenu(let point):
            showMenu(of: entry, at: point)
        case .rename(let name):
            store.tabState.rename(tab, to: name)
        case .cancelRename:
            store.viewState.cancelRename()
        case .move(let index):
            strip.move(tab, to: index)
            loop?.renderNow()
        }
    }

    /// Previews a drag of `tab` moved `offset` points along the strip from its place, for the window
    /// harness and scenarios; a preview of the same tab goes on with its drag.
    package func previewTabDrag(of tab: TabModel, by offset: CGFloat) {
        layoutSubtreeIfNeeded()
        row.previewDrag(of: tab.id, by: offset)
    }

    /// Lets go of a previewed drag as Esc does: the tab slides back to its place.
    package func cancelTabDrag() {
        row.endPreviewedDrag(dropping: false)
    }

    // MARK: - Dragging a pane

    /// Starts showing what a dragged pane can drop on: tabs that do not take it fade.
    func beginPaneDrag(_ pane: PaneModel) {
        draggedPane = pane
        paneDrop = .none
        applyPaneDrag()
    }

    /// Lights the gap or tab of `drop`.
    func showPaneDrop(_ drop: PaneDrop) {
        guard drop != paneDrop else { return }
        paneDrop = drop
        applyPaneDrag()
    }

    /// Back to the plain strip.
    func endPaneDrag() {
        draggedPane = nil
        paneDrop = .none
        hoverProgress = nil
        applyPaneDrag()
    }

    /// Fills the bar along the bottom of the tab a dragged pane rests on, `fraction` of the wait to
    /// open it; `nil` hides it.
    func showHoverProgress(_ progress: (tab: UUID, fraction: CGFloat)?) {
        hoverProgress = progress
        applyPaneDrag()
    }

    /// Where the dragged pane would go if dropped at `windowPoint`.
    ///
    /// Near the edge between two tabs it is a new tab there, when one of the two is a tab of the
    /// pane's copy and the pane is not alone in its tab (a lone pane is a tab already). Over a tab
    /// it is that tab's right half, if the tab is of the same copy; over its own tab nothing.
    func paneDrop(at windowPoint: NSPoint) -> PaneDrop {
        guard let project, let pane = draggedPane, let source = project.tab(of: pane) else { return .none }
        let point = convert(windowPoint, from: nil)
        // Over the tabs, or "+" right after them; the ▾ of a strip that scrolls takes nothing.
        let reach = row.scroller.overflows ? row.scroller.frame.maxX : row.newButton.frame.maxX
        guard point.y >= 0, point.y <= bounds.height, point.x <= reach else { return .none }
        let x = row.contentX(ofWindowX: windowPoint.x)
        if source.orderedPanes.count > 1, let gap = gap(at: x, source: source, project: project) {
            return gap
        }
        guard let button = row.buttons.first(where: { $0.frame.minX <= x && x < $0.frame.maxX }),
            button.face.id != source.id
        else { return .none }
        let id = button.face.id
        return project.tabState.canMove(pane, to: .tab(id)) ? .tab(id) : .refused(id)
    }

    /// The middle of a tab's button, or of the edge after it, in window coordinates.
    func windowPoint(of tab: TabModel, edgeAfter: Bool) -> NSPoint? {
        guard let button = row.button(of: tab.id) else { return nil }
        let x = edgeAfter ? button.frame.maxX : button.frame.midX
        return row.scroller.convert(NSPoint(x: x, y: button.frame.midY), to: nil)
    }

    private func gap(at x: CGFloat, source: TabModel, project: ProjectStore) -> PaneDrop? {
        let buttons = row.buttons
        let edges = [0] + buttons.map(\.frame.maxX)
        let reach = PaneDragMetrics.gapReach
        for (index, edge) in edges.enumerated() {
            // After the last tab the gap reaches to the end of "+", while "+" is right after it.
            let reachesNew = index == edges.count - 1 && !row.scroller.overflows
            let after = reachesNew ? max(reach, row.newButton.frame.maxX - edge) : reach
            guard x >= edge - reach, x <= edge + after else { continue }
            let left = index > 0 ? PaneDestination.newTabAfter(buttons[index - 1].face.id) : nil
            let right = index < buttons.count ? PaneDestination.newTabBefore(buttons[index].face.id) : nil
            let place = [left, right].compactMap(\.self).first { destination in
                draggedPane.map { project.tabState.canMove($0, to: destination) } ?? false
            }
            if let place { return .newTab(place, x: edge) }
        }
        return nil
    }

    private func applyPaneDrag() {
        guard let project, let pane = draggedPane, let source = project.tab(of: pane) else {
            for button in row.buttons {
                button.alphaValue = 1
                button.isDropTarget = false
                button.hoverFraction = nil
            }
            row.dropEdge = nil
            return
        }
        let alone = source.orderedPanes.count == 1
        for button in row.buttons {
            let id = button.face.id
            // A lone pane's tab closes when the pane goes, so it fades with the tabs that take nothing.
            let fades = id == source.id ? alone : !project.tabState.canMove(pane, to: .tab(id))
            button.alphaValue = fades ? PaneDragMetrics.fadedAlpha : 1
            button.isDropTarget = paneDrop == .tab(id)
            button.hoverFraction = hoverProgress?.tab == id ? hoverProgress?.fraction : nil
        }
        row.dropEdge = if case .newTab(_, let edge) = paneDrop { edge } else { nil }
    }

    /// The left edge of the split buttons, where the room for tabs and "+" ends.
    private var tabsRight: CGFloat {
        bounds.width - DesignTokens.Space.s8 - 2 * (StripMetrics.splitWidth + DesignTokens.Space.s2)
    }

    override package func layout() {
        super.layout()
        typealias Dims = StripMetrics
        // The bottom divider is not part of the strip.
        let height = bounds.height - 1
        let buttonTop = (height - Dims.button) / 2
        var right = bounds.width - DesignTokens.Space.s8
        for button in [splitDownButton, splitRightButton] {
            button.frame = NSRect(x: right - Dims.splitWidth, y: buttonTop, width: Dims.splitWidth, height: Dims.button)
            right -= Dims.splitWidth + DesignTokens.Space.s2
        }
        row.frame = NSRect(x: 0, y: 0, width: max(0, tabsRight), height: max(0, height))
    }

    // MARK: - Menus

    /// The rows of `agents`, the main one first, and Shell in the split menus; `1`, `2`… pick them, as shown on the
    /// right and as in the menu of a row without tabs.
    ///
    /// The menus open with no row lit; ↵ opens the main agent (`isReturnDefault`).
    static func agentRows(_ agents: [AgentKind], pick: @escaping (AgentKind) -> Void) -> [MenuEntry] {
        (agents + [.shell]).enumerated().map { index, kind in
            let key = Character(String(index + 1))
            var item = MenuItem(kind.menuTitle, glyph: kind.mark, key: String(key)) { pick(kind) }
            item.iconColor = kind.markColor
            item.accessKey = key
            item.isReturnDefault = index == 0
            return .item(item)
        }
    }

    func showNewTabMenu() {
        guard let project else { return }
        let machines = newTabSections(of: project)
        row.openNewTabMenu(
            NewTabMenu.entries(
                machines?.sections ?? [mainSection(of: project)],
                order: machines?.order ?? [],
                workspace: workspaceSection(of: project)
            )
        )
    }

    private func mainSection(of project: ProjectStore) -> NewTabSection {
        let isGit = project.repository.isGit
        return NewTabSection(
            title: isGit ? "IN YOUR BRANCH" : "IN THIS FOLDER",
            place: isGit ? project.mainName : project.project.name,
            icon: isGit ? .branch : .folder,
            isHere: true,
            agents: project.agentChoices
        ) { [weak project] kind in project?.tabState.newTab(kind) }
    }

    private func workspaceSection(of project: ProjectStore) -> NewTabSection? {
        let copy = project.tabState.copyForNewTab
        guard !copy.isMain else { return nil }
        let root = project.project.root.path
        return NewTabSection(
            title: "IN WORKSPACE",
            place: copy.name,
            icon: project.repository.isGit ? .branch : .folder,
            refusal: project.isServerPlace ? hooks.machines?.offline(place: root)?.refusal : nil,
            isHere: true,
            agents: project.agentChoices
        ) { [weak project, weak copy] kind in
            guard let project, let copy else { return }
            project.tabState.newTab(kind, in: copy)
        }
    }

    /// The machines of the "+" menu of `project` and their order in Settings › Machines; `nil` while the project
    /// lives only on this Mac, as then the menu has no machines.
    private func newTabSections(of project: ProjectStore) -> (sections: [NewTabSection], order: [String])? {
        let places = project.placeGroup
        guard let marks = hooks.machines, places.contains(where: \.isServerPlace) else { return nil }
        let sections = places.map { store in
            let root = store.project.root.path
            return NewTabSection(
                title: marks.machineName(of: .branch(root)),
                place: store.repository.isGit ? store.mainName : store.project.name,
                icon: store.repository.isGit ? .branch : .folder,
                refusal: marks.offline(place: root)?.refusal,
                isHere: store === project,
                agents: store.agentChoices
            ) { [weak store] kind in
                // As New … tab of a row without tabs: the place shown, the tab in front.
                guard let store else { return }
                store.tabStore.showPlace(store)
                store.tabState.newTab(kind)
            }
        }
        return (sections, marks.machines.all.map(\.name))
    }

    func showSplitMenu(_ axis: SplitAxis) {
        guard let project, let window, let tab = project.activeTab, tab.content == .panes else { return }
        let button = axis == .sideBySide ? splitRightButton : splitDownButton
        let workspace = project.workspace(of: tab)
        let place = workspace.isMain ? project.mainName : workspace.name
        let rows = Self.agentRows(project.agentChoices) { [weak project] kind in
            project?.tabState.split(axis, kind: kind, in: tab)
        }
        let title = axis == .sideBySide ? "SPLIT RIGHT" : "SPLIT DOWN"
        let icon: Icon = project.repository.isGit ? .branch : .folder
        let menu = PopupMenu(
            [.header(title, trailingIcon: icon, trailing: place)] + rows,
            width: Metrics.rowMenuWidth
        )
        button.isOn = true
        let anchor = button.convert(button.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowTrailing) { [weak button] in button?.isOn = false }
    }

    /// A row of the ▾ of a strip that scrolls; the mouse, ↑↓ and ↵ pick it, a digit does not.
    static func allTabsRow(_ title: String, isCurrent: Bool, pick: @escaping () -> Void) -> MenuItem {
        var item = MenuItem(title, action: pick)
        item.isCurrent = isCurrent
        return item
    }

    /// The ▾ of a strip that scrolls: every tab in strip order, the active one highlighted.
    package func showAllTabsMenu() {
        guard let project else { return }
        var entries: [MenuEntry] = [.header("TABS", trailing: project.project.name)]
        for entry in strip.tabs {
            let tab = entry.tab
            let pick = { [weak self, weak project, weak store = entry.store, weak tab] in
                guard let project, let store, let tab else { return }
                project.activate(PlaceTab(store: store, tab: tab))
                // ↵ right away picks the active tab, which the wheel may have taken out of sight.
                self?.row.revealActive()
            }
            let isCurrent = entry.store === project && tab.id == project.activeTabID
            var item = Self.allTabsRow(entry.store.tabState.title(of: tab), isCurrent: isCurrent, pick: pick)
            if let mark = TabMachineMark(of: entry.store, marks: hooks.machines) {
                item.titleCount = (mark.text, mark.color)
                item.hint = mark.tip
            }
            if tab.isFile, let files = entry.store.files, let document = files.document(id: tab.id) {
                let content = FileIconContent(fileName: document.name)
                item.makeLeading = {
                    FileIconView(content, outlineSize: FilesMetrics.tabIcon, outlineColor: Theme.Color.textBody)
                }
                item.titleDot = document.isDirty ? .quiet : nil
                let copy = FileTabLook.copyName(of: document, in: files)
                item.detail = copy.isEmpty ? nil : copy
                item.monoDetail = true
                entries.append(.item(item))
                continue
            }
            if let file = DiffTabLook(tab) {
                item.makeLeading = {
                    FileIconView(
                        FileIconContent(fileName: file.name),
                        outlineSize: FilesMetrics.tabIcon,
                        outlineColor: Theme.Color.textBody
                    )
                }
                item.detail = file.mark
                item.monoDetail = true
                entries.append(.item(item))
                continue
            }
            switch tab.content {
            case .custom(let content):
                item.glyph = content.glyph
                item.iconColor = Theme.Color.textMuted
            case .panes:
                item.glyph = tab.primaryKind.mark
                item.iconColor = tab.primaryKind.markColor
            }
            // The ring of an unseen event stays on the strip's tab.
            item.titleDot = tab.agentPane == nil ? nil : tab.status.dotStyle
            let panes = tab.orderedPanes.count
            item.detail = panes > 1 ? "\(panes) panes" : nil
            entries.append(.item(item))
        }
        row.openAllTabsMenu(entries)
    }

    /// × on a tab and Close tab: asks first when its agent is busy or programs run in it, a server's as its host tells.
    private func close(_ tab: TabModel) {
        guard let project else { return }
        pool.foregrounds.closeTab(tab, in: project)
    }

    private func closeInOtherPlace(_ tab: TabModel, store: ProjectStore) {
        pool.foregrounds.closeTab(tab, in: store) { [weak self, weak store] in
            // The window asks the questions of the place it shows.
            guard let store, store.dialog != nil else { return }
            self?.project?.showPlace(store)
        }
    }

    private func showMenu(of entry: PlaceTab, at point: NSPoint) {
        let (tab, store) = (entry.tab, entry.store)
        guard store !== project else {
            // A file's tab has no menu: × closes it, and it neither splits nor takes a pane.
            if !tab.isFile { showTabMenu(for: tab, at: point) }
            return
        }
        project?.showPlace(store)
        guard let root = window?.contentView else { return }
        Self.whenShown(store, in: root) { [weak store] strip in
            // The place may have closed the tab, or the user shown another place, while its view came up.
            guard let store, store.tabStore.shownStore === store, store.openTabs.contains(where: { $0 === tab })
            else { return }
            strip.showTabMenu(for: tab, at: point)
        }
    }

    /// Hands the strip of `store` under `root`, a window's content, `action` once the window shows it: at once for the
    /// place shown, after its view comes up for another place of the project's tab.
    static func whenShown(_ store: ProjectStore, in root: NSView, then action: @escaping (TabStripView) -> Void) {
        // The window shows the place's view as it lays out: at once when it can, else on one of its next passes.
        root.layoutSubtreeIfNeeded()
        if let strip = Self.shownStrip(of: store, in: root) {
            action(strip)
            return
        }
        Task { @MainActor [weak root, weak store] in
            for _ in 0..<Self.placePasses {
                try? await Task.sleep(for: .milliseconds(16))
                guard let root, let store else { return }
                if let strip = Self.shownStrip(of: store, in: root) {
                    action(strip)
                    return
                }
            }
        }
    }

    /// How many passes of the window a right click on another place's tab waits for that place's strip.
    private static let placePasses = 30

    /// The strip of `store` under `view` once it is on screen.
    private static func shownStrip(of store: ProjectStore, in view: NSView) -> TabStripView? {
        if let strip = view as? TabStripView, strip.project === store {
            return strip.isHiddenOrHasHiddenAncestor ? nil : strip
        }
        for subview in view.subviews {
            if let found = shownStrip(of: store, in: subview) { return found }
        }
        return nil
    }

    /// The menu of a tab of this strip's place at `point`, from its button or its row in the sidebar: Rename tab…
    /// edits the name where the menu came from, `rename`.
    func showTabMenu(for tab: TabModel, at point: NSPoint, rename target: RenameTarget? = nil) {
        guard let project, let window else { return }
        let isWorkspace = !project.workspace(of: tab).isMain
        var rename = MenuItem(
            "Rename tab…",
            icon: .pencil,
            hint: isWorkspace ? "Only the tab title; the workspace keeps its name" : nil
        ) { [weak project] in project?.viewState.beginRename(target ?? .tab(tab.id)) }
        rename.iconColor = Theme.Color.textBody
        let right = MenuItem("Split right", icon: .splitRight) { [weak self] in
            project.tabState.activate(tab)
            self?.showSplitMenu(.sideBySide)
        }
        let down = MenuItem("Split down", icon: .splitDown) { [weak self] in
            project.tabState.activate(tab)
            self?.showSplitMenu(.stacked)
        }
        let programs =
            project.tabState.askBeforeClosingRunningPane
            ? project.tabState.runningPrograms(in: tab, foregrounds: pool.foregrounds.known(in: [tab])) : nil
        let quietHint =
            isWorkspace
            ? "The workspace stays in the sidebar; click it to continue a session or open a new tab"
            : "Closes without asking"
        let closeHint = RunningPrograms.askingHint(isAgentBusy: tab.isBusy, programs: programs) ?? quietHint
        // Close pane's key closes the focused pane of the tab in front: this tab only when it is that tab
        // and has one pane.
        let keyClosesTab = project.activeTab === tab && tab.orderedPanes.count == 1
        let keymap = project.windowApp?.settings.keymap ?? [:]
        let closeKey = keyClosesTab ? Keymap.keys(ofCommand: "closep", in: keymap) : nil
        let close = MenuItem("Close tab", icon: .close, key: closeKey, hint: closeHint) { [weak self] in
            self?.close(tab)
        }
        let others = MenuItem("Close other tabs", icon: .closeOthers) { [weak self] in
            guard let self, let project = self.project else { return }
            self.pool.foregrounds.closeOtherTabs(than: tab, in: project)
        }
        let entries: [MenuEntry] =
            [
                .header(
                    "TAB",
                    trailingGlyph: tab.primaryKind.mark,
                    glyphColor: tab.primaryKind.markColor,
                    trailing: project.tabState.title(of: tab)
                ),
                .item(rename),
                .item(right),
                .item(down),
                .divider,
                .item(close),
                .item(others),
            ]
        let menu = PopupMenu(entries, width: Metrics.tabMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }
}

extension TabStripView: TabStripRowDelegate {
    func tabStripRow(_ row: TabStripRow, perform action: TabStripAction) {
        switch action {
        case .newTab:
            showNewTabMenu()
        case .allTabs:
            showAllTabsMenu()
        case .tab(let id, let action):
            guard let entry = strip.tabs.first(where: { $0.tab.id == id }) else { return }
            perform(action, on: entry)
        }
    }
}

/// How the tab of a diff names itself: its file, `diff` or the short hash of its commit, and the path in the tooltip.
private struct DiffTabLook {
    let name: String
    let mark: String
    let toolTip: String

    /// `nil` for a tab of anything else.
    init?(_ tab: TabModel) {
        if let commit = tab.commitFile {
            name = commit.name
            mark = commit.shortHash
            toolTip = commit.toolTip
        } else if let diff = tab.reviewDiff {
            name = diff.name
            mark = diff.commit.map { GitText.short($0.hash) } ?? "diff"
            toolTip = [diff.path, diff.branch?.shownName].compactMap(\.self).joined(separator: " · ")
        } else {
            return nil
        }
    }
}
