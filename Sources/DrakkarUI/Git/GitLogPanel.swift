import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Git log panel ⌘9: branches, the log with its graph and filters, and the selected commit.
final class GitLogPanel: FlippedView {
    private let store: GitLogStore
    private weak var feature: GitFeature?
    private let tree = BranchTree()
    private let state: GitLogPanelState
    private let treeScroll = ChromeScrollView()
    private let bar: GitLogFilterBar
    private let table = GitLogTable()
    private let tableScroll = ChromeScrollView()
    private let noMatch = FlippedView()
    private let noMatchText = TextLabel(
        "No commits match these filters",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let clearFilters = ChromeButton("Clear filters", style: .link)
    private let details = CommitDetails()
    private let empty: EmptyStateView
    /// Commit… of the empty state, before the first commit.
    private let commitLink = ChromeButton("Commit…", style: .link)
    private var popover: FilterPopover?
    private var loop: ObservationLoop?
    private var sizeLoop: ObservationLoop?
    /// The store's ``GitLogStore/revealCount`` last scrolled to.
    private var shownReveal = 0
    /// The bar of a merge or rebase stopped in the main checkout, under the panel's header.
    private let operationBar = OperationBar()
    /// The log column's own background under the filters and the rows; the whole panel's while it is empty.
    private let logBackground = Surface(background: Theme.Color.surfaceChrome)
    private var windowProject: ProjectStore? { store.store(of: nil) }
    private let treeHandle = DividerHandle(.horizontal)
    private let detailsHandle = DividerHandle(.horizontal)
    /// Width of the dragged column, or height of the commit's files, when the current drag began.
    private var dragStart: CGFloat = 0
    private var columns: GitLogColumns
    /// The edge right of the branches column.
    private let treeEdge = Surface()

    init(store: GitLogStore, feature: GitFeature) {
        self.store = store
        self.feature = feature
        state = GitLogPanelState(store: store)
        bar = GitLogFilterBar(store: store, menu: state.filterMenu)
        let app = store.project?.windowApp
        columns = GitLogColumns(
            wantedTree: app?.panelsApp.gitTreeWidth,
            wantedDetails: app?.panelsApp.gitDetailsWidth,
            treeHidden: app?.panelsApp.gitTreeHidden ?? false
        )
        commitLink.textFont = Typography.row
        empty = EmptyStateView(
            title: "No commits yet",
            message: "The log starts with your first commit.",
            actions: [commitLink]
        )
        super.init(frame: .zero)
        commitLink.onPress = { [weak self] in self?.commitFirst() }
        setUp()
        details.filesShare = app?.panelsApp.gitCommitFilesShare
        showTreeToggle()
        loop = ObservationLoop { [weak self] in self?.render() }
        // Apart from `render`: the sizes change alone, when a drag in any window ends.
        sizeLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            columns.wantedTree = self.store.project?.windowApp?.panelsApp.gitTreeWidth
            columns.wantedDetails = self.store.project?.windowApp?.panelsApp.gitDetailsWidth
            details.filesShare = self.store.project?.windowApp?.panelsApp.gitCommitFilesShare
            // Hidden or shown in another window: this one follows, sliding too, out of this loop's tracking.
            let hidden = self.store.project?.windowApp?.panelsApp.gitTreeHidden ?? false
            if hidden != columns.isTreeHidden { Task { [weak self] in self?.hideTree(hidden) } }
            needsLayout = true
        }
        Task { await store.reload() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setUp() {
        for scroll in [treeScroll, tableScroll] {
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
        }
        tableScroll.hasHorizontalScroller = true
        tableScroll.scrollerRoom = .sideways
        treeScroll.documentView = tree
        tableScroll.documentView = table
        tree.delegate = self
        table.onSelect = { [weak self] commit in self?.store.select(commit) }
        table.onOpen = { [weak self] commit in self?.openInReview(commit) }
        table.onMenu = { [weak self] commit, point in self?.showMenu(of: commit, at: point) }
        setUpFiles()
        bar.delegate = self
        clearFilters.textFont = DesignTokens.Text.small.nsFont
        clearFilters.onPress = { [weak self] in self?.store.clearFilters() }
        noMatch.addSubview(noMatchText)
        noMatch.addSubview(clearFilters)
        [treeScroll, bar, tableScroll, noMatch, details, empty, operationBar].forEach(addSubview)
        state.askFirst.delegate = self
        operationBar.onAbort = { [weak self] in self?.endStop(.abort) }
        operationBar.onSkip = { [weak self] in self?.endStop(.skip) }
        operationBar.onContinue = { [weak self] in
            guard self?.state.continueStop() != nil else { return }
            self?.render()
        }
        treeEdge.dividers = [.right]
        treeEdge.identifier = NSUserInterfaceItemIdentifier("treeEdge")
        let detailsEdge = Surface()
        detailsEdge.dividers = [.left]
        detailsEdge.identifier = NSUserInterfaceItemIdentifier("detailsEdge")
        addSubview(logBackground, positioned: .below, relativeTo: nil)
        addSubview(treeEdge, positioned: .below, relativeTo: nil)
        addSubview(detailsEdge, positioned: .below, relativeTo: nil)
        addSubview(treeHandle)
        addSubview(detailsHandle)
        setUpHandles()
    }

    private func setUpHandles() {
        treeHandle.onBegin = { [weak self] in
            guard let self else { return }
            dragStart = columnWidths.tree
        }
        treeHandle.onDrag = { [weak self] offset in
            guard let self else { return }
            columns.wantedTree = Double(dragStart + offset)
            needsLayout = true
        }
        // Other windows and the saved state follow once, when the drag ends.
        treeHandle.onEnd = { [weak self] in
            guard let self else { return }
            store.project?.windowApp?.panelsApp.resizeGitTree(to: Double(columnWidths.tree))
        }
        treeHandle.onReset = { [weak self] in self?.store.project?.windowApp?.panelsApp.resizeGitTree(to: nil) }
        detailsHandle.onBegin = { [weak self] in
            guard let self else { return }
            dragStart = columnWidths.details
        }
        detailsHandle.onDrag = { [weak self] offset in
            guard let self else { return }
            columns.wantedDetails = Double(dragStart - offset)
            needsLayout = true
        }
        detailsHandle.onEnd = { [weak self] in
            guard let self else { return }
            store.project?.windowApp?.panelsApp.resizeGitDetails(to: Double(columnWidths.details))
        }
        detailsHandle.onReset = { [weak self] in self?.store.project?.windowApp?.panelsApp.resizeGitDetails(to: nil) }
        setUpFilesHandle()
    }

    /// The edge between the commit's files and its message, kept as the files' share of the column.
    private func setUpFilesHandle() {
        let handle = details.handle
        handle.onBegin = { [weak self] in
            guard let self else { return }
            dragStart = details.filesHeight
        }
        handle.onDrag = { [weak self] offset in
            guard let self, details.bounds.height > 0 else { return }
            details.filesShare = Double((dragStart - offset) / details.bounds.height)
        }
        handle.onEnd = { [weak self] in
            guard let self else { return }
            let height = details.bounds.height
            guard height > 0 else { return }
            let files = PanelLimits.gitCommitFiles(share: details.filesShare, height: height)
            store.project?.windowApp?.panelsApp.resizeGitCommitFiles(to: Double(files / height))
        }
        handle.onReset = { [weak self] in
            self?.details.filesShare = nil
            self?.store.project?.windowApp?.panelsApp.resizeGitCommitFiles(to: nil)
        }
    }

    // MARK: - Merge or rebase in progress

    /// Abort or Skip: counts what it loses besides the resolutions, with the bar's buttons grey, then asks.
    private func endStop(_ exit: OperationExit) {
        guard state.end(exit) != nil else { return }
        render()
    }

    /// Room the bar takes under the panel's header.
    private var operationBarHeight: CGFloat {
        operationBar.isHidden ? 0 : operationBar.height(forWidth: bounds.width)
    }

    private var columnWidths: (tree: CGFloat, details: CGFloat) {
        PanelLimits.gitColumns(tree: columns.wantedTree, details: columns.wantedDetails, totalWidth: bounds.width)
    }

    // MARK: - Hide branches

    /// Closes or opens the branches column, sliding when the window shows it; the log takes or gives back its width.
    private func hideTree(_ hidden: Bool) {
        let slides = window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard columns.hideTree(hidden, slides: slides) else { return }
        showTreeToggle()
        render()
        guard slides else { return }
        // The column shows from no width: lay it out closed, then let the layout open it.
        if !hidden {
            layoutTree(width: 0)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = LogPanelMetrics.treeSlide
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            layoutSubtreeIfNeeded()
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.columns.slideEnded(hiding: hidden) else { return }
                self.render()
            }
        }
    }

    private func showTreeToggle() {
        bar.showTreeToggle(branchesHidden: columns.isTreeHidden)
    }

    // MARK: - Render

    private func render() {
        state.followGit()
        let hasCommits = store.hasCommits
        empty.isHidden = hasCommits
        let keymap = store.project?.windowApp?.settings.keymap ?? [:]
        commitLink.toolTip = Keymap.tip("Commit…", command: "commit", in: keymap)
        treeHandle.isHidden = !hasCommits || columns.isTreeHidden
        detailsHandle.isHidden = !hasCommits
        [bar, tableScroll].forEach { $0.isHidden = !hasCommits }
        subviews.filter { $0.identifier != nil }.forEach { $0.isHidden = !hasCommits }
        treeScroll.isHidden = !hasCommits || columns.isTreeClosed
        if columns.isTreeClosed { treeEdge.isHidden = true }
        let stop = hasCommits ? store.project?.mainStop : nil
        if let stop { operationBar.show(stop.operation, isBusy: state.isEndingStop, project: stop.project) }
        operationBar.isHidden = stop == nil
        let filters = store.filters
        let isMultiRepo = store.isMultiRepo
        state.branches.follow()
        tree.show(rows: state.branches.rows(), selection: state.branches.selection)
        let values: [GitLogChip: String?] = [
            .project: GitLogFilterMenu.projectsValue(filters.projects),
            .branch: GitLogFilterMenu.branchesValue(filters.branches),
            .user: filters.author,
            .date: filters.date.map(GitLogFilterMenus.dateName),
            .paths: GitLogFilterMenu.pathsValue(filters.paths),
        ]
        bar.show(values: values.compactMapValues(\.self), open: state.filterMenu.open, showsProjects: isMultiRepo)
        table.show(
            commits: store.commits,
            graph: store.graph,
            remotes: store.remotes,
            selected: store.selected,
            showsProject: isMultiRepo
        )
        if shownReveal != store.revealCount {
            shownReveal = store.revealCount
            // After layout: the table takes the height of the commits read back first.
            DispatchQueue.main.async { [weak self] in self?.table.revealSelection() }
        }
        noMatch.isHidden = !hasCommits || !store.commits.isEmpty || store.isLoading
        noMatchText.stringValue = filters.isActive ? "No commits match these filters" : (store.error ?? "No commits")
        clearFilters.isHidden = !filters.isActive
        details.show(
            commit: store.selected,
            files: store.selectedFiles,
            parents: store.selectedParents,
            mergeLine: store.selectedMergeLine,
            body: store.selectedBody,
            branches: store.selectedBranches
        )
        // Read here so the files arriving after the Paths popover opened redraw it.
        _ = store.trackedFiles
        popover?.rebuild()
        needsLayout = true
    }

    // MARK: - Filters

    private func toggle(_ chip: GitLogChip) {
        let reopen = state.filterMenu.open != chip
        popover?.close()
        guard reopen else { return }
        let width = FilterPopover.width(paths: chip == .paths)
        let view = bar.chip(chip)
        let menus = GitLogFilterMenus(menu: state.filterMenu)
        let made = FilterPopover(width: width, label: view.name) { query in menus.content(for: chip, query: query) }
        popover = made
        state.filterMenu.show(chip)
        made.show(under: view) { [weak self, weak made] in
            guard let self, self.popover === made else { return }
            self.popover = nil
            state.filterMenu.closed()
            self.render()
        }
        render()
    }

    // MARK: - Files of the commit

    /// The files of the selected commit: a click or Return opens the file's diff in the preview tab, a double click
    /// keeps the tab, the arrows only move, as in the Files tree.
    private func setUpFiles() {
        setUp(details.tree) { [weak self] path, keeps in self?.openFile(path, keeps: keeps) }
        details.onGroupTree = { [weak self] tree, index in
            self?.setUp(tree) { [weak self] path, keeps in
                self?.openFile(path, against: self?.state.parentToCompare(group: index), keeps: keeps)
            }
        }
    }

    /// Sets up a tree of the commit's files: `open` opens a file on a click or Return, and keeps its tab on a double
    /// click.
    private func setUp(_ files: ChangedFilesTree, open: @escaping (_ path: String, _ keeps: Bool) -> Void) {
        files.selectsOnMove = false
        files.onSelect = { open($0, false) }
        files.onKeep = { open($0, true) }
        files.keymap = { [weak self] in self?.store.project?.windowApp?.settings.keymap ?? [:] }
        files.menuEntries = { [weak self] scope in
            guard let self else { return [] }
            return CommitFileMenu.entries(scope, of: store, in: window)
        }
        files.onTreeCommand = { [weak self] command, scope in
            guard let self else { return }
            CommitFileMenu.perform(command, scope, of: store, in: window)
        }
    }

    // MARK: - Actions

    /// Opens the file at `path` of the selected commit; of a merge commit against `parent`, its first when `nil`.
    private func openFile(_ path: String, against parent: String? = nil, keeps: Bool) {
        guard let commit = store.selected, let project = windowProject else { return }
        let path = store.repositoryPath(of: path, in: commit)
        feature?.openFile(project, commit: commit, path: path, parent: parent, keeps: keeps)
    }

    /// Open in Review of a commit row: its double-click, ↵ and menu.
    private func openInReview(_ commit: Commit) {
        guard let project = windowProject else { return }
        feature?.openInReview(project, commit: commit)
    }

    /// The right-click menu of a commit row, which the click selected, at `point` of the window: Open in Review and
    /// Copy hash.
    private func showMenu(of commit: Commit, at point: NSPoint) {
        guard let window else { return }
        let entries = Self.menuEntries(
            of: commit,
            open: { [weak self] in self?.openInReview(commit) },
            copyHash: { [weak window] in CopyNotice.copy(commit.hash, as: .hash, in: window) },
            cherryPick: store.store(of: commit.project).flatMap { repository in
                feature?.cherryPickItem(commit, in: repository, holdsIt: state.holdsHead(commit))
            }
        )
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    /// The menu of a commit row: `COMMIT a41c9e2`, Open in Review (↵), Copy hash (the whole hash).
    static func menuEntries(
        of commit: Commit,
        open: @escaping () -> Void,
        copyHash: @escaping () -> Void,
        cherryPick: MenuItem? = nil
    ) -> [MenuEntry] {
        [
            .header("COMMIT", trailing: GitText.short(commit.hash)),
            .item(MenuItem("Open in Review", icon: .review, key: "↵", action: open)),
            .item(MenuItem("Copy hash", icon: .copy, action: copyHash)),
        ] + (cherryPick.map { [.divider, .item($0)] } ?? [])
    }

    private func commitFirst() {
        guard let project = windowProject else { return }
        Task {
            await feature?.showCommit(
                project,
                request: CommitRequest(copy: project.main, allFiles: true, message: "Initial commit") { _ in }
            )
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let project = windowProject, feature?.takeCommitsFocus(of: project) == true else { return }
        focusCommits()
    }

    /// Gives the keyboard to the commit list, so the arrows move through the commits.
    func focusCommits() {
        window?.makeFirstResponder(table)
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        typealias Dims = LogPanelMetrics
        let top = operationBarHeight
        operationBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        let height = bounds.height - top
        empty.frame = bounds
        let (shownTreeWidth, detailsWidth) = columnWidths
        let treeWidth = columns.isTreeHidden ? 0 : shownTreeWidth
        let thickness = Metrics.resizeHandleThickness
        treeHandle.frame = NSRect(x: treeWidth - (thickness + 1) / 2, y: top, width: thickness, height: height)
        detailsHandle.frame = NSRect(
            x: bounds.width - detailsWidth - (thickness - 1) / 2,
            y: top,
            width: thickness,
            height: height
        )
        let logX = treeWidth
        let logWidth = max(0, bounds.width - treeWidth - detailsWidth)
        logBackground.frame = empty.isHidden ? NSRect(x: logX, y: top, width: logWidth, height: height) : bounds
        for edge in subviews where edge.identifier != nil && edge !== treeEdge {
            edge.frame = NSRect(x: bounds.width - detailsWidth, y: top, width: detailsWidth, height: height)
        }
        layoutTree(width: treeWidth)
        // Closing, the branches keep their width and the column cuts them off, as it slides. Opening, they take the
        // width it slides to: the column's frame and `contentSize` grow with the slide, from none.
        if !columns.isTreeHidden { tree.resize(width: Self.treeScrollWidth(column: treeWidth)) }
        let barHeight = bar.fit(width: logWidth)
        bar.frame = NSRect(x: logX, y: top, width: logWidth, height: barHeight)
        let tableY = top + barHeight + Dims.tableTop
        tableScroll.frame = NSRect(x: logX, y: tableY, width: logWidth, height: max(0, bounds.height - tableY))
        table.resize()
        noMatch.frame = NSRect(x: logX, y: tableY, width: logWidth, height: Dims.emptyRow)
        noMatch.place(noMatchText, x: DesignTokens.Space.s16, height: Dims.emptyRow, width: noMatchText.fittingWidth)
        clearFilters.frame = NSRect(
            x: DesignTokens.Space.s16 + noMatchText.fittingWidth + DesignTokens.Space.s6,
            y: 0,
            width: clearFilters.intrinsicContentSize.width,
            height: Dims.emptyRow
        )
        details.frame = NSRect(x: bounds.width - detailsWidth + 1, y: top, width: detailsWidth - 1, height: height)
    }

    /// Places the branches column and its edge `width` wide, under the operation bar.
    private func layoutTree(width: CGFloat) {
        let top = operationBarHeight
        let height = bounds.height - top
        treeEdge.frame = NSRect(x: 0, y: top, width: width, height: height)
        treeScroll.frame = NSRect(
            x: 0,
            y: top + LogPanelMetrics.treePadding,
            width: Self.treeScrollWidth(column: width),
            height: height - LogPanelMetrics.treePadding * 2
        )
    }

    /// The width of the branches' scroll view in a column `width` wide: the edge takes the last point.
    private static func treeScrollWidth(column width: CGFloat) -> CGFloat {
        max(0, width - 1)
    }
}

extension GitLogPanel: GitLogFilterBarDelegate {
    func filterBar(_ bar: GitLogFilterBar, toggle chip: GitLogChip) {
        toggle(chip)
    }

    func filterBarTogglesBranches(_ bar: GitLogFilterBar) {
        let hidden = !columns.isTreeHidden
        hideTree(hidden)
        store.project?.windowApp?.panelsApp.hideGitTree(hidden)
    }
}

extension GitLogPanel: WindowAskFirstDelegate {}

extension GitLogPanel: BranchTreeDelegate {
    func branchTree(_ tree: BranchTree, click row: BranchTreeRow, modifiers: NSEvent.ModifierFlags) {
        var click: BranchClick = []
        if modifiers.contains(.shift) { click.insert(.range) }
        if modifiers.contains(.command) { click.insert(.toggle) }
        state.branches.click(row, click)
        render()
    }

    func branchTree(_ tree: BranchTree, doubleClick row: BranchTreeRow) {
        state.branches.doubleClick(row)
        render()
    }

    /// The right-click menu of a branch row, at `point` of the window, where the click was.
    ///
    /// One branch: the branch's menu of its project's store, as the branch menu's `›` shows it, but for Show
    /// in Git log; several: Delete N branches alone. Delete goes through this panel's store either way.
    func branchTree(_ tree: BranchTree, menuOf row: BranchTreeRow, at point: NSPoint) {
        guard let window, let feature else { return }
        let picked = state.branches.selection
        let target = state.branches.menuTarget(for: row)
        if state.branches.selection != picked { render() }
        guard let target, let owner = store.store(of: target.project) else { return }
        let entries = feature.logBranchEntries(store, keys: target.keys, branch: target.branch, owner: owner)
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    func branchTree(_ tree: BranchTree, toggle group: String) {
        state.branches.toggle(group: group)
        render()
    }
}
