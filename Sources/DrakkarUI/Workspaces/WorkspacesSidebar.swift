import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Workspaces sidebar, from `Main.dc.html` (section labels, New workspace) and
/// `NoGit.dc.html` (the Initialize git block).
enum WorkspacesSidebarMetrics {
    /// Section labels and the "No workspaces yet" line: 28 tall, `padding: 0 10px`.
    static let labelHeight: CGFloat = 28
    static let labelPadding: CGFloat = 10
    /// WORKSPACES sits 12 points under the rows above (`margin-top: 12px`).
    static let sectionGap: CGFloat = 12
    /// The error card and "+ New workspace" sit just under the rows.
    static let cardGap: CGFloat = 2
    static let newWorkspaceGap: CGFloat = 4
    /// The workspace count at the right of WORKSPACES.
    static let countWidth: CGFloat = 30
    static let countRight: CGFloat = 40
    /// Initialize git block: `margin-top: 12px; padding: 12px 10px`, gap 10, button 28.
    static let noGitHeight: CGFloat = 92
    static let noGitPadding: CGFloat = 12
    static let noGitGap: CGFloat = 10
    static let buttonHeight: CGFloat = 28
}

/// The sidebar of the Workspaces mode: YOUR BRANCH (or YOUR FOLDER) with its tabs, WORKSPACES,
/// "+ New workspace", EXTERNAL, or the Initialize git note in a plain folder.
///
/// Agents' copies are listed under the copy they came from (`WorkspacesSidebar+Worktrees.swift`).
package final class WorkspacesSidebar: FlippedView, ClipWidthDocument {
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
    /// Rows of agents' copies, missing folders and external worktrees, by path.
    let worktreeRows = WorktreeRowCache()
    /// The copies whose `⑂ agent worktrees` row is open, by path; all start closed.
    var openGroups: Set<URL> = []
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
        newWorkspace = SplitChromeButton(
            "New workspace",
            onMain: { Task { @MainActor [weak project] in await project?.newWorkspace(agent: .claude) } },
            onMore: { showMenu?($0) }
        )
        super.init(frame: .zero)
        newWorkspace.more.toolTip = "Shell or options"
        openOptions = { [weak self] in self?.onNewWorkspaceWithOptions?(nil) }
        showMenu = { [weak self] button in self?.showNewWorkspaceMenu(from: button, openOptions: openOptions) }
        mainRow.onOpen = { [weak self, weak project] in
            guard let self, let project else { return }
            self.clickRow(project.main, project: project)
        }
        mainRow.onReview = { [weak self, weak project] in
            guard let self, let project else { return }
            self.hooks.review?(project, project.main)
        }
        mainRow.onMenu = { [weak self] point in self?.showMainMenu(at: point) }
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

    func render() {
        guard let project else { return }
        let isGit = project.repository.isGit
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

        ownTitle.text = isGit ? "YOUR BRANCH" : "YOUR FOLDER"
        newWorkspace.main.toolTip = "Claude in a new workspace from \(project.mainName) (⌘N)"
        order.append(Slot(ownTitle, WorkspacesSidebarMetrics.labelHeight, 0))
        let mainStatus = project.mainStatus
        mainRow.show(
            WorkspaceRowContent(
                name: project.mainName,
                note: project.mainNote,
                status: project.mainTabs.isEmpty ? .idle : mainStatus.dotStyle,
                noteColor: mainStatus == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted,
                isCurrent: false,
                diff: isGit && (project.main.additions != 0 || project.main.deletions != 0)
                    ? (project.main.additions, project.main.deletions) : nil,
                hint: project.mainTabs.isEmpty ? "No tab open · click to open" : "Switch to the last tab here",
                context: project.mainContextMeter
            )
        )
        order.append(Slot(mainRow, mainRow.height, 0))

        var shownTabRows = Set<UUID>()
        let mainTabs = project.mainTabs
        if mainTabs.count > 1 {
            for tab in mainTabs {
                order.append(tabRow(tab, isCurrent: activeTab === tab))
                shownTabRows.insert(tab.id)
            }
        }
        if isGit {
            appendAgentCopies(of: project.main, project: project, into: &order)
            appendMainChildren(project, activeTab: activeTab, into: &order, shown: &shownTabRows)
        }

        noGit.isHidden = isGit || project.repository == .unknown
        if !noGit.isHidden {
            order.append(Slot(noGit, WorkspacesSidebarMetrics.noGitHeight, WorkspacesSidebarMetrics.sectionGap))
        }

        renderWorkspaces(project, isGit: isGit, activeTab: activeTab, into: &order, tabRows: &shownTabRows)
        for (id, row) in tabRows where !shownTabRows.contains(id) {
            row.removeFromSuperview()
            tabRows[id] = nil
        }
        worktreeRows.prune(keeping: Set(order.map { ObjectIdentifier($0.view) }))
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

    private func renderWorkspaces(
        _ project: ProjectStore,
        isGit: Bool,
        activeTab: TabModel?,
        into order: inout [Slot],
        tabRows shownTabRows: inout Set<UUID>
    ) {
        let views: [NSView] = [
            workspacesTitle, workspacesCount, noWorkspaces, newWorkspace, externalHeader,
        ]
        views.forEach { $0.isHidden = !isGit }
        guard isGit else {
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
        for workspace in project.topLevelWorkspaces where !Self.isUnderMain(workspace, project: project) {
            appendWorkspace(workspace, depth: 0, context: context, into: &order, shown: &shownTabRows)
            appendChildren(of: workspace, depth: 1, context: context, into: &order, shown: &shownTabRows)
        }
        for (path, row) in elsewhereRows where !shownElsewhere.contains(path) {
            row.removeFromSuperview()
            elsewhereRows[path] = nil
        }
        appendPending(project, into: &order)
        // The rows this section shows, those of other projects' children and of the ones being made
        // included (`Main.dc.html`, "Proposal — agent workspaces", blocks 2 and 3).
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
    /// those made under a listed workspace stand under it, those an agent in the main checkout asked
    /// for under main.
    private func appendPending(_ project: ProjectStore, into order: inout [Slot]) {
        let named = Self.namedPending(of: project)
        let alive = Set(named.map(\.id))
        for (id, row) in creatingRows where !alive.contains(id) {
            row.removeFromSuperview()
            creatingRows[id] = nil
        }
        let listed = Set(project.workspaces.map { LinkNames.pathKey($0.path) })
        for pending in named where !Self.isUnderMain(pending) {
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

    /// True for a workspace being made that an agent in the main checkout asked for: it stands where
    /// it will live, under YOUR BRANCH.
    private static func isUnderMain(_ pending: PendingWorkspace) -> Bool {
        pending.createdBy == .agent && pending.parent == nil
    }

    /// The "creating…" row of a workspace being made: one an agent asked for has a grey ring and
    /// "by claude" (`Main.dc.html`, "Proposal — agent workspaces", block 2).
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
        content.byAgent = pending.createdBy == .agent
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

    /// True for a workspace an agent in the main checkout asked for.
    ///
    /// It stands under YOUR BRANCH, not in WORKSPACES (`Main.dc.html`, block 3, the new pair); the other
    /// half of a pair stays a plain row in its own project.
    private static func isUnderMain(_ workspace: WorkspaceModel, project: ProjectStore) -> Bool {
        guard workspace.createdBy == .agent, workspace.markerParent == nil else { return false }
        guard let app = project.app, app.link(of: workspace) != nil else { return true }
        return app.isLinkPrimary(workspace)
    }

    /// The workspaces shown under YOUR BRANCH.
    private static func mainChildren(of project: ProjectStore) -> [WorkspaceModel] {
        project.topLevelWorkspaces.filter { isUnderMain($0, project: project) }
    }

    /// The children of the main checkout, under its row.
    private func appendMainChildren(
        _ project: ProjectStore,
        activeTab: TabModel?,
        into order: inout [Slot],
        shown: inout Set<UUID>
    ) {
        let context = RowContext(project: project, activeTab: activeTab, renamingPath: Self.renamingPath(of: project))
        for workspace in Self.mainChildren(of: project) {
            appendWorkspace(workspace, depth: 1, context: context, into: &order, shown: &shown)
            appendChildren(of: workspace, depth: 2, context: context, into: &order, shown: &shown)
        }
        for pending in Self.namedPending(of: project) where Self.isUnderMain(pending) {
            order.append(pendingRow(pending, depth: 1))
        }
    }

    /// The row of a listed workspace with what stands under it: its actions, tabs and agents' copies.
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
                : withPorts(linkedContent(content, of: workspace, project: project), of: workspace)
        )
        order.append(Slot(row, row.height, 0))
        let under = order.count
        if isMissing {
            order.append(missingActions(for: workspace, project: project))
        } else if let actions = unlinkedActions(for: workspace, project: project) {
            order.append(actions)
        }
        appendTabRows(of: workspace, project: project, into: &order, shown: &shown)
        appendAgentCopies(of: workspace, project: project, into: &order)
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
        let lives = "Lives in \(repository) · click to open it there"
        var content = WorkspaceRowContent(
            name: workspace.name,
            note: LinkNames.secondaryNote(store.note(for: workspace), primary: repository),
            status: store.tab(for: workspace) == nil ? .idle : status.dotStyle,
            noteColor: status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted,
            isCurrent: false,
            diff: nil,
            hint: Self.childHint(workspace, project: store).map { $0 + "\n" + lives } ?? lives
        )
        content.depth = depth
        content.byAgent = workspace.createdBy == .agent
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

    /// The hint of a child workspace: its task, branch and parent, and who made it
    /// (`Fix the token refresh race…` / `fix/token-refresh · from login-redirect` / `Created by claude in ws-3`).
    static func childHint(_ workspace: WorkspaceModel, project: ProjectStore) -> String? {
        guard workspace.task != nil || workspace.createdBy == .agent else { return nil }
        let parent = project.parentWorkspace(of: workspace)
        let parentName = parent?.name ?? workspace.parentBranch.map(BranchName.withoutType) ?? project.mainName
        var lines: [String] = []
        if let task = workspace.task?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty {
            lines.append(task)
        }
        lines.append("\(workspace.branch ?? workspace.folderName) · from \(parentName)")
        if let creator = project.creatorName(of: workspace) {
            lines.append("Created by claude in \(creator)")
        }
        return lines.joined(separator: "\n")
    }

    /// A pane moved out to a tab of its own: the tabs are listed under the row, as under main, and
    /// the row stays the one that is lit (`PaneToTab.dc.html`, picture 2).
    ///
    /// Under a missing workspace even one tab is listed: its agent keeps running there (`Main.dc.html`,
    /// "Proposal — worktrees").
    private func appendTabRows(
        of workspace: WorkspaceModel,
        project: ProjectStore,
        into order: inout [Slot],
        shown: inout Set<UUID>
    ) {
        let own = project.tabs(for: workspace)
        guard own.count > 1 || (workspace.availability == .missing && !own.isEmpty) else { return }
        for tab in own {
            order.append(tabRow(tab, isCurrent: false))
            shown.insert(tab.id)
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
            note: project.note(for: workspace),
            status: tab == nil ? .idle : status.dotStyle,
            noteColor: status == .needsYou
                ? Theme.Color.statusWaiting : (isCurrent ? Theme.Color.textBody : Theme.Color.textMuted),
            isCurrent: isCurrent,
            diff: workspace.isMerged ? (0, 0) : (workspace.additions, workspace.deletions),
            hint: workspace.isMerged
                ? "Merged into \(project.mergeTarget(of: workspace).name). "
                    + "Delete it from Review or its menu when you are done."
                : (tab?.isOpen == true ? nil : "No tab open · click to open it again")
        )
        content.byAgent = workspace.createdBy == .agent
        content.context = project.contextMeter(for: workspace)
        if let child = Self.childHint(workspace, project: project) {
            content.hint = [child, content.hint].compactMap(\.self).joined(separator: "\n")
        }
        if project.isPreparing(workspace) {
            // creating… and setting up: a grey ring and no counts yet (`Main.dc.html`, agent workspaces, block 2).
            content.status = .idle
            content.diff = nil
        }
        if case .failed = project.setupStatus(at: workspace.path) {
            content.note = "setup failed"
            content.noteColor = Theme.Color.statusError
        }
        return content
    }

    /// Adds the workspace's block of ports, `ports 41010–41019`, as the last line of the row's hint.
    private func withPorts(_ content: WorkspaceRowContent, of workspace: WorkspaceModel) -> WorkspaceRowContent {
        guard let ports = workspace.ports else { return content }
        var content = content
        content.hint = [content.hint, "ports \(ports.label)"].compactMap(\.self).joined(separator: "\n")
        return content
    }

    // MARK: - Row factories

    /// The row of a tab under its copy's row, named after what it runs unless renamed.
    private func tabRow(_ tab: TabModel, isCurrent: Bool) -> Slot {
        let row = tabRows[tab.id] ?? makeTabRow(tab)
        let kindName = tab.primaryKind == .claude ? "claude" : "shell"
        row.show(tab: tab, title: tab.customTitle ?? kindName, isCurrent: isCurrent)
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
        if let rename = view as? WorkspaceRenameRow { return rename.height(forWidth: bounds.width) }
        return planned
    }

    /// Height of the content, for scrolling.
    var contentHeight: CGFloat {
        order.reduce(0) { $0 + measuredHeight(of: $1.view, planned: $1.height) + $1.margin }
    }

    // MARK: - Menus

    private func showNewWorkspaceMenu(from button: ChromeButton, openOptions: (() -> Void)?) {
        guard let window, let project else { return }
        var claude = MenuItem(
            "Claude",
            glyph: "✻",
            key: "⌘N",
            hint: "claude in a new worktree from \(project.mainName)"
        ) {
            Task { @MainActor [weak project] in await project?.newWorkspace(agent: .claude) }
        }
        claude.iconColor = Theme.Color.accent
        var shell = MenuItem("Shell", glyph: "❯", hint: "A shell in a new worktree from \(project.mainName)") {
            Task { @MainActor [weak project] in await project?.newWorkspace(agent: .shell) }
        }
        shell.iconColor = Theme.Color.textMuted
        let options = MenuItem("With options…", key: "⇧⌘N", hint: "Pick the agent, the base branch and a name") {
            openOptions?()
        }
        let hooks = self.hooks
        let settings = MenuItem(
            "Workspace settings…",
            icon: .gear,
            hint: "Setup, teardown and the files copied into new workspaces"
        ) { [weak project] in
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

    private func showMainMenu(at point: NSPoint) {
        guard let window, let project else { return }
        var items: [MenuEntry] = [
            .item(
                MenuItem("Open tab", icon: .terminal, hint: "Switch to the last tab in your branch") { [weak project] in
                    project?.openMain()
                }
            )
        ]
        if project.repository.isGit {
            let hooks = self.hooks
            let hint = "Uncommitted changes of your branch"
            let review = MenuItem("Review", icon: .review, hint: hint) { [weak project] in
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

    /// Disables a Merge, Push or PR row and says why on the right and in its tooltip.
    private static func finishItem(_ item: MenuItem, block: FinishBlock?) -> MenuItem {
        guard let block else { return item }
        var item = item
        item.isEnabled = false
        item.note = block.reason
        item.hint = block.reason
        return item
    }

    private func showMenu(for workspace: WorkspaceModel, at point: NSPoint) {
        guard let window, let project else { return }
        let branch = workspace.branch ?? workspace.folderName
        let hooks = self.hooks
        let openHint = "Switch to the ✻ \(workspace.name) tab"
        let mergeTarget = project.mergeTarget(of: workspace)
        let reviewHint = "Changes of \(workspace.name) against \(mergeTarget.name)"
        let pushHint = "git push -u origin \(branch)"
        let mergeInto = mergeTarget.name
        let entries: [MenuEntry] =
            [
                .item(
                    MenuItem("Open tab", icon: .terminal, hint: openHint) { [weak project, weak workspace] in
                        guard let workspace else { return }
                        project?.open(workspace)
                    }
                ),
                .item(
                    MenuItem("Review", icon: .review, hint: reviewHint) { [weak project, weak workspace] in
                        guard let project, let workspace else { return }
                        hooks.review?(project, workspace)
                    }
                ),
                .item(
                    Self.finishItem(
                        MenuItem("Merge into \(mergeInto)…", icon: .merge) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.merge?(project, workspace)
                        },
                        block: workspace.mergeBlock
                    )
                ),
                .item(
                    Self.finishItem(
                        MenuItem("Push branch", icon: .push, hint: pushHint) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.pushWorkspace?(project, workspace)
                        },
                        block: workspace.pushBlock
                    )
                ),
                .item(
                    Self.finishItem(
                        MenuItem(
                            "Push and create PR…",
                            icon: .pullRequest,
                            hint: "Push \(branch) and open a pull request on GitHub"
                        ) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.pullRequest?(project, workspace)
                        },
                        block: workspace.pushBlock
                    )
                ),
                .item(
                    MenuItem(
                        "Rename…",
                        icon: .pencil,
                        hint: "Renames it in the list and its tab; the branch and folder stay"
                    ) { [weak project, weak workspace] in
                        guard let workspace else { return }
                        project?.beginRename(.workspace(workspace.path))
                    }
                ),
            ] + revealItems(for: workspace.path) + [
                .divider,
                .item(
                    {
                        var item = MenuItem(
                            "Delete workspace…",
                            icon: .trash,
                            hint: "Remove the worktree, its branch and the agent tab"
                        ) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.deleteWorkspace?(project, workspace)
                        }
                        item.isDestructive = true
                        return item
                    }()
                ),
            ]
        // Room for a reason on the right of "Push and create PR…".
        let blocked = workspace.mergeBlock != nil || workspace.pushBlock != nil
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth + (blocked ? 110 : 0))
        menu.show(in: window, anchor: nil, placement: .at(point))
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
            let style = DesignTokens.Text.labelCaps
            label.attributedStringValue = NSAttributedString(
                string: text,
                attributes: [
                    .font: style.nsFont,
                    .foregroundColor: Theme.Color.textMuted.nsColor,
                    .kern: style.size * style.tracking,
                ]
            )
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
        button.toolTip = "Runs git init in the folder. Nothing is added or committed: your files stay as they are."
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
