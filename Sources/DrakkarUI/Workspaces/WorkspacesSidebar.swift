import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the Workspaces sidebar: section labels, New workspace and the Initialize git block.
enum WorkspacesSidebarMetrics {
    /// Section labels and the "No workspaces yet" line: 28 tall, `padding: 0 10px`.
    static let labelHeight: CGFloat = DesignTokens.Space.s28
    static let labelPadding: CGFloat = DesignTokens.Space.s10
    /// WORKSPACES sits 12 points under the rows above (`margin-top: 12px`).
    static let sectionGap: CGFloat = DesignTokens.Space.s12
    /// The error card and "+ New workspace" sit just under the rows.
    static let cardGap: CGFloat = DesignTokens.Space.s2
    static let newWorkspaceGap: CGFloat = DesignTokens.Space.s4
    /// The workspace count at the right of WORKSPACES.
    static let countWidth = Scale.length(30)
    static let countRight = Scale.length(40)
    /// Initialize git block: `margin-top: 12px; padding: 12px 10px`, gap 10, button 28.
    static let noGitHeight = Scale.length(92)
    static let noGitPadding: CGFloat = DesignTokens.Space.s12
    static let noGitGap: CGFloat = DesignTokens.Space.s10
    static let buttonHeight: CGFloat = DesignTokens.Space.s28
    /// Add project › of a workspace row: `width: 260px`.
    static let addProjectMenuWidth = Scale.length(260)
}

