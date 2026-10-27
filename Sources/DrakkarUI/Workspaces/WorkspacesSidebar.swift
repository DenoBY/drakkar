import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Workspaces sidebar: section labels, New workspace and the Initialize git block.
enum WorkspacesSidebarMetrics {
    /// Section labels and the "No workspaces yet" line: 28 tall, `padding: 0 10px`.
    static let labelHeight = Scale.length(28)
    static let labelPadding = Scale.length(10)
    /// WORKSPACES sits 12 points under the rows above (`margin-top: 12px`).
    static let sectionGap = Scale.length(12)
    /// The error card and "+ New workspace" sit just under the rows.
    static let cardGap = Scale.length(2)
    static let newWorkspaceGap = Scale.length(4)
    /// The workspace count at the right of WORKSPACES.
    static let countWidth = Scale.length(30)
    static let countRight = Scale.length(40)
    /// Initialize git block: `margin-top: 12px; padding: 12px 10px`, gap 10, button 28.
    static let noGitHeight = Scale.length(92)
    static let noGitPadding = Scale.length(12)
    static let noGitGap = Scale.length(10)
    static let buttonHeight = Scale.length(28)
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
    /// Counts row clicks; the menu of a row without tabs shows only for the latest one, as its
    /// sessions are read meanwhile.
    var rowClicks = 0
    /// Rows of child workspaces that live only in another project of a linked parent, by path.
    var elsewhereRows: [URL: WorkspaceRowView] = [:]
    /// The rows of ``elsewhereRows`` the current render shows.
    private var shownElsewhere = Set<URL>()
    /// "creating…" rows of the workspaces being made, by ``PendingWorkspace/id``.
    private var creatingRows: [UUID: WorkspaceRowView] = [:]
    private var renameRow: (URL, WorkspaceRenameRow)?
    private var errorCard: (WorkspaceCreationError, WorkspaceErrorCard)?
    private let newWorkspace: SplitChromeButton
    private let noGit = NoGitBlock()
    /// Rows of agents' copies and external worktrees, by path.
    let worktreeRows = WorktreeRowCache()
    /// The `⑂ agent worktrees` rows that are open; all start closed.
    var openGroups = CopyGroupOpenness()
    /// EXTERNAL starts closed, like UNVERSIONED in Review.
    var isExternalOpen = false
    /// Clean up is reading the copies or asking: a second click, such as a double-click's, does nothing.
    var isAskingCleanup = false
    let externalHeader = ExternalHeader()
    private var order: [Slot] = []
    private var loop: ObservationLoop?