/// The sidebar of the Workspaces mode: YOUR BRANCH (or YOUR FOLDER) with its tabs, WORKSPACES,
/// "+ New workspace", EXTERNAL, or the Initialize git note in a plain folder.
///
/// Agents' copies are listed under the copy they came from (`WorkspacesSidebar+Worktrees.swift`).
package final class WorkspacesSidebar: FlippedView, ClipWidthDocument {
    /// The accessibility identifier of the YOUR BRANCH row, the main checkout's.
    package static let mainRowIdentifier = "workspacesSidebar.mainRow"

    weak var project: ProjectStore?
    let hooks: WindowHooks
    /// Opens the New workspace dialog, filled with a request's fields for Try again… on a rolled back card.
    var onNewWorkspaceWithOptions: ((NewWorkspaceRequest?) -> Void)?

    private let ownTitle = SectionLabel()
    let mainRow = WorkspaceRowView()
    private var tabRows: [UUID: TabRowView] = [:]
    private let workspacesTitle = SectionLabel()
    private let workspacesCount = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let noWorkspaces = TextLabel(
        "No workspaces yet",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    var rows: [URL: WorkspaceRowView] = [:]
    /// "creating…" rows of the workspaces being made, by ``PendingWorkspace/id``.
    private var creatingRows: [UUID: WorkspaceRowView] = [:]
    private var renameRow: (URL, WorkspaceRenameRow)?
    /// The row of the tab being renamed from its row's menu.
    private var tabRenameRow: (UUID, TabRenameRow)?
    private var errorCard: (WorkspaceCreationError, WorkspaceErrorCard)?
    private let newWorkspace: SplitChromeButton
    private let noGit = NoGitBlock()
    /// Rows of agents' copies and external worktrees, by path.
    let worktreeRows = WorktreeRowCache()
    /// The `⑂ agent worktrees` rows that are open, of every place's sidebar in the window; all start closed.
    let copyGroups: CopyGroupStates
    /// EXTERNAL starts closed, like UNVERSIONED in Review.
    var isExternalOpen = false
    /// Clean up is reading the copies or asking: a second click, such as a double-click's, does nothing.
    var isAskingCleanup = false
    let externalHeader = ExternalHeader()
    /// The problems of the machines of the workspaces, once each above the list.
    var banners: [MachineBannerView] = []
    /// The rows of the project's other places: their main checkouts and workspaces.
    let placeRows = PlaceRowCache()
    private var order: [Slot] = []
    private var loop: ObservationLoop?

    /// Creates the sidebar content for `project`; `copyGroups` is the window's, shared by its places' sidebars.
    package init(project: ProjectStore, hooks: WindowHooks, copyGroups: CopyGroupStates) {
        self.project = project
        self.hooks = hooks
        self.copyGroups = copyGroups
        var openOptions: (() -> Void)?
        var showMenu: ((ChromeButton) -> Void)?
        var create: ((AgentKind) -> Void)?
        newWorkspace = SplitChromeButton(
            "New workspace",
            onMain: { create?(.defaultAgent) },
            onMore: { showMenu?($0) }
        )
        super.init(frame: .zero)
        newWorkspace.more.toolTip = "Shell or options"
        WorkspaceRowContent.alignWithRows(newWorkspace.main)
        newWorkspace.trailingInset = SidebarGridMetrics.rightPadding
        openOptions = { [weak self] in self?.onNewWorkspaceWithOptions?(nil) }
        create = { [weak self] agent in self?.createWorkspace(agent: agent) }
        showMenu = { [weak self] button in
            self?.showNewWorkspaceMenu(from: button, openOptions: openOptions, create: create)
        }
        mainRow.onOpen = { [weak self, weak project] in
            guard let self, let project else { return }
            self.clickRow(project.main, project: project)
        }
        mainRow.onReview = { [weak self, weak project] in
            guard let self, let project else { return }
            self.reviewMain(of: project)
        }
        mainRow.onMenu = { [weak self] point in
            guard let self, let project = self.project else { return }
            self.showMainMenu(of: project, at: point)
        }
        mainRow.setAccessibilityIdentifier(Self.mainRowIdentifier)
        noGit.onInitialize = { [weak project] in Task { @MainActor in await project?.initializeGit() } }
        externalHeader.onToggle = { [weak self] in self?.toggleExternal() }
        placeRows.wire = { [weak self] row, store, path in self?.wirePlaceRow(row, of: store, at: path) }
        [ownTitle, mainRow, workspacesTitle, workspacesCount, noWorkspaces, newWorkspace, noGit]
            .forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Render

    /// Renders now after a change the loop does not observe, such as a group opened by a click: a plain
    /// ``render()`` would leave the rows it shows unobserved, and they would not follow their copies.
    func renderObserved() {
        loop?.renderNow()
    }

    // Another place's sidebar may have opened or closed a row of this one's meanwhile, which no store tells.
    override package func viewDidUnhide() {
        super.viewDidUnhide()
        renderObserved()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { renderObserved() }
    }

    func render() {
        guard let project else { return }
        let isGit = project.repository.isGit
        let hasRepositories = project.repository.hasRepositories
        var order: [Slot] = []
        // Before any row is placed, YOUR BRANCH's children included: the field is one workspace's, and
        // a workspace gone meanwhile has none.
        let renamingPath = Self.renamingPath(of: project)
        if renameRow?.0 != renamingPath || !project.workspaces.contains(where: { $0.path == renamingPath }) {
            renameRow?.1.removeFromSuperview()
            renameRow = nil
        }

        let places = listedPlaces(of: project)
        if let (id, row) = tabRenameRow, !places.contains(where: { $0.renaming == .tabRow(id) }) {
            row.removeFromSuperview()
            tabRenameRow = nil
        }

        let rootRow = project.multiRepoRootRow
        ownTitle.text = isGit && rootRow == nil ? "YOUR BRANCH" : "YOUR FOLDER"
        newWorkspace.main.toolTip = Keymap.tip(
            rootRow == nil
                ? "\(AgentKind.defaultAgent.name.capitalized) in a new workspace from \(project.mainName)"
                    + (placeMachine(of: project).map { " on \($0.name)" } ?? "")
                : "Choose the projects of a new workspace",
            command: "newWorkspace",
            in: project.app?.settings.keymap ?? [:]
        )
        appendBanners(project, into: &order)
        order.append(
            Slot(ownTitle, WorkspacesSidebarMetrics.labelHeight, banners.isEmpty ? 0 : MachineMetrics.bannerGap)
        )
        // Every place's rows, each with its tabs and copies, in the same order in every place's sidebar.
        var shownTabRows = Set<UUID>()
        for store in places {
            appendMain(of: store, into: &order, shown: &shownTabRows)
        }

        noGit.isHidden = hasRepositories || project.repository == .unknown
        if !noGit.isHidden {
            order.append(Slot(noGit, WorkspacesSidebarMetrics.noGitHeight, WorkspacesSidebarMetrics.sectionGap))
        }

        renderWorkspaces(
            project,
            places: places,
            hasRepositories: hasRepositories,
            into: &order,
            tabRows: &shownTabRows
        )
        for (id, row) in tabRows where !shownTabRows.contains(id) {
            row.removeFromSuperview()
            tabRows[id] = nil
        }
        worktreeRows.prune(keeping: Set(order.map { ObjectIdentifier($0.view) }))
        prunePlaceRows(keeping: order)
        copyGroups[project].keepTabs(Set(project.tabs.map(\.id)))
        for view in order.map(\.view) where view.superview !== self { addSubview(view) }
        let reviewTip = Keymap.tip("Review changes", command: "reviewMode", in: project.app?.settings.keymap ?? [:])
        for case let row as WorkspaceRowView in subviews { row.reviewTip = reviewTip }
        self.order = order
        needsLayout = true
        // The sidebar sizes this view to its content: opening a group of copies changes no store, so
        // nothing else would make it measure again.
        enclosingScrollView?.superview?.needsLayout = true
    }

    /// The row of the main checkout: its branch, or in a folder of several repositories the folder's name,
    /// how many projects it holds and every project's changes.
    static func mainContent(
        of project: ProjectStore,
        activeTab: TabModel?,
        rootRow: MultiRepoRootRow?
    ) -> WorkspaceRowContent {
        let mainStatus = project.mainStatus
        let mainTabs = project.mainTabs
        // Lit like a workspace row while its tab is the active one; with several tabs their rows are.
        let isMainCurrent = mainTabs.count == 1 && activeTab === mainTabs.first
        let main = project.main
        var content = WorkspaceRowContent(
            name: project.mainName,
            note: project.mainNote,
            status: mainTabs.isEmpty ? .idle : mainStatus.dotStyle,
            agentStatus: mainTabs.isEmpty ? .idle : mainStatus,
            noteColor: mainStatus == .needsYou
                ? Theme.Color.statusWaiting : (isMainCurrent ? Theme.Color.textBody : Theme.Color.textMuted),
            isCurrent: isMainCurrent,
            diff: project.repository.isGit && (main.additions != 0 || main.deletions != 0)
                ? (main.additions, main.deletions) : nil,
            context: project.mainContextMeter
        )
        if let rootRow {
            content.name = project.project.name
            content.note = rootRow.note
            content.diff =
                rootRow.additions != 0 || rootRow.deletions != 0 ? (rootRow.additions, rootRow.deletions) : nil
        }
        return content
    }

    /// YOUR BRANCH's row of `store`, this sidebar's place or another one, with what stands under it: the agents'
    /// copies whose tab is closed, then its tabs with the copies of each.
    ///
    /// Another place's rows show what they show in its own sidebar, only none of them lit: its tab is not in front.
    private func appendMain(of store: ProjectStore, into order: inout [Slot], shown: inout Set<UUID>) {
        let activeTab = frontTab(of: store)
        let row = mainRow(of: store)
        var content = Self.mainContent(of: store, activeTab: activeTab, rootRow: store.multiRepoRootRow)
        markMachine(of: store.main, in: store, content: &content)
        row.show(content)
        row.showUnseen(store.unseenEvent(ofRow: store.main))
        order.append(Slot(row, row.height, 0))
        let isGit = store.repository.isGit
        if isGit {
            appendAgentCopies(of: store.main, madeBy: nil, project: store, into: &order)
        }
        guard store.listsTabRows(at: store.main.path) else { return }
        for tab in store.mainTabs {
            order.append(tabRow(tab, of: store, isCurrent: activeTab === tab))
            shown.insert(tab.id)
            if isGit {
                appendAgentCopies(of: store.main, madeBy: tab, project: store, into: &order)
            }
        }
    }

    private func renderWorkspaces(
        _ project: ProjectStore,
        places: [ProjectStore],
        hasRepositories: Bool,
        into order: inout [Slot],
        tabRows shownTabRows: inout Set<UUID>
    ) {
        let views: [NSView] = [
            workspacesTitle, workspacesCount, noWorkspaces, newWorkspace, externalHeader,
        ]
        views.forEach { $0.isHidden = !hasRepositories }
        guard hasRepositories else {
            creatingRows.values.forEach { $0.removeFromSuperview() }
            creatingRows.removeAll()
            rows.values.forEach { $0.removeFromSuperview() }
            rows.removeAll()
            return
        }
        workspacesTitle.text = "WORKSPACES"
        order.append(Slot(workspacesTitle, WorkspacesSidebarMetrics.labelHeight, WorkspacesSidebarMetrics.sectionGap))
        let firstRow = order.count

        let alive = Set(project.workspaces.map(\.path))
        for (path, row) in rows where !alive.contains(path) {
            row.removeFromSuperview()
            rows[path] = nil
        }
        // One an agent in the main checkout made is listed here too, as one made with New workspace:
        // nothing stands under YOUR BRANCH.
        for store in places {
            let isOwn = store === project
            let context = RowContext(
                project: store,
                activeTab: frontTab(of: store),
                renamingPath: isOwn ? Self.renamingPath(of: project) : nil
            )
            for workspace in store.topLevelWorkspaces {
                appendWorkspace(workspace, depth: 0, context: context, into: &order, shown: &shownTabRows)
                appendChildren(of: workspace, depth: 1, context: context, into: &order, shown: &shownTabRows)
            }
            if isOwn { appendPending(project, into: &order) }
        }
        // The rows this section shows, those of other projects' children and of the ones being made
        // included.
        let listed = order[firstRow...].count { $0.view is WorkspaceRowView || $0.view is WorkspaceRenameRow }
        workspacesCount.stringValue = listed == 0 ? "" : "\(listed)"
        // A workspace whose ws-N is still being picked has no row yet.
        noWorkspaces.isHidden = listed > 0 || project.creatingWorkspaces.contains { $0.name.isEmpty }
        if !noWorkspaces.isHidden {
            order.insert(Slot(noWorkspaces, WorkspacesSidebarMetrics.labelHeight, 0), at: firstRow)
        }
        order.append(Slot(newWorkspace, Metrics.modeRowHeight, WorkspacesSidebarMetrics.newWorkspaceGap))
        appendExternal(project: project, activeTab: project.activeTab, into: &order)
    }

    /// The workspaces being created at the end of the list and the card of one that could not be;
    /// those made under a listed workspace stand under it.
    private func appendPending(_ project: ProjectStore, into order: inout [Slot]) {
        let named = Self.namedPending(of: project)
        let alive = Set(named.map(\.id))
        for (id, row) in creatingRows where !alive.contains(id) {
            row.removeFromSuperview()
            creatingRows[id] = nil
        }
        let listed = Set(project.workspaces.map { Self.pathKey($0.path) })
        for pending in named {
            guard pending.parent.map({ !listed.contains(Self.pathKey($0)) }) ?? true else { continue }
            order.append(pendingRow(pending, depth: 0))
        }
        if errorCard?.0 != project.workspaceError {
            errorCard?.1.removeFromSuperview()
            errorCard = project.workspaceError.map { ($0, makeErrorCard($0, project: project)) }
        }
        if let card = errorCard?.1 {
            order.append(Slot(card, card.height(forWidth: bounds.width), WorkspacesSidebarMetrics.cardGap))
        }
    }

    /// The workspaces being made that have a row: the name is not known until the next free ws-N
    /// comes back.
    private static func namedPending(of project: ProjectStore) -> [PendingWorkspace] {
        project.creatingWorkspaces.filter { !$0.name.isEmpty }
    }

    /// The "creating…" row of a workspace being made: one an agent asked for has a grey ring.
    private func pendingRow(_ pending: PendingWorkspace, depth: Int) -> Slot {
        let row = creatingRows[pending.id] ?? makeCreatingRow(pending.id)
        var content = WorkspaceRowContent(
            name: pending.rowName,
            note: pending.note,
            status: pending.createdBy == .agent ? .idle : .working,
            noteColor: Theme.Color.textMuted,
            isCurrent: false,
            diff: nil,
            hint: nil
        )
        content.depth = depth
        content.runningSetup = pending.setupCommand
        row.show(content)
        return Slot(row, Metrics.workspaceRowHeight, 0)
    }

    // MARK: - Child workspaces

    /// What every workspace row of one render shares.
    private struct RowContext {
        let project: ProjectStore
        let activeTab: TabModel?
        let renamingPath: URL?
    }

    /// The workspace being renamed, `nil` when none is.
    private static func renamingPath(of project: ProjectStore) -> URL? {
        if case .workspace(let path) = project.renaming { return path }
        return nil
    }

    /// The row of a listed workspace with what stands under it: its actions, the agents' copies whose
    /// tab is closed, then its tabs with the copies of each.
    private func appendWorkspace(
        _ workspace: WorkspaceModel,
        depth: Int,
        context: RowContext,
        into order: inout [Slot],
        shown: inout Set<UUID>
    ) {
        let project = context.project
        let status = project.status(of: workspace)
        let indent = WorkspaceRowContent.indent(ofDepth: depth)
        if workspace.path == context.renamingPath {
            let row = renameRow?.1 ?? makeRenameRow(workspace)
            row.depthIndent = indent
            order.append(Slot(row, row.height(forWidth: bounds.width), 0))
            rows[workspace.path]?.isHidden = true
            return
        }
        let row = workspaceRow(workspace, of: project)
        row.isHidden = false
        var content = rowContent(workspace, status: status, project: project, activeTab: context.activeTab)
        content.depth = depth
        let isMissing = workspace.availability == .missing
        row.show(isMissing ? missingContent(content) : content)
        row.showUnseen(isMissing ? nil : project.unseenEvent(ofRow: workspace))
        row.showLinks(isMissing ? missingLinks(for: workspace, project: project) : [])
        order.append(Slot(row, row.height(forWidth: bounds.width), 0))
        let under = order.count
        appendAgentCopies(of: workspace, madeBy: nil, project: project, into: &order)
        appendTabRows(of: workspace, project: project, activeTab: context.activeTab, into: &order, shown: &shown)
        for slot in order[under...] {
            (slot.view as? DepthIndented)?.depthIndent = indent
        }
    }

    /// The children of `workspace`, nested, then those being made under it.
    private func appendChildren(
        of workspace: WorkspaceModel,
        depth: Int,
        context: RowContext,
        into order: inout [Slot],
        shown: inout Set<UUID>
    ) {
        let project = context.project
        for child in project.children(of: workspace) {
            appendWorkspace(child, depth: depth, context: context, into: &order, shown: &shown)
            appendChildren(of: child, depth: depth + 1, context: context, into: &order, shown: &shown)
        }
        // The rows being made are this place's own: another place's sidebar lists only its workspaces.
        guard project === self.project else { return }
        let key = Self.pathKey(workspace.path)
        let pending = project.creatingWorkspaces.filter {
            !$0.name.isEmpty && $0.parent.map(Self.pathKey) == key
        }
        for made in pending {
            order.append(pendingRow(made, depth: depth))
        }
    }

    /// Lists the tabs of a workspace with several under its row, each with the copies its agent asked for.
    ///
    /// A pane moved out to a tab of its own: the tabs are listed under the row and, as under main,
    /// the row of the tab in front is the one lit.
    ///
    /// A missing workspace's tabs are folded into its block: their status no longer means anything
    /// there.
    private func appendTabRows(
        of workspace: WorkspaceModel,
        project: ProjectStore,
        activeTab: TabModel?,
        into order: inout [Slot],
        shown: inout Set<UUID>
    ) {
        guard project.listsTabRows(at: workspace.path) else { return }
        for tab in project.tabs(for: workspace) {
            order.append(tabRow(tab, of: project, isCurrent: activeTab === tab))
            shown.insert(tab.id)
            appendAgentCopies(of: workspace, madeBy: tab, project: project, into: &order)
        }
    }

    /// What a workspace row shows: name, note, status and its diff against the branch it merges into.
    func rowContent(
        _ workspace: WorkspaceModel,
        status: AgentStatus,
        project: ProjectStore,
        activeTab: TabModel?
    ) -> WorkspaceRowContent {
        let tab = project.tab(for: workspace)
        let isCurrent = tab != nil && activeTab === tab && !project.listsTabRows(at: workspace.path)
        var content = WorkspaceRowContent(
            name: workspace.name,
            note: project.rowNote(for: workspace),
            status: tab == nil ? .idle : status.dotStyle,
            agentStatus: tab == nil ? .idle : status,
            noteColor: status == .needsYou
                ? Theme.Color.statusWaiting : (isCurrent ? Theme.Color.textBody : Theme.Color.textMuted),
            isCurrent: isCurrent,
            diff: workspace.isMerged ? (0, 0) : (workspace.additions, workspace.deletions),
            hint: nil
        )
        content.context = project.contextMeter(for: workspace)
        // A workspace of several repositories: its projects after the note, every project's lines.
        if let group = project.groupRow(of: workspace) {
            content.projects = group.projects
            if !workspace.isMerged { content.diff = (group.additions, group.deletions) }
        }
        if project.isPreparing(workspace) {
            content.status = .idle
            content.diff = nil
        }
        content.runningSetup = project.runningSetup(at: workspace.path)
        markMachine(of: workspace, in: project, content: &content)
        // A merge or rebase stopped halfway waits for the user, whatever its agent does: `merging · 2 conflicts`.
        if workspace.stoppedOperation != nil {
            content.status = .waiting
            content.noteColor = Theme.Color.statusWaiting
        }
        switch project.setupStatus(at: workspace.path) {
        // Running again it reads "setting up · …".
        case .failed(let failure) where !failure.isRunning:
            let projects = failure.projects.joined(separator: ", ")
            content.note = projects.isEmpty ? "setup failed" : "setup failed · \(projects)"
            content.noteColor = Theme.Color.statusError
        // The user's own stop, not an error; running again it reads "setting up · …".
        case .stopped(let stop) where !stop.isRunning:
            content.note = "setup stopped"
        // Its agent's "needs you" comes first; running again it reads "full setup…".
        case .fullSetupFailed(let failure) where !failure.isRunning && status != .needsYou:
            content.noteColor = Theme.Color.statusError
        default:
            break
        }
        return content
    }

    // MARK: - Row factories

    /// The row of a tab of `store` under its copy's row, by the tab's title; its rename field while it is renamed
    /// from the row's menu.
    private func tabRow(_ tab: TabModel, of store: ProjectStore, isCurrent: Bool) -> Slot {
        if store.renaming == .tabRow(tab.id) {
            tabRows.removeValue(forKey: tab.id)?.removeFromSuperview()
            let row = tabRenameRow.flatMap { $0.0 == tab.id ? $0.1 : nil } ?? makeTabRenameRow(tab, of: store)
            return Slot(row, row.height(forWidth: bounds.width), 0)
        }
        let row = tabRows[tab.id] ?? makeTabRow(tab, of: store)
        row.show(
            tab: tab,
            title: store.title(of: tab),
            tip: store.titleTip(of: tab),
            isCurrent: isCurrent,
            context: store.contextMeter(of: tab),
            unseen: store.unseenEvent(of: tab)
        )
        return Slot(row, Metrics.subRowHeight, 0)
    }

    private func makeTabRenameRow(_ tab: TabModel, of store: ProjectStore) -> TabRenameRow {
        tabRenameRow?.1.removeFromSuperview()
        let row = TabRenameRow(
            kind: tab.primaryKind,
            title: store.title(of: tab),
            automatic: store.automaticTitle(of: tab)
        )
        row.field.onCommit = { [weak store, weak tab] title in
            guard let store, let tab else { return }
            store.rename(tab, to: title)
        }
        row.field.onCancel = { [weak store] in store?.cancelRename() }
        tabRenameRow = (tab.id, row)
        addSubview(row)
        DispatchQueue.main.async { [weak row] in row?.field.beginEditing() }
        return row
    }

    /// The menu of a tab's row: the menu of its tab in the strip, whose Rename tab… edits the name in the row.
    ///
    /// A tab of another place shows that place first, as a right click on its tab in the strip does.
    private func showTabMenu(of tab: TabModel, in store: ProjectStore, at point: NSPoint) {
        guard let project, let root = window?.contentView else { return }
        if store !== project { project.showPlace(store) }
        TabStripView.whenShown(store, in: root) { [weak store, weak tab] strip in
            // The place may have closed the tab while its view came up.
            guard let store, let tab, store.tabs.contains(where: { $0 === tab }) else { return }
            strip.showTabMenu(for: tab, at: point, rename: .tabRow(tab.id))
        }
    }

    /// A click on a tab's row brings the tab forward; another place's shows that place with it, as its tab in the
    /// strip does.
    private func makeTabRow(_ tab: TabModel, of store: ProjectStore) -> TabRowView {
        let row = TabRowView()
        let isOwn = store === project
        row.onOpen = { [weak store, weak tab] in
            guard let store, let tab else { return }
            if isOwn {
                store.activate(tab)
            } else {
                store.tabStore.activate(PlaceTab(store: store, tab: tab))
            }
        }
        row.onMenu = { [weak self, weak store, weak tab] point in
            guard let self, let store, let tab else { return }
            self.showTabMenu(of: tab, in: store, at: point)
        }
        tabRows[tab.id] = row
        addSubview(row)
        return row
    }

    private func makeCreatingRow(_ id: UUID) -> WorkspaceRowView {
        let row = WorkspaceRowView()
        row.onStopSetup = { [weak self] in self?.project?.stopSetup(ofCreating: id) }
        creatingRows[id] = row
        addSubview(row)
        return row
    }

    /// The workspace listed at `path` now.
    ///
    /// Rows are kept by path and outlive the model they were made for: a workspace made again at the
    /// same path gets a new one.
    private static func workspace(at path: URL, in project: ProjectStore?) -> WorkspaceModel? {
        project?.workspaces.first { $0.path == path }
    }

    /// A folder's path for comparing: git prints `/private/var/…` where Foundation says `/var/…`, and
    /// worktree paths end in `/`.
    private static func pathKey(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    func makeRow(_ workspace: WorkspaceModel) -> WorkspaceRowView {
        let row = WorkspaceRowView()
        let path = workspace.path
        row.onOpen = { [weak self] in
            guard let self, let project = self.project, let workspace = Self.workspace(at: path, in: project) else {
                return
            }
            self.clickRow(workspace, project: project)
        }
        row.onReview = { [weak self] in
            guard let self, let project = self.project, let workspace = Self.workspace(at: path, in: project) else {
                return
            }
            self.hooks.perform(.reviewChanges(project, workspace))
        }
        row.onMenu = { [weak self] point in
            guard let self, let project = self.project, let workspace = Self.workspace(at: path, in: project) else {
                return
            }
            self.showMenu(for: workspace, in: project, at: point)
        }
        row.onStopSetup = { [weak self] in
            guard let project = self?.project else { return }
            Task { await project.stopSetup(at: path) }
        }
        rows[path] = row
        addSubview(row)
        return row
    }

    private func makeRenameRow(_ workspace: WorkspaceModel) -> WorkspaceRenameRow {
        let row = WorkspaceRenameRow(name: workspace.name)
        let path = workspace.path
        row.field.onCommit = { [weak project] name in
            guard let workspace = Self.workspace(at: path, in: project) else { return }
            project?.rename(workspace, to: name)
        }
        row.field.onCancel = { [weak project] in project?.cancelRename() }
        renameRow = (workspace.path, row)
        addSubview(row)
        DispatchQueue.main.async { [weak row] in row?.field.beginEditing() }
        return row
    }

    private func makeErrorCard(_ error: WorkspaceCreationError, project: ProjectStore) -> WorkspaceErrorCard {
        let card = WorkspaceErrorCard(error)
        card.onAction = { [weak self, weak project] action in
            guard let self, let project else { return }
            switch action {
            case .useSuggested:
                Task { await project.retryWorkspaceWithSuggestedName() }
            case .tryAgain:
                Task { await project.retryWorkspace() }
            case .showFolder:
                let folder = project.workspacesFolder
                NSWorkspace.shared.activateFileViewerSelecting([
                    FinderPaths.isFolder(folder) ? folder : project.project.root
                ])
            case .deleteLeftBehind:
                self.deleteLeftBehind(of: error, from: project)
            case .dismiss:
                project.dismissWorkspaceError()
            }
        }
        addSubview(card)
        return card
    }

    /// Delete it… on a card whose rollback left worktrees behind: the ordinary Delete of the first one,
    /// in the project that lists it.
    ///
    /// The rollback only schedules a refresh, so a quick click may come before any project lists the
    /// worktree; then the project is read first.
    private func deleteLeftBehind(of error: WorkspaceCreationError, from project: ProjectStore) {
        let worktrees = error.leftBehind
        let candidates = [project] + (project.app?.projects.filter { $0 !== project } ?? [])
        if openDelete(of: worktrees, in: candidates, from: project) { return }
        Task { [weak self, weak project] in
            await project?.refreshGit()
            // Re-check after await: the card may have been dismissed or the project closed meanwhile.
            guard let self, let project, project.workspaceError?.leftBehind == worktrees else { return }
            _ = self.openDelete(of: worktrees, in: [project], from: project)
        }
    }

    /// Opens Delete of the first of `worktrees` some project lists; false when none lists any.
    private func openDelete(of worktrees: [URL], in candidates: [ProjectStore], from project: ProjectStore) -> Bool {
        for path in worktrees {
            let key = Self.pathKey(path)
            for owner in candidates {
                guard let model = owner.workspaces.first(where: { Self.pathKey($0.path) == key }) else {
                    continue
                }
                project.dismissWorkspaceError()
                if owner !== project { project.app?.select(owner) }
                hooks.perform(.deleteWorkspace(owner, model))
                return true
            }
        }
        return false
    }

    // MARK: - Layout

    /// Takes the clip view's width.
    func resize(width: CGFloat) {
        guard frame.width != width else { return }
        setFrameSize(NSSize(width: width, height: frame.height))
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        var y: CGFloat = 0
        for slot in order {
            y += slot.margin
            let measured = measuredHeight(of: slot.view, planned: slot.height)
            slot.view.frame = NSRect(x: 0, y: y, width: bounds.width, height: measured)
            y += measured
        }
        let titleFrame = workspacesTitle.frame
        typealias Dims = WorkspacesSidebarMetrics
        place(
            workspacesCount,
            x: bounds.width - Dims.countRight,
            top: titleFrame.minY,
            height: Dims.labelHeight,
            width: Dims.countWidth
        )
        workspacesCount.alignment = .right
        noWorkspaces.frame.origin.x = Dims.labelPadding
    }

    private func measuredHeight(of view: NSView, planned: CGFloat) -> CGFloat {
        if let banner = view as? MachineBannerView { return banner.height(forWidth: bounds.width) }
        if let card = view as? WorkspaceErrorCard { return card.height(forWidth: bounds.width) }
        if let actions = view as? RowActionsView { return actions.height(forWidth: bounds.width) }
        if let row = view as? WorkspaceRowView { return row.height(forWidth: bounds.width) }
        if let rename = view as? WorkspaceRenameRow { return rename.height(forWidth: bounds.width) }
        if let rename = view as? TabRenameRow { return rename.height(forWidth: bounds.width) }
        return planned
    }

    /// Height of the content, for scrolling.
    var contentHeight: CGFloat {
        order.reduce(0) { $0 + measuredHeight(of: $1.view, planned: $1.height) + $1.margin }
    }

    // MARK: - Menus

    /// "+ New workspace" and its agents and Shell: a workspace from the main branch, or in a folder of several
    /// repositories the form, where its projects are checked.
    private func createWorkspace(agent: AgentKind) {
        guard let project else { return }
        guard !project.repository.isMultiRepo else {
            onNewWorkspaceWithOptions?(NewWorkspaceRequest(agent: agent))
            return
        }
        Task { @MainActor [weak project] in await project?.newWorkspace(agent: agent) }
    }

    private func showNewWorkspaceMenu(
        from button: ChromeButton,
        openOptions: (() -> Void)?,
        create: ((AgentKind) -> Void)?
    ) {
        guard let window, let project else { return }
        let keymap = project.app?.settings.keymap ?? [:]
        let newKey = Keymap.keys(ofCommand: "newWorkspace", in: keymap)
        let kinds: [MenuEntry] = (AgentKind.agents + [.shell]).map { kind in
            var item = MenuItem(kind.name.capitalized, glyph: kind.mark, key: kind == .defaultAgent ? newKey : nil) {
                create?(kind)
            }
            item.iconColor = kind.markColor
            return .item(item)
        }
        let options = MenuItem("With options…", key: Keymap.keys(ofCommand: "newWorkspaceOptions", in: keymap)) {
            openOptions?()
        }
        let hooks = self.hooks
        let settings = MenuItem("Workspace settings…", icon: .gear) { [weak project] in
            guard let project else { return }
            // This Mac's settings first, from a place on a server too: its Machine select shows the others.
            let thisMac = project.isServerPlace ? project.placeGroup.first { !$0.isServerPlace } : nil
            hooks.perform(.openWorkspaceSettings(thisMac ?? project))
        }
        let menu = PopupMenu(
            kinds + [.item(options), .divider, .item(settings)],
            width: newWorkspace.frame.width
        )
        button.isOn = true
        let anchor = newWorkspace.convert(newWorkspace.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak button] in button?.isOn = false }
    }

    /// Review of the main checkout; a folder of several repositories that is no repository itself has no
    /// checkout of its own, so the Review mode shows its projects.
    private func reviewMain(of project: ProjectStore) {
        guard project.repository.isGit else {
            project.show(.review)
            return
        }
        hooks.perform(.reviewChanges(project, project.main))
    }

    /// The context menu of YOUR BRANCH's row of `project`: this sidebar's, or another place's listed here.
    ///
    /// The menu of another place's row shows over this place; only an item that acts in that place shows it.
    func showMainMenu(of project: ProjectStore, at point: NSPoint) {
        guard let window else { return }
        var items: [MenuEntry] = [
            .item(
                MenuItem(
                    "Open tab",
                    icon: .terminal,
                    action: inPlace(of: project) { [weak project] in
                        project?.openMain()
                    }
                )
            )
        ]
        if project.repository.isMultiRepo, !project.repository.isGit {
            items.append(
                .item(
                    MenuItem(
                        "Review",
                        icon: .review,
                        action: inPlace(of: project) { [weak self, weak project] in
                            guard let project else { return }
                            self?.reviewMain(of: project)
                        }
                    )
                )
            )
        }
        if project.repository.isGit {
            let hooks = self.hooks
            let review = MenuItem(
                "Review",
                icon: .review,
                action: inPlace(of: project) { [weak project] in
                    guard let project else { return }
                    hooks.perform(.reviewChanges(project, project.main))
                }
            )
            items.append(.item(review))
            items.append(
                .item(
                    MenuItem(
                        "Commit…",
                        icon: .commit,
                        key: Keymap.keys(ofCommand: "commit", in: project.app?.settings.keymap ?? [:]),
                        action: inPlace(of: project) { [weak project] in
                            guard let project else { return }
                            hooks.perform(
                                .commit(
                                    project,
                                    CommitRequest(copy: project.main, allFiles: false, message: nil) { _ in }
                                )
                            )
                        }
                    )
                )
            )
        }
        // A server's folder is not on this Mac: Finder has nothing to show.
        let reveal = revealItems(for: project.main.path)
        items += reveal.filter { entry in
            guard project.isServerPlace, case .item(let item) = entry else { return true }
            return item.title != "Reveal in Finder"
        }
        var entries = offlineEntries(items, for: .branch(project.project.root.path))
        let places = placeItems(for: project)
        if !places.isEmpty { entries += [.divider] + places }
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    /// Opens the context menu of YOUR BRANCH's row, as a right click on it would; for the harness.
    package func showMainMenu() {
        guard let project else { return }
        let row = mainRow
        showMainMenu(of: project, at: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil))
    }

    /// Opens the context menu of the row for `folderName`, as a right click on it would; for the harness.
    package func showMenu(forWorkspace folderName: String) {
        guard let project, let workspace = project.workspaces.first(where: { $0.folderName == folderName }),
            let row = rows[workspace.path]
        else { return }
        showMenu(for: workspace, in: project, at: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil))
    }

    /// Disables a Merge or Push row and says why: briefly on the right, in full in the hint.
    private static func finishItem(_ item: MenuItem, block: FinishBlock?) -> MenuItem {
        guard let block else { return item }
        var item = item
        item.isEnabled = false
        item.note = block.note
        item.hint = block.reason
        return item
    }

    /// Run full setup, disabled with the reason on the right while it cannot run; none without a full
    /// setup or while it runs.
    private func fullSetupItems(for path: URL, in project: ProjectStore) -> [MenuEntry] {
        guard project.workspaceSettings().fullSetup != nil, !project.runsFullSetup(at: path) else { return [] }
        var item = MenuItem(
            "Run full setup",
            icon: .update,
            action: inPlace(of: project) { [weak project] in
                guard let project else { return }
                Task { await project.runFullSetup(in: path) }
            }
        )
        if let block = project.fullSetupBlock(at: path) {
            item.isEnabled = false
            item.note = block.reason
        }
        return [.item(item)]
    }

    /// The context menu of the row of `workspace` of `project`: this sidebar's, or another place's listed here.
    ///
    /// The menu of another place's row shows over this place; only an item that acts in that place shows it.
    func showMenu(for workspace: WorkspaceModel, in project: ProjectStore, at point: NSPoint) {
        guard let window else { return }
        let hooks = self.hooks
        let mergeInto = project.mergeTarget(of: workspace).name
        let path = workspace.path
        let stopTitle =
            project.runningSetup(at: path) != nil
            ? "Stop setup" : project.runsFullSetup(at: path) ? "Stop full setup" : nil
        let stopSetup: [MenuEntry] =
            stopTitle.map { title in
                [
                    .item(
                        MenuItem(title, icon: .close) { [weak project] in
                            guard let project else { return }
                            Task { await project.stopSetup(at: path) }
                        }
                    ),
                    .divider,
                ]
            } ?? []
        let group = project.groupRow(of: workspace)
        // The root's full setup is its window's: a workspace of several repositories never runs it.
        let fullSetup = group == nil ? fullSetupItems(for: path, in: project) : []
        let several = group.flatMap { $0.names.count > 1 ? $0 : nil }
        let mergeTitle = several.map { GroupFinishTitle.merge($0.finishCount) } ?? "Merge into \(mergeInto)…"
        let addProject: [MenuEntry] = group == nil ? [] : [.divider, .item(addProjectItem(to: workspace, in: project))]
        let entries: [MenuEntry] =
            stopSetup + [
                .item(
                    MenuItem(
                        "Open tab",
                        icon: .terminal,
                        action: inPlace(of: project) { [weak project, weak workspace] in
                            guard let workspace else { return }
                            project?.open(workspace)
                        }
                    )
                ),
                .item(
                    MenuItem(
                        "Review",
                        icon: .review,
                        action: inPlace(of: project) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.perform(.reviewChanges(project, workspace))
                        }
                    )
                ),
            ] + fullSetup + [
                .item(
                    Self.finishItem(
                        MenuItem(
                            mergeTitle,
                            icon: .merge,
                            action: inPlace(of: project) { [weak project, weak workspace] in
                                guard let project, let workspace else { return }
                                hooks.perform(.merge(project, workspace))
                            }
                        ),
                        block: workspace.mergeBlock
                    )
                ),
                .item(
                    Self.finishItem(
                        MenuItem(
                            "Push branch",
                            icon: .push,
                            action: inPlace(of: project) { [weak project, weak workspace] in
                                guard let project, let workspace else { return }
                                hooks.perform(.pushWorkspace(project, workspace))
                            }
                        ),
                        block: workspace.pushBlock
                    )
                ),
            ] + moveItems(for: workspace, in: project) + addProject + [
                .item(
                    MenuItem(
                        "Rename…",
                        icon: .pencil,
                        hint: "Renames it in the list and its tab; the branch and folder stay",
                        action: inPlace(of: project) { [weak project, weak workspace] in
                            guard let workspace else { return }
                            project?.beginRename(.workspace(workspace.path))
                        }
                    )
                )
            ] + revealItems(for: workspace.path) + [
                .divider,
                .item(
                    {
                        var item = MenuItem(
                            "Delete workspace…",
                            icon: .trash,
                            action: inPlace(of: project) { [weak project, weak workspace] in
                                guard let project, let workspace else { return }
                                hooks.perform(.deleteWorkspace(project, workspace))
                            }
                        )
                        item.isDestructive = true
                        return item
                    }()
                ),
            ]
        // Room for a reason on the right of "Push branch" or "Run full setup".
        let fullSetupBlocked = !fullSetup.isEmpty && project.fullSetupBlock(at: path) != nil
        let blocked = workspace.mergeBlock != nil || workspace.pushBlock != nil || fullSetupBlocked
        let menu = PopupMenu(
            offlineEntries(entries, for: .workspace(workspace.path.path)),
            width: Metrics.rowMenuWidth + (blocked ? 110 : 0)
        )
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    /// Add project ›: the folder's projects the workspace lacks, each `from` the branch its worktree starts at.
    private func addProjectItem(to workspace: WorkspaceModel, in project: ProjectStore) -> MenuItem {
        var item = MenuItem("Add project", icon: .plus)
        item.showsMore = true
        item.submenu = { [weak project, weak workspace] in
            guard let project, let workspace else {
                return PopupMenu([], width: WorkspacesSidebarMetrics.addProjectMenuWidth)
            }
            let addable = project.addableProjects(to: workspace)
            guard !addable.isEmpty else {
                var none = MenuItem("Every project is in it")
                none.isEnabled = false
                return PopupMenu([.item(none)], width: WorkspacesSidebarMetrics.addProjectMenuWidth)
            }
            let entries: [MenuEntry] = addable.map { addable in
                var row = MenuItem(addable.name, icon: .folder) { [weak project, weak workspace] in
                    guard let project, let workspace else { return }
                    Task { await project.addProjectFromMenu(addable.path, to: workspace) }
                }
                row.iconColor = Theme.Color.textMuted
                row.note = "from \(addable.base)"
                return .item(row)
            }
            return PopupMenu(entries, width: WorkspacesSidebarMetrics.addProjectMenuWidth)
        }
        return item
    }

    /// Reveal in Finder and Copy path; `shown` is the folder Finder opens when `path` is gone.
    func revealItems(for path: URL, revealing shown: URL? = nil) -> [MenuEntry] {
        let display = (path.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        return [
            .item(
                MenuItem("Reveal in Finder", icon: .reveal, hint: display) {
                    NSWorkspace.shared.activateFileViewerSelecting([shown ?? path])
                }
            ),
            .item(
                MenuItem("Copy path", icon: .copy, hint: display) { [weak self] in
                    CopyNotice.copy(path.path(percentEncoded: false), as: .folderPath, in: self?.window)
                }
            ),
        ]
    }
}

/// A view of the sidebar with its planned height and the space above it.
struct Slot {
    let view: NSView
    let height: CGFloat
    let margin: CGFloat

    init(_ view: NSView, _ height: CGFloat, _ margin: CGFloat) {
        self.view = view
        self.height = height
        self.margin = margin
    }
}

/// An uppercase group label: `YOUR BRANCH`, `WORKSPACES`.
package final class SectionLabel: FlippedView {
    private let label = TextLabel("", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)

    var text: String = "" {
        didSet {
            guard text != oldValue else { return }
            label.stringValue = text
            needsLayout = true
        }
    }

    /// The width the label's field needs for the text on one line.
    var textWidth: CGFloat { label.fittingWidth }

    init() {
        super.init(frame: .zero)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        let padding = WorkspacesSidebarMetrics.labelPadding
        place(label, x: padding, height: bounds.height, width: bounds.width - padding * 2)
    }
}

/// "Not a git repository…" and the Initialize git button.
private final class NoGitBlock: Surface {
    var onInitialize: (() -> Void)?
    private let text = TextLabel(
        "Not a git repository. Workspaces, review and the Git log need git.",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    .wraps()
    private let button = ChromeButton("Initialize git", style: .secondary)

    init() {
        super.init()
        dividers = [.top]
        button.textColor = Theme.Color.textPrimary
        button.onPress = { [weak self] in self?.onInitialize?() }
        addSubview(text)
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = WorkspacesSidebarMetrics
        let width = bounds.width - Dims.labelPadding * 2
        let height = text.fittingHeight(width: width)
        text.frame = NSRect(x: Dims.labelPadding, y: Dims.noGitPadding, width: width, height: height)
        button.frame = NSRect(
            x: Dims.labelPadding,
            y: Dims.noGitPadding + height + Dims.noGitGap,
            width: button.intrinsicContentSize.width,
            height: Dims.buttonHeight
        )
    }
}