    /// Creates the sidebar content for `project`.
    package init(project: ProjectStore, hooks: WindowHooks) {
        self.project = project
        self.hooks = hooks
        var openOptions: (() -> Void)?
        var showMenu: ((ChromeButton) -> Void)?
        var create: ((AgentKind) -> Void)?
        newWorkspace = SplitChromeButton(
            "New workspace",
            onMain: { create?(.claude) },
            onMore: { showMenu?($0) }
        )
        super.init(frame: .zero)
        newWorkspace.more.toolTip = "Shell or options"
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
        mainRow.onMenu = { [weak self] point in self?.showMainMenu(at: point) }
        mainRow.setAccessibilityIdentifier(Self.mainRowIdentifier)
        noGit.onInitialize = { Task { @MainActor [weak project] in await project?.initializeGit() } }
        externalHeader.onToggle = { [weak self] in self?.toggleExternal() }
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

    func render() {
        guard let project else { return }
        let isGit = project.repository.isGit
        let hasRepositories = project.repository.hasRepositories
        let activeTab = project.activeTab
        var order: [Slot] = []
        shownElsewhere = []
        // Before any row is placed, YOUR BRANCH's children included: the field is one workspace's, and
        // a workspace gone meanwhile has none.
        let renamingPath = Self.renamingPath(of: project)
        if renameRow?.0 != renamingPath || !project.workspaces.contains(where: { $0.path == renamingPath }) {
            renameRow?.1.removeFromSuperview()
            renameRow = nil
        }

        let rootRow = project.multiRepoRootRow
        ownTitle.text = isGit && rootRow == nil ? "YOUR BRANCH" : "YOUR FOLDER"
        newWorkspace.main.toolTip =
            rootRow == nil
            ? "Claude in a new workspace from \(project.mainName)" : "Choose the projects of a new workspace"
        order.append(Slot(ownTitle, WorkspacesSidebarMetrics.labelHeight, 0))
        let mainTabs = project.mainTabs
        mainRow.show(Self.mainContent(of: project, activeTab: activeTab, rootRow: rootRow))
        mainRow.showUnseen(project.unseenEvent(ofRow: project.main))
        order.append(Slot(mainRow, mainRow.height, 0))

        if isGit {
            appendAgentCopies(of: project.main, madeBy: nil, project: project, into: &order)
        }
        var shownTabRows = Set<UUID>()
        if project.listsTabRows(at: project.main.path) {
            for tab in mainTabs {
                order.append(tabRow(tab, isCurrent: activeTab === tab))
                shownTabRows.insert(tab.id)
                if isGit {
                    appendAgentCopies(of: project.main, madeBy: tab, project: project, into: &order)
                }
            }
        }

        noGit.isHidden = hasRepositories || project.repository == .unknown
        if !noGit.isHidden {
            order.append(Slot(noGit, WorkspacesSidebarMetrics.noGitHeight, WorkspacesSidebarMetrics.sectionGap))
        }

        renderWorkspaces(
            project,
            hasRepositories: hasRepositories,
            activeTab: activeTab,
            into: &order,
            tabRows: &shownTabRows
        )
        for (id, row) in tabRows where !shownTabRows.contains(id) {
            row.removeFromSuperview()
            tabRows[id] = nil
        }
        worktreeRows.prune(keeping: Set(order.map { ObjectIdentifier($0.view) }))
        openGroups.keepTabs(Set(project.tabs.map(\.id)))
        for view in order.map(\.view) where view.superview !== self { addSubview(view) }
        self.order = order
        needsLayout = true
        // The sidebar sizes this view to its content: opening a group of copies changes no store, so
        // nothing else would make it measure again.
        enclosingScrollView?.superview?.needsLayout = true
        if let handed = project.app?.takeRowClick(in: project) {
            clickRow(handed, project: project)
        }
    }

    /// The row of the main checkout: its branch, or in a folder of several repositories the folder's name,
    /// how many projects it holds and every project's changes.
    private static func mainContent(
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

    private func renderWorkspaces(
        _ project: ProjectStore,
        hasRepositories: Bool,
        activeTab: TabModel?,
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
        let context = RowContext(project: project, activeTab: activeTab, renamingPath: Self.renamingPath(of: project))
        // One an agent in the main checkout made is listed here too, as one made with New workspace:
        // nothing stands under YOUR BRANCH.
        for workspace in project.topLevelWorkspaces {
            appendWorkspace(workspace, depth: 0, context: context, into: &order, shown: &shownTabRows)
            appendChildren(of: workspace, depth: 1, context: context, into: &order, shown: &shownTabRows)
        }
        for (path, row) in elsewhereRows where !shownElsewhere.contains(path) {
            row.removeFromSuperview()
            elsewhereRows[path] = nil
        }
        appendPending(project, into: &order)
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
        appendExternal(project: project, activeTab: activeTab, into: &order)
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
        let listed = Set(project.workspaces.map { LinkNames.pathKey($0.path) })
        for pending in named {
            guard pending.parent.map({ !listed.contains(LinkNames.pathKey($0)) }) ?? true else { continue }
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
            let row = renameRow?.1 ?? makeRenameRow(workspace, status: status.dotStyle)
            row.depthIndent = indent
            order.append(Slot(row, row.height(forWidth: bounds.width), 0))
            rows[workspace.path]?.isHidden = true
            return
        }
        let row = rows[workspace.path] ?? makeRow(workspace)
        row.isHidden = false
        var content = rowContent(workspace, status: status, project: project, activeTab: context.activeTab)
        content.depth = depth
        let isMissing = workspace.availability == .missing
        row.show(
            isMissing
                ? missingContent(content)
                : linkedContent(content, of: workspace, project: project)
        )
        row.showUnseen(isMissing ? nil : project.unseenEvent(ofRow: workspace))
        row.showLinks(isMissing ? missingLinks(for: workspace, project: project) : [])
        order.append(Slot(row, row.height(forWidth: bounds.width), 0))
        let under = order.count
        if !isMissing, let actions = unlinkedActions(for: workspace, project: project) {
            order.append(actions)
        }
        appendAgentCopies(of: workspace, madeBy: nil, project: project, into: &order)
        appendTabRows(of: workspace, project: project, into: &order, shown: &shown)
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
        let children = project.app?.childRows(of: workspace, in: project) ?? []
        for child in children {
            if child.isElsewhere {
                order.append(elsewhereRow(child, depth: depth))
                shownElsewhere.insert(child.workspace.path)
                continue
            }
            appendWorkspace(child.workspace, depth: depth, context: context, into: &order, shown: &shown)
            appendChildren(of: child.workspace, depth: depth + 1, context: context, into: &order, shown: &shown)
        }
        let key = LinkNames.pathKey(workspace.path)
        let pending = project.creatingWorkspaces.filter {
            !$0.name.isEmpty && $0.parent.map(LinkNames.pathKey) == key
        }
        for made in pending {
            order.append(pendingRow(made, depth: depth))
        }
    }

    /// A child that lives only in another repository of a linked parent: dimmed, its project's tag in
    /// place of the counts, `claude in frontend · working`; a click switches to that project and
    /// clicks its row there.
    private func elsewhereRow(_ child: ChildRow, depth: Int) -> Slot {
        let store = child.project
        let workspace = child.workspace
        let row = elsewhereRows[workspace.path] ?? makeElsewhereRow(workspace, in: store)
        let repository = LinkNames.repository(store.project.root)
        let status = store.status(of: workspace)
        var content = WorkspaceRowContent(
            name: workspace.name,
            note: LinkNames.secondaryNote(store.noteNamingAgent(for: workspace), primary: repository),
            status: store.tab(for: workspace) == nil ? .idle : status.dotStyle,
            noteColor: status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted,
            isCurrent: false,
            diff: nil,
            hint: nil
        )
        content.depth = depth
        content.elsewhere = repository
        row.show(content)
        return Slot(row, Metrics.workspaceRowHeight, 0)
    }

    private func makeElsewhereRow(_ workspace: WorkspaceModel, in store: ProjectStore) -> WorkspaceRowView {
        let row = WorkspaceRowView()
        let path = workspace.path
        row.onOpen = { [weak store] in
            guard let store, let workspace = Self.workspace(at: path, in: store) else { return }
            store.app?.handRowClick(workspace, to: store)
        }
        elsewhereRows[path] = row
        addSubview(row)
        return row
    }

    /// Lists the tabs of a workspace with several under its row, each with the copies its claude asked for.
    ///
    /// A pane moved out to a tab of its own: the tabs are listed under the row, as under main, and
    /// the row stays the one that is lit.
    ///
    /// A missing workspace's tabs are folded into its block: their status no longer means anything
    /// there.
    private func appendTabRows(
        of workspace: WorkspaceModel,
        project: ProjectStore,
        into order: inout [Slot],
        shown: inout Set<UUID>
    ) {
        guard project.listsTabRows(at: workspace.path) else { return }
        for tab in project.tabs(for: workspace) {
            order.append(tabRow(tab, isCurrent: false))
            shown.insert(tab.id)
            appendAgentCopies(of: workspace, madeBy: tab, project: project, into: &order)
        }
    }

    /// What a workspace row shows: name, note, status and its diff against the branch it merges into.
    private func rowContent(
        _ workspace: WorkspaceModel,
        status: AgentStatus,
        project: ProjectStore,
        activeTab: TabModel?
    ) -> WorkspaceRowContent {
        let tab = project.tab(for: workspace)
        let isCurrent = tab != nil && activeTab === tab
        var content = WorkspaceRowContent(
            name: workspace.name,
            note: project.rowNote(for: workspace),
            status: tab == nil ? .idle : status.dotStyle,
            noteColor: status == .needsYou
                ? Theme.Color.statusWaiting : (isCurrent ? Theme.Color.textBody : Theme.Color.textMuted),
            isCurrent: isCurrent,
            diff: workspace.isMerged ? (0, 0) : (workspace.additions, workspace.deletions),
            // No tooltip on a workspace row.
            hint: nil
        )
        content.context = project.contextMeter(for: workspace)
        // A workspace of several repositories: its projects after the note, every project's lines.
        if let group = project.groupRow(of: workspace) {
            content.projects = group.projects
            if !workspace.isMerged { content.diff = (group.additions, group.deletions) }
        }
        if project.isPreparing(workspace) {
            // creating… and setting up: a grey ring and no counts yet.
            content.status = .idle
            content.diff = nil
        }
        content.runningSetup = project.runningSetup(at: workspace.path)
        // A merge or rebase stopped halfway waits for the user, whatever its agent does: `merging · 2 conflicts`.
        if workspace.stoppedOperation != nil {
            content.status = .waiting
            content.noteColor = Theme.Color.statusWaiting
        }
        switch project.setupStatus(at: workspace.path) {
        case .failed:
            content.note = "setup failed"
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

    /// The row of a tab under its copy's row, named after what it runs unless renamed.
    private func tabRow(_ tab: TabModel, isCurrent: Bool) -> Slot {
        let row = tabRows[tab.id] ?? makeTabRow(tab)
        let kindName = tab.primaryKind == .claude ? "claude" : "shell"
        row.show(
            tab: tab,
            title: tab.customTitle ?? kindName,
            isCurrent: isCurrent,
            context: project?.contextMeter(of: tab),
            unseen: project?.unseenEvent(of: tab)
        )
        return Slot(row, Metrics.subRowHeight, 0)
    }

    private func makeTabRow(_ tab: TabModel) -> TabRowView {
        let row = TabRowView()
        row.onOpen = { [weak project, weak tab] in
            guard let project, let tab else { return }
            project.activate(tab)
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

    private func makeRow(_ workspace: WorkspaceModel) -> WorkspaceRowView {
        let row = WorkspaceRowView()
        let path = workspace.path
        row.onOpen = { [weak self] in
            guard let self, let project = self.project, let workspace = Self.workspace(at: path, in: project) else {
                return
            }
            self.openRow(workspace, project: project)
        }
        row.onLink = { [weak self] in
            guard let self, let project = self.project, let workspace = Self.workspace(at: path, in: project) else {
                return
            }
            self.openLinkedProject(of: workspace, project: project)
        }
        row.onReview = { [weak self] in
            guard let self, let project = self.project, let workspace = Self.workspace(at: path, in: project) else {
                return
            }
            self.hooks.review?(project, workspace)
        }
        row.onMenu = { [weak self] point in
            guard let self, let workspace = Self.workspace(at: path, in: self.project) else { return }
            self.showMenu(for: workspace, at: point)
        }
        row.onStopSetup = { [weak self] in
            guard let project = self?.project else { return }
            Task { await project.stopSetup(at: path) }
        }
        rows[path] = row
        addSubview(row)
        return row
    }

    private func makeRenameRow(_ workspace: WorkspaceModel, status: DotStyle) -> WorkspaceRenameRow {
        let row = WorkspaceRenameRow(name: workspace.name, status: status)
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
        let card = WorkspaceErrorCard(error, projectName: project.project.name)
        card.onAction = { [weak self, weak project] action in
            guard let self, let project else { return }
            switch action {
            case .useSuggested:
                Task { await project.retryWorkspaceWithSuggestedName() }
            case .showFolder:
                NSWorkspace.shared.activateFileViewerSelecting([project.workspacesFolderToReveal()])
            case .tryAgain:
                self.onNewWorkspaceWithOptions?(error.request)
            case .createHereOnly:
                Task { await project.retryWorkspaceWithoutAlsoIn() }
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
    /// worktree; then the projects of the link are read first, the others hold none of it.
    private func deleteLeftBehind(of error: WorkspaceCreationError, from project: ProjectStore) {
        let worktrees = error.leftBehind
        let candidates = [project] + (project.app?.projects.filter { $0 !== project } ?? [])
        if openDelete(of: worktrees, in: candidates, from: project) { return }
        let memberRoots = Set(error.request.alsoIn.map { LinkNames.pathKey($0.projectRoot) })
        let members =
            [project]
            + candidates.dropFirst().filter { memberRoots.contains(LinkNames.pathKey($0.project.root)) }
        Task { [weak self, weak project] in
            for store in members { await store.refreshGit() }
            // Re-check after await: the card may have been dismissed or the project closed meanwhile.
            guard let self, let project, project.workspaceError?.leftBehind == worktrees else { return }
            _ = self.openDelete(of: worktrees, in: members, from: project)
        }
    }

    /// Opens Delete of the first of `worktrees` some project lists; false when none lists any.
    private func openDelete(of worktrees: [URL], in candidates: [ProjectStore], from project: ProjectStore) -> Bool {
        for path in worktrees {
            let key = LinkNames.pathKey(path)
            for owner in candidates {
                guard let model = owner.workspaces.first(where: { LinkNames.pathKey($0.path) == key }) else {
                    continue
                }
                project.dismissWorkspaceError()
                if owner !== project { project.app?.select(owner) }
                hooks.deleteWorkspace?(owner, model)
                return true
            }
        }
        return false
    }

    // MARK: - Layout

    /// Takes the clip view's width: narrower while a legacy scroller shows.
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
        if let card = view as? WorkspaceErrorCard { return card.height(forWidth: bounds.width) }
        if let actions = view as? RowActionsView { return actions.height(forWidth: bounds.width) }
        if let row = view as? WorkspaceRowView { return row.height(forWidth: bounds.width) }
        if let rename = view as? WorkspaceRenameRow { return rename.height(forWidth: bounds.width) }
        return planned
    }

    /// Height of the content, for scrolling.
    var contentHeight: CGFloat {
        order.reduce(0) { $0 + measuredHeight(of: $1.view, planned: $1.height) + $1.margin }
    }

    // MARK: - Menus

    /// "+ New workspace" and its Claude and Shell: a workspace from the main branch, or in a folder of several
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
        var claude = MenuItem("Claude", glyph: "✻", key: "⌘N") { create?(.claude) }
        claude.iconColor = Theme.Color.accent
        var shell = MenuItem("Shell", glyph: "❯") { create?(.shell) }
        shell.iconColor = Theme.Color.textMuted
        let options = MenuItem("With options…", key: "⇧⌘N") {
            openOptions?()
        }
        let hooks = self.hooks
        let settings = MenuItem("Workspace settings…", icon: .gear) { [weak project] in
            guard let project else { return }
            hooks.openWorkspaceSettings?(project)
        }
        let menu = PopupMenu(
            [.item(claude), .item(shell), .item(options), .divider, .item(settings)],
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
        hooks.review?(project, project.main)
    }

    private func showMainMenu(at point: NSPoint) {
        guard let window, let project else { return }
        var items: [MenuEntry] = [
            .item(
                MenuItem("Open tab", icon: .terminal) { [weak project] in
                    project?.openMain()
                }
            )
        ]
        if project.repository.isMultiRepo, !project.repository.isGit {
            items.append(
                .item(
                    MenuItem("Review", icon: .review) { [weak self, weak project] in
                        guard let project else { return }
                        self?.reviewMain(of: project)
                    }
                )
            )
        }
        if project.repository.isGit {
            let hooks = self.hooks
            let review = MenuItem("Review", icon: .review) { [weak project] in
                guard let project else { return }
                hooks.review?(project, project.main)
            }
            items.append(.item(review))
            items.append(
                .item(
                    MenuItem("Commit…", icon: .commit, key: "⌘K") { [weak self, weak project] in
                        guard let self, let project else { return }
                        self.hooks.commit?(
                            project,
                            CommitRequest(copy: project.main, allFiles: false, message: nil) { _ in }
                        )
                    }
                )
            )
        }
        items += revealItems(for: project.main.path)
        let menu = PopupMenu(items, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    /// Opens the context menu of the row for `folderName`, as a right click on it would; for the harness.
    package func showMenu(forWorkspace folderName: String) {
        guard let workspace = project?.workspaces.first(where: { $0.folderName == folderName }),
            let row = rows[workspace.path]
        else { return }
        showMenu(for: workspace, at: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil))
    }

    /// Disables a Merge, Push or PR row and says why: briefly on the right, in full in the hint.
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
    private static func fullSetupItems(for path: URL, in project: ProjectStore) -> [MenuEntry] {
        guard project.workspaceSettings().fullSetup != nil, !project.runsFullSetup(at: path) else { return [] }
        var item = MenuItem("Run full setup", icon: .update) { [weak project] in
            guard let project else { return }
            Task { await project.runFullSetup(in: path) }
        }
        if let block = project.fullSetupBlock(at: path) {
            item.isEnabled = false
            item.note = block.reason
        }
        return [.item(item)]
    }

    private func showMenu(for workspace: WorkspaceModel, at point: NSPoint) {
        guard let window, let project else { return }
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
        let fullSetup = group == nil ? Self.fullSetupItems(for: path, in: project) : []
        // Merge and PR take the projects with commits; before any, every project of the workspace.
        let projectCount = group.map {
            $0.withCommits > 0 ? $0.withCommits : $0.projects.shown.count + $0.projects.more
        }
        let isSeveral = (projectCount ?? 1) > 1
        let mergeTitle = isSeveral ? "Merge \(projectCount ?? 0) projects…" : "Merge into \(mergeInto)…"
        let pullRequestTitle = isSeveral ? "Push and create \(projectCount ?? 0) PRs…" : "Push and create PR…"
        let addProject: [MenuEntry] = group == nil ? [] : [.divider, .item(addProjectItem(to: workspace, in: project))]
        let entries: [MenuEntry] =
            stopSetup + [
                .item(
                    MenuItem("Open tab", icon: .terminal) { [weak project, weak workspace] in
                        guard let workspace else { return }
                        project?.open(workspace)
                    }
                ),
                .item(
                    MenuItem("Review", icon: .review) { [weak project, weak workspace] in
                        guard let project, let workspace else { return }
                        hooks.review?(project, workspace)
                    }
                ),
            ] + fullSetup + [
                .item(
                    Self.finishItem(
                        MenuItem(mergeTitle, icon: .merge) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.merge?(project, workspace)
                        },
                        block: workspace.mergeBlock
                    )
                ),
                .item(
                    Self.finishItem(
                        MenuItem("Push branch", icon: .push) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.pushWorkspace?(project, workspace)
                        },
                        block: workspace.pushBlock
                    )
                ),
                .item(
                    Self.finishItem(
                        MenuItem(pullRequestTitle, icon: .pullRequest) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.pullRequest?(project, workspace)
                        },
                        block: workspace.pushBlock
                    )
                ),
            ] + addProject + [
                .item(
                    MenuItem(
                        "Rename…",
                        icon: .pencil,
                        hint: "Renames it in the list and its tab; the branch and folder stay"
                    ) { [weak project, weak workspace] in
                        guard let workspace else { return }
                        project?.beginRename(.workspace(workspace.path))
                    }
                )
            ] + revealItems(for: workspace.path) + [
                .divider,
                .item(
                    {
                        var item = MenuItem("Delete workspace…", icon: .trash) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.deleteWorkspace?(project, workspace)
                        }
                        item.isDestructive = true
                        return item
                    }()
                ),
            ]
        // Room for a reason on the right of "Push and create PR…" or "Run full setup".
        let fullSetupBlocked = !fullSetup.isEmpty && project.fullSetupBlock(at: path) != nil
        let blocked = workspace.mergeBlock != nil || workspace.pushBlock != nil || fullSetupBlocked
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth + (blocked ? 110 : 0))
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
