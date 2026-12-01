import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the Git log panel.
private enum LogPanelMetrics {
    /// Branches 200 wide, details 260 by default (see `PanelLimits.gitColumns`); the log takes the rest.
    static let treePadding = Scale.length(6)
    static let treeRow = Scale.length(24)
    static let treeIndent = Scale.length(16)
    static let treeIcon: CGFloat = 16
    static let treeChevron: CGFloat = 10
    /// A row's fill stands this far in from the tree's edges, rounded, as the sidebar's rows do.
    static let treeRowInset = Scale.length(4)
    /// The filter bar: 34 tall per line, `padding: 0 8px`, chips 4 apart both ways, text field 110 to 220 wide.
    static let filterBar = Scale.length(34)
    static let filterGap = Scale.length(4)
    /// Least room between the last chip and the count of matching commits.
    static let countGap = Scale.length(8)
    static let searchMinimum = Scale.length(110)
    static let searchMaximum = Scale.length(220)
    static let searchHeight = Scale.length(26)
    static let searchIcon: CGFloat = 12
    static let chipHeight = Scale.length(26)
    /// How long the branches column takes to close or open.
    static let treeSlide: TimeInterval = 0.2
    static let tableTop = Scale.length(2)
    /// The "No commits match" row: 40 tall, `padding: 0 16px`.
    static let emptyRow = Scale.length(40)
    /// Details: 14 at the sides; the message `padding: 10px 14px 12px`, 10 between its parts.
    static let detailsPadding = Scale.size(width: 14, height: 12)
    static let detailsGap = Scale.length(10)
    static let messageTop = Scale.length(10)
    /// The FILES line over the commit's files: 8 above, 24 tall for its buttons, 4 below; 6 under the last row.
    static let filesHeaderTop = Scale.length(8)
    static let filesHeader = Scale.length(24)
    static let filesHeaderBottom = Scale.length(4)
    static let filesBottom = Scale.length(6)
    /// Paths rows shown at once; typing finds the others.
    static let pathRowsLimit = 400
}

/// The Git log panel ⌘9: branches, the log with its graph and filters, and the selected commit.
final class GitLogPanel: FlippedView {
    private let store: GitLogStore
    private weak var feature: GitFeature?
    private let tree = BranchTree()
    private let treeScroll = ChromeScrollView()
    private let bar = Surface()
    private let search = SearchBox(
        placeholder: "Text or hash",
        font: DesignTokens.Text.small.nsFont,
        iconSize: LogPanelMetrics.searchIcon,
        padding: DesignTokens.Space.s8
    )
    /// First in the bar, in a folder of several repositories only.
    private let projectChip = FilterChip(name: "Project")
    private let branchChip = FilterChip(name: "Branch")
    private let userChip = FilterChip(name: "User")
    private let dateChip = FilterChip(name: "Date")
    private let pathsChip = FilterChip(name: "Paths")
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// Fetch and refresh, flush right on the bar's first line.
    private let fetchButton = FetchRefreshButton()
    /// Hide branches / Show branches, first in the bar: lit while the branches column shows.
    private let treeToggle = ChromeButton(icon: .branch, style: .statusIcon)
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
    private var openChip: FilterChip?
    private var popover: FilterPopover?
    private var rangeOpen = false
    private var openDirs: Set<String> = []
    /// Tracked files by folder, folders sorted, for the list they were grouped from: the Paths
    /// popover filters them on every key, and grouping thousands of files each time held it up.
    private var pathIndex: (files: [String], folders: [(dir: String, files: [String])])?
    /// Branch tree groups the user opened (true) or closed (false); the others keep their default.
    private var folds: [String: Bool] = [:]
    /// The branches picked in the tree, for its right-click menu.
    private var selection = BranchTreeSelection()
    /// The Branch filter the selection last followed: a filter set anywhere picks its branch in the tree.
    private var followedFilter: [LogBranch] = []
    private var loop: ObservationLoop?
    private var sizeLoop: ObservationLoop?
    private var gitSignature: String?
    /// The store's ``GitLogStore/revealCount`` last scrolled to.
    private var shownReveal = 0
    /// The bar of a merge or rebase stopped in the main checkout, under the panel's header.
    private let operationBar = OperationBar()
    /// The log column's own background under the filters and the rows; the whole panel's while it is empty.
    private let logBackground = Surface(background: Theme.Color.surfaceChrome)
    /// True while the bar's Abort, Skip or Continue runs.
    private var isFinishingOperation = false
    private weak var project: ProjectStore?
    private let treeHandle = DividerHandle(.horizontal)
    private let detailsHandle = DividerHandle(.horizontal)
    /// Width of the dragged column, or height of the commit's files, when the current drag began.
    private var dragStart: CGFloat = 0
    /// Widths the user dragged the columns to, `nil` for the default; the layout keeps them in limits.
    ///
    /// Come from the app state, and from the edge itself while it is dragged.
    private var wantedTreeWidth: Double?
    private var wantedDetailsWidth: Double?
    /// True while the branches column is hidden or closing; its width stays in ``wantedTreeWidth``.
    private var isTreeHidden = false
    /// True once the branches column finished closing: it and its edge are off screen.
    private var isTreeClosed = false
    /// The edge right of the branches column.
    private let treeEdge = Surface()

    init(store: GitLogStore, project: ProjectStore, feature: GitFeature) {
        self.store = store
        self.project = project
        self.feature = feature
        commitLink.textFont = Typography.row
        empty = EmptyStateView(
            title: "No commits yet",
            message: "The log starts with your first commit.",
            actions: [commitLink]
        )
        super.init(frame: .zero)
        commitLink.onPress = { [weak self] in self?.commitFirst() }
        setUp()
        wantedTreeWidth = project.app?.gitTreeWidth
        wantedDetailsWidth = project.app?.gitDetailsWidth
        details.filesShare = project.app?.gitCommitFilesShare
        isTreeHidden = project.app?.gitTreeHidden ?? false
        isTreeClosed = isTreeHidden
        showTreeToggle()
        loop = ObservationLoop { [weak self] in self?.render() }
        // Apart from `render`: the sizes change alone, when a drag in any window ends.
        sizeLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            wantedTreeWidth = self.project?.app?.gitTreeWidth
            wantedDetailsWidth = self.project?.app?.gitDetailsWidth
            details.filesShare = self.project?.app?.gitCommitFilesShare
            // Hidden or shown in another window: this one follows, sliding too, out of this loop's tracking.
            let hidden = self.project?.app?.gitTreeHidden ?? false
            if hidden != isTreeHidden { Task { [weak self] in self?.hideTree(hidden) } }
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
        tree.onClickBranch = { [weak self] row, modifiers in self?.click(row, modifiers: modifiers) }
        tree.onDoubleClickBranch = { [weak self] row in self?.doubleClick(row) }
        tree.onMenu = { [weak self] row in self?.showMenu(of: row) }
        tree.onToggleGroup = { [weak self] group in
            guard let self else { return }
            self.folds[group] = !self.isOpen(group)
            self.render()
        }
        table.onSelect = { [weak self] commit in self?.store.select(commit) }
        table.onOpen = { [weak self] commit in self?.openInReview(commit) }
        table.onMenu = { [weak self] commit in self?.showMenu(of: commit) }
        setUpFiles()
        bar.dividers = [.bottom]
        search.field.delegate = self
        for chip in [projectChip, branchChip, userChip, dateChip, pathsChip] {
            chip.onClick = { [weak self, weak chip] in
                guard let self, let chip else { return }
                self.toggle(chip)
            }
            bar.addSubview(chip)
        }
        projectChip.onClear = { [weak self] in self?.store.filters.projects = [] }
        branchChip.onClear = { [weak self] in self?.store.filters.branches = [] }
        userChip.onClear = { [weak self] in self?.store.filters.author = nil }
        dateChip.onClear = { [weak self] in self?.store.filters.date = nil }
        pathsChip.onClear = { [weak self] in self?.store.filters.paths = [] }
        bar.addSubview(treeToggle)
        treeToggle.iconSize = TreeControlsMetrics.icon
        treeToggle.onPress = { [weak self] in
            guard let self else { return }
            let hidden = !isTreeHidden
            hideTree(hidden)
            project?.app?.hideGitTree(hidden)
        }
        bar.addSubview(search)
        bar.addSubview(count)
        bar.addSubview(fetchButton)
        fetchButton.onPress = { [weak self] in
            guard let store = self?.store else { return }
            // Not tied to the panel: the fetch finishes when the panel closes.
            Task { await store.fetchAndRefresh() }
        }
        clearFilters.textFont = DesignTokens.Text.small.nsFont
        clearFilters.onPress = { [weak self] in self?.store.clearFilters() }
        noMatch.addSubview(noMatchText)
        noMatch.addSubview(clearFilters)
        [treeScroll, bar, tableScroll, noMatch, details, empty, operationBar].forEach(addSubview)
        operationBar.onAbort = { [weak self] in self?.countChangesThenAsk(.abort) }
        operationBar.onSkip = { [weak self] in self?.countChangesThenAsk(.skip) }
        operationBar.onContinue = { [weak self] in
            guard let self, let operation = project?.inProgress else { return }
            finishOperation { await $0.continueOperation(operation) }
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
            wantedTreeWidth = Double(dragStart + offset)
            needsLayout = true
        }
        // Other windows and the saved state follow once, when the drag ends.
        treeHandle.onEnd = { [weak self] in
            guard let self else { return }
            project?.app?.resizeGitTree(to: Double(columnWidths.tree))
        }
        treeHandle.onReset = { [weak self] in self?.project?.app?.resizeGitTree(to: nil) }
        detailsHandle.onBegin = { [weak self] in
            guard let self else { return }
            dragStart = columnWidths.details
        }
        detailsHandle.onDrag = { [weak self] offset in
            guard let self else { return }
            wantedDetailsWidth = Double(dragStart - offset)
            needsLayout = true
        }
        detailsHandle.onEnd = { [weak self] in
            guard let self else { return }
            project?.app?.resizeGitDetails(to: Double(columnWidths.details))
        }
        detailsHandle.onReset = { [weak self] in self?.project?.app?.resizeGitDetails(to: nil) }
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
            project?.app?.resizeGitCommitFiles(to: Double(files / height))
        }
        handle.onReset = { [weak self] in
            self?.details.filesShare = nil
            self?.project?.app?.resizeGitCommitFiles(to: nil)
        }
    }

    // MARK: - Merge or rebase in progress

    /// Counts what Abort or Skip loses besides the resolutions, with the bar's buttons grey, then asks.
    private func countChangesThenAsk(_ exit: OperationExit) {
        guard let operation = project?.inProgress, !isFinishingOperation else { return }
        // The bar's buttons wait while the changes since the stop are counted.
        isFinishingOperation = true
        render()
        Task { [weak self] in
            guard let store = self?.store else { return }
            let changes = await store.changesSinceStop(operation)
            // Re-check after await: the panel may have gone, or the stop with it.
            guard let self else { return }
            isFinishingOperation = false
            render()
            guard let window, project?.inProgress?.isSameStop(as: operation) == true else { return }
            switch exit {
            case .abort:
                OperationAbortQuestion.ask(operation, changes: changes, in: window) { [weak self] in
                    self?.finishOperation { await $0.abortOperation(operation) }
                }
            case .skip:
                OperationSkipQuestion.ask(operation, changes: changes, in: window) { [weak self] in
                    self?.finishOperation { await $0.skipOperation(operation) }
                }
            }
        }
    }

    /// Runs the bar's Abort, Skip or Continue with its buttons grey meanwhile.
    private func finishOperation(_ run: @escaping (GitLogStore) async -> Void) {
        guard !isFinishingOperation else { return }
        isFinishingOperation = true
        render()
        Task { [weak self] in
            guard let store = self?.store else { return }
            await run(store)
            self?.isFinishingOperation = false
            self?.render()
        }
    }

    /// Room the bar takes under the panel's header.
    private var operationBarHeight: CGFloat {
        operationBar.isHidden ? 0 : operationBar.height(forWidth: bounds.width)
    }

    private var columnWidths: (tree: CGFloat, details: CGFloat) {
        PanelLimits.gitColumns(tree: wantedTreeWidth, details: wantedDetailsWidth, totalWidth: bounds.width)
    }

    // MARK: - Hide branches

    /// Closes or opens the branches column, sliding when the window shows it; the log takes or gives back its width.
    private func hideTree(_ hidden: Bool) {
        guard hidden != isTreeHidden else { return }
        isTreeHidden = hidden
        showTreeToggle()
        if !hidden { isTreeClosed = false }
        render()
        let slides = window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard slides else {
            isTreeClosed = hidden
            render()
            return
        }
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
                // Re-check: shown again while it slid.
                guard let self, self.isTreeHidden == hidden, hidden else { return }
                self.isTreeClosed = true
                self.render()
            }
        }
    }

    /// Lights the toggle while the branches show; its tooltip says what a click does.
    private func showTreeToggle() {
        treeToggle.isOn = !isTreeHidden
        let tip = isTreeHidden ? "Show branches" : "Hide branches"
        treeToggle.toolTip = tip
        treeToggle.setAccessibilityLabel(tip)
    }

    // MARK: - Render

    private func render() {
        reloadWhenGitMoved()
        let hasCommits = store.hasCommits
        empty.isHidden = hasCommits
        commitLink.toolTip = Keymap.tip("Commit…", command: "commit", in: project?.app?.settings.keymap ?? [:])
        treeHandle.isHidden = !hasCommits || isTreeHidden
        detailsHandle.isHidden = !hasCommits
        [bar, tableScroll].forEach { $0.isHidden = !hasCommits }
        subviews.filter { $0.identifier != nil }.forEach { $0.isHidden = !hasCommits }
        treeScroll.isHidden = !hasCommits || isTreeClosed
        if isTreeClosed { treeEdge.isHidden = true }
        let operation = hasCommits ? project?.inProgress : nil
        if let operation { operationBar.show(operation, isBusy: isFinishingOperation) }
        operationBar.isHidden = operation == nil
        let filters = store.filters
        let isMultiRepo = store.isMultiRepo
        updateSelection()
        tree.show(rows: isMultiRepo ? projectTreeRows() : treeRows(), selection: selection)
        projectChip.isHidden = !isMultiRepo
        projectChip.show(value: Self.projectsName(filters.projects), isOpen: openChip === projectChip)
        branchChip.show(value: Self.branchesName(filters.branches), isOpen: openChip === branchChip)
        userChip.show(value: filters.author, isOpen: openChip === userChip)
        dateChip.show(value: filters.date.map(Self.dateName), isOpen: openChip === dateChip)
        let paths = filters.paths
        pathsChip.show(
            value: paths.isEmpty ? nil : (paths.count == 1 ? paths[0] : "\(paths[0]) +\(paths.count - 1)"),
            isOpen: openChip === pathsChip
        )
        if search.field.stringValue != filters.text { search.field.stringValue = filters.text }
        let total = store.totalCount.map { store.isTruncated ? "\($0)+" : "\($0)" } ?? "?"
        count.stringValue = filters.isActive ? "\(store.commits.count) of \(total) commits" : ""
        fetchButton.isFetching = store.isFetching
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

    /// Reads the log again when the branch, its counts or the changes of any repository move, as after a commit
    /// or a fetch.
    private func reloadWhenGitMoved() {
        guard store.project != nil else { return }
        let signature = store.gitSignature
        if let gitSignature, gitSignature != signature {
            Task { await store.reload() }
        }
        gitSignature = signature
    }

    private static func dateName(_ filter: LogDateFilter) -> String {
        switch filter {
        case .last24Hours: "Last 24 hours"
        case .last7Days: "Last 7 days"
        case .last30Days: "Last 30 days"
        case .range(let from, let to):
            "\(GitFormat.day(from, withYear: false)) – \(GitFormat.day(to, withYear: false))"
        }
    }

    // MARK: - Branch tree

    private func isOpen(_ group: String) -> Bool {
        folds[group] ?? isOpenByDefault(group)
    }

    /// Local and the folder of the current branch start open, so the current branch shows.
    ///
    /// Remote and the other folders of Local start closed; a remote's folder opens with Remote. In a folder of
    /// several repositories each project starts closed, its groups keyed `Project/web/Local/feature`.
    private func isOpenByDefault(_ group: String) -> Bool {
        var key = Substring(group)
        var refs = store.refs
        if key.hasPrefix(Self.projectGroup) {
            let rest = key.dropFirst(Self.projectGroup.count)
            guard let slash = rest.firstIndex(of: "/") else { return false }
            let name = String(rest[..<slash])
            refs = store.projects.first { $0.name == name }?.refs ?? []
            key = rest[rest.index(after: slash)...]
        }
        if key == "Local" { return true }
        if key == "Remote" { return false }
        guard key.hasPrefix("Local/") else { return true }
        let folder = key.dropFirst("Local/".count) + "/"
        return refs.contains { $0.kind == .local && $0.isCurrent && $0.name.hasPrefix(folder) }
    }

    /// The start of the keys of a project's groups in the branch tree.
    private static let projectGroup = "Project/"

    /// The branch tree of a folder of several repositories: each project with its branch, opening to its
    /// local branches and Remote.
    private func projectTreeRows() -> [BranchTree.Row] {
        var rows = [BranchTree.Row.head("HEAD of each project")]
        for logProject in store.projects {
            let name = logProject.name
            let key = Self.projectGroup + name
            var row = BranchTree.Row(title: name, depth: 0, icon: .folder, ref: nil, group: key, isOpen: isOpen(key))
            row.detail = logProject.refs.first { $0.kind == .local && $0.isCurrent }?.name
            row.isProject = true
            rows.append(row)
            guard isOpen(key) else { continue }
            let owner = store.store(of: name)
            let locals = logProject.refs.filter { $0.kind == .local }
            let parts = owner?.favouritesFirst(locals) ?? (favourites: [], others: locals)
            rows += parts.favourites.map { branchRow($0, title: $0.name, depth: 1, project: name, owner: owner) }
            rows += folderRows(parts.others, depth: 1, groups: key + "/Local", project: name, owner: owner)
            let remotes = logProject.refs.filter { $0.kind == .remote }
            guard !remotes.isEmpty else { continue }
            let remoteKey = key + "/Remote"
            rows.append(
                BranchTree.Row(
                    title: "Remote",
                    depth: 1,
                    icon: nil,
                    ref: nil,
                    group: remoteKey,
                    isOpen: isOpen(remoteKey)
                )
            )
            guard isOpen(remoteKey) else { continue }
            let byRemote = Dictionary(grouping: remotes) {
                GitText.remoteBranch($0.name, remotes: logProject.remotes).remote
            }
            for remote in byRemote.keys.sorted() {
                let folderKey = "\(remoteKey)/\(remote)"
                rows.append(
                    BranchTree.Row(
                        title: remote,
                        depth: 2,
                        icon: .folder,
                        ref: nil,
                        group: folderKey,
                        isOpen: isOpen(folderKey)
                    )
                )
                guard isOpen(folderKey) else { continue }
                for ref in byRemote[remote] ?? [] {
                    let title = GitText.remoteBranch(ref.name, remotes: logProject.remotes).branch
                    rows.append(branchRow(ref, title: title, depth: 3, project: name, owner: owner))
                }
            }
        }
        return rows
    }

    private func treeRows() -> [BranchTree.Row] {
        let refs = store.refs
        var rows = [BranchTree.Row.head("HEAD (current branch)")]
        let locals = refs.filter { $0.kind == .local }
        // Favourites lead Local and Remote under their full name, out of their folder, as in the branch menu.
        if !locals.isEmpty {
            rows.append(
                BranchTree.Row(
                    title: "Local",
                    depth: 0,
                    icon: nil,
                    ref: nil,
                    group: "Local",
                    isOpen: isOpen("Local")
                )
            )
            if isOpen("Local") {
                let parts = project?.favouritesFirst(locals) ?? (favourites: [], others: locals)
                rows += parts.favourites.map { branchRow($0, title: $0.name, depth: 1) }
                rows += folderRows(parts.others, depth: 1)
            }
        }
        let remotes = refs.filter { $0.kind == .remote }
        if !remotes.isEmpty {
            rows.append(
                BranchTree.Row(
                    title: "Remote",
                    depth: 0,
                    icon: nil,
                    ref: nil,
                    group: "Remote",
                    isOpen: isOpen("Remote")
                )
            )
            if isOpen("Remote") {
                let parts = project?.favouritesFirst(remotes) ?? (favourites: [], others: remotes)
                rows += parts.favourites.map { branchRow($0, title: $0.name, depth: 1) }
                let known = store.remotes
                let byRemote = Dictionary(grouping: parts.others) {
                    GitText.remoteBranch($0.name, remotes: known).remote
                }
                for remote in byRemote.keys.sorted() {
                    let key = "Remote/\(remote)"
                    rows.append(
                        BranchTree.Row(
                            title: remote,
                            depth: 1,
                            icon: .folder,
                            ref: nil,
                            group: key,
                            isOpen: isOpen(key)
                        )
                    )
                    if !isOpen(key) { continue }
                    for ref in byRemote[remote] ?? [] {
                        rows.append(
                            branchRow(ref, title: GitText.remoteBranch(ref.name, remotes: known).branch, depth: 2)
                        )
                    }
                }
            }
        }
        return rows
    }

    /// Local branches grouped by the folder before their first slash: `feature/x` under `feature`.
    ///
    /// - Parameters:
    ///   - branches: The branches, in the order shown.
    ///   - depth: The depth of the folders and of the branches outside one.
    ///   - groups: The start of the folders' keys: `Local`, or `Project/web/Local` for a project's.
    ///   - name: The project of a folder of several the branches are of.
    ///   - owner: The store that keeps the project's favourites.
    /// - Returns: The rows, the branches of open folders under them.
    private func folderRows(
        _ branches: [BranchRef],
        depth: Int,
        groups: String = "Local",
        project name: String? = nil,
        owner: ProjectStore? = nil
    ) -> [BranchTree.Row] {
        var rows: [BranchTree.Row] = []
        var folders: [String: [BranchRef]] = [:]
        var order: [(name: String, leaf: BranchRef?)] = []
        for branch in branches {
            if let slash = branch.name.firstIndex(of: "/") {
                let folder = String(branch.name[..<slash])
                if folders[folder] == nil { order.append((folder, nil)) }
                folders[folder, default: []].append(branch)
            } else {
                order.append((branch.name, branch))
            }
        }
        for item in order {
            if let leaf = item.leaf {
                rows.append(branchRow(leaf, title: leaf.name, depth: depth, project: name, owner: owner))
                continue
            }
            let key = "\(groups)/\(item.name)"
            rows.append(
                BranchTree.Row(
                    title: item.name,
                    depth: depth,
                    icon: .folder,
                    ref: nil,
                    group: key,
                    isOpen: isOpen(key)
                )
            )
            if !isOpen(key) { continue }
            for branch in folders[item.name] ?? [] {
                let title = String(branch.name.dropFirst(item.name.count + 1))
                rows.append(branchRow(branch, title: title, depth: depth + 1, project: name, owner: owner))
            }
        }
        return rows
    }

    private func branchRow(
        _ branch: BranchRef,
        title: String,
        depth: Int,
        project name: String? = nil,
        owner: ProjectStore? = nil
    ) -> BranchTree.Row {
        var row = BranchTree.Row(title: title, depth: depth, icon: .branch, ref: branch.name)
        row.branch = branch
        row.project = name
        row.isFavourite = (owner ?? project)?.isFavourite(branch) ?? false
        return row
    }

    /// A click on a branch row: picks one branch, ⇧ picks a range, ⌘ adds or removes one; HEAD is picked alone.
    ///
    /// ⇧ picks the range from the last branch clicked. Every click leaves the log as it is: a double-click filters.
    private func click(_ row: BranchTree.Row, modifiers: NSEvent.ModifierFlags) {
        if row.isHead {
            selection.pickHead()
            render()
            return
        }
        guard let key = row.key else { return }
        if modifiers.contains(.shift), selection.anchor != nil {
            selection.extend(to: key, shown: tree.shownBranches)
        } else if modifiers.contains(.command) {
            selection.toggle(key)
        } else {
            selection.pick(key)
        }
        render()
    }

    /// A double-click on a branch row: adds the branch to the Branch filter and leaves it picked alone.
    ///
    /// The selection stays on the row, even when the filter holds the branch for every project. HEAD's row adds
    /// `HEAD` of every project: the filter follows a checkout.
    private func doubleClick(_ row: BranchTree.Row) {
        guard let ref = row.ref else { return }
        if row.isHead {
            selection.pickHead()
        } else if let key = row.key {
            selection.pick(key)
        } else {
            return
        }
        store.addBranch(LogBranch(ref: ref, project: row.project))
        followedFilter = store.filters.branches
        render()
    }

    /// The right-click menu of a branch row, for every branch picked when the row is one of them, else for the
    /// row alone, which it picks without touching the log.
    ///
    /// One branch: the branch's menu of its project's store, as the branch menu's `›` shows it, but for Show
    /// in Git log; several: Delete N branches alone. Delete goes through this panel's store either way.
    private func showMenu(of row: BranchTree.Row) {
        guard let key = row.key, let branch = row.branch, let window, let feature else { return }
        if !selection.keys.contains(key) {
            selection.pick(key)
            render()
        }
        guard let owner = row.project == nil ? project : store.store(of: row.project) else { return }
        let entries = feature.logBranchEntries(store, keys: selection.keys, branch: branch, owner: owner)
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(window.mouseLocationOutsideOfEventStream))
    }

    /// Picks the branch of a Branch filter set anywhere, as the Branch chip or Show in Git log, and drops the
    /// picked branches gone from the repositories after a reload.
    ///
    /// A filter of several leaves the picks alone: picked, its branches would leave the menu Delete on them all.
    private func updateSelection() {
        guard !store.isLoading else { return }
        let filters = store.filters
        let filter = filters.branches
        let names: [String?] = store.isMultiRepo ? store.projects.map(\.name) : [nil]
        var existing: Set<BranchKey> = []
        var filtered: [BranchKey] = []
        for name in names {
            for ref in store.refs(of: name) where ref.kind != .tag {
                let key = BranchKey(project: name, ref: ref.fullName)
                existing.insert(key)
                if filters.contains(LogBranch(ref: ref.name, project: name)) { filtered.append(key) }
            }
        }
        selection.keep(only: existing)
        // A filter by a tag, or by a branch not read yet, is followed once its branch shows.
        guard filter != followedFilter, filter.isEmpty || !filtered.isEmpty else { return }
        followedFilter = filter
        guard filter.count == 1, let first = filtered.first else { return }
        selection.pick(first)
        for key in filtered.dropFirst() { selection.toggle(key) }
    }

    /// The Branch chip's value: none for all branches, the one branch with its project, the first of several and
    /// how many more.
    private static func branchesName(_ branches: [LogBranch]) -> String? {
        guard let first = branches.first else { return nil }
        let name = first.project.map { "\(first.ref) · \($0)" } ?? first.ref
        return branches.count == 1 ? name : "\(name) +\(branches.count - 1)"
    }

    /// The Project chip's value: none for all projects, the name of one, how many of several.
    private static func projectsName(_ projects: Set<String>) -> String? {
        switch projects.count {
        case 0: nil
        case 1: projects.first
        default: "\(projects.count)"
        }
    }

    // MARK: - Filters

    private func toggle(_ chip: FilterChip) {
        let reopen = openChip !== chip
        popover?.close()
        guard reopen else { return }
        if chip === pathsChip { Task { await store.loadTrackedFiles() } }
        let width = FilterPopover.width(paths: chip === pathsChip)
        let made = FilterPopover(width: width, label: chip.name) { [weak self] query in
            self?.content(for: chip, query: query) ?? PopoverContent(rows: [])
        }
        popover = made
        openChip = chip
        made.show(under: chip) { [weak self, weak made] in
            guard let self, self.popover === made else { return }
            self.popover = nil
            self.openChip = nil
            self.rangeOpen = false
            self.render()
        }
        render()
    }

    private func content(for chip: FilterChip, query: String) -> PopoverContent {
        switch chip {
        case projectChip: projectContent()
        case branchChip where store.isMultiRepo: projectBranchContent(query)
        case branchChip: branchContent(query)
        case userChip: userContent(query)
        case dateChip: dateContent()
        default: pathContent(query)
        }
    }

    private func matches(_ text: String, _ query: String) -> Bool {
        query.isEmpty || text.localizedCaseInsensitiveContains(query)
    }

    /// The icon of a ref in the Branch popover, as the branch menu marks it: the tag of the current branch,
    /// the starred tag when it is a favourite too, a star for a favourite, else the branch or the tag.
    static func refIcon(isTag: Bool, isCurrent: Bool, favourite: Bool) -> GitIcon {
        if isTag { return .tag }
        switch (favourite, isCurrent) {
        case (true, true): return .currentBranchFavourite
        case (true, false): return .star
        case (false, true): return .currentBranch
        case (false, false): return .branch
        }
    }

    /// The accent for the current branch and favourites, the remote purple for the others.
    static func refIconColor(isTag: Bool, isCurrent: Bool, favourite: Bool) -> RGBA {
        !isTag && (favourite || isCurrent) ? Theme.Color.accentText : Theme.Color.statusRemote
    }

    private func branchContent(_ query: String) -> PopoverContent {
        let filters = store.filters
        var rows: [PopoverRow] = [
            .option(
                title: "All branches",
                icon: .list,
                iconColor: Theme.Color.textMuted,
                note: nil,
                isOn: filters.branches.isEmpty
            ) { [weak self] in
                self?.store.filters.branches = []
            },
            .divider,
        ]
        let groups: [(String, Ref.Kind)] = [("LOCAL", .local), ("REMOTE", .remote), ("TAGS", .tag)]
        for (title, kind) in groups {
            let refs = store.refs.filter { $0.kind == kind && matches($0.name, query) }
            guard !refs.isEmpty else { continue }
            rows.append(.label(title))
            for ref in refs {
                let favourite = project?.isFavourite(ref) ?? false
                rows.append(
                    .option(
                        title: ref.name,
                        icon: Self.refIcon(isTag: ref.kind == .tag, isCurrent: ref.isCurrent, favourite: favourite),
                        iconColor: Self.refIconColor(
                            isTag: ref.kind == .tag,
                            isCurrent: ref.isCurrent,
                            favourite: favourite
                        ),
                        note: nil,
                        isOn: filters.contains(LogBranch(ref: ref.name))
                    ) { [weak self] in self?.store.chooseBranch(LogBranch(ref: ref.name)) }
                )
            }
        }
        return PopoverContent(search: "Search branches", rows: rows)
    }

    /// The Project popover: a checkbox per project with its commits; none ticked shows them all.
    private func projectContent() -> PopoverContent {
        let chosen = store.filters.projects
        let counts = store.projectCounts
        var rows: [PopoverRow] = [
            .tick(
                title: "All projects",
                icon: nil,
                note: "\(counts.values.reduce(0, +))",
                isOn: chosen.isEmpty
            ) { [weak self] in self?.store.filters.projects = [] },
            .divider,
        ]
        for logProject in store.projects {
            let name = logProject.name
            let toggle: () -> Void = { [weak self] in
                guard let self else { return }
                var projects = store.filters.projects
                if projects.remove(name) == nil { projects.insert(name) }
                store.filters.projects = projects
            }
            let note = "\(counts[name] ?? 0)"
            rows.append(.tick(title: name, icon: .folder, note: note, isOn: chosen.contains(name), toggle: toggle))
        }
        return PopoverContent(rows: rows)
    }

    /// The Branch popover of a folder of several repositories: each project's branches and tags under its name.
    private func projectBranchContent(_ query: String) -> PopoverContent {
        let filters = store.filters
        var rows: [PopoverRow] = [
            .option(
                title: "All branches",
                icon: .list,
                iconColor: Theme.Color.textMuted,
                note: nil,
                isOn: filters.branches.isEmpty
            ) { [weak self] in
                self?.store.filters.branches = []
            }
        ]
        let kinds: [Ref.Kind] = [.local, .remote, .tag]
        for logProject in store.projects {
            let name = logProject.name
            let refs = kinds.flatMap { kind in logProject.refs.filter { $0.kind == kind && matches($0.name, query) } }
            guard !refs.isEmpty else { continue }
            let owner = store.store(of: name)
            rows.append(.divider)
            rows.append(.label(name.uppercased()))
            for ref in refs {
                let favourite = owner?.isFavourite(ref) ?? false
                let branch = LogBranch(ref: ref.name, project: name)
                let isOn = filters.contains(branch)
                rows.append(
                    .option(
                        title: ref.name,
                        icon: Self.refIcon(isTag: ref.kind == .tag, isCurrent: ref.isCurrent, favourite: favourite),
                        iconColor: Self.refIconColor(
                            isTag: ref.kind == .tag,
                            isCurrent: ref.isCurrent,
                            favourite: favourite
                        ),
                        note: nil,
                        isOn: isOn
                    ) { [weak self] in self?.store.chooseBranch(branch) }
                )
            }
        }
        return PopoverContent(search: "Search branches", rows: rows)
    }

    private func userContent(_ query: String) -> PopoverContent {
        let current = store.filters.author
        var rows: [PopoverRow] = []
        if let me = store.userName, matches("me \(me)", query) {
            let pickMe: () -> Void = { [weak self] in self?.store.filters.author = me }
            rows.append(
                .option(
                    title: "me",
                    icon: .user,
                    iconColor: Theme.Color.textMuted,
                    note: me,
                    isOn: current == me,
                    action: pickMe
                )
            )
            rows.append(.divider)
        }
        for author in store.authors where matches(author.name, query) {
            rows.append(
                .option(
                    title: author.name,
                    icon: .user,
                    iconColor: Theme.Color.textMuted,
                    note: GitText.count(author.commits, "commit"),
                    isOn: current == author.name
                ) { [weak self] in self?.store.filters.author = author.name }
            )
        }
        return PopoverContent(search: "Search authors", rows: rows)
    }

    private func dateContent() -> PopoverContent {
        let current = store.filters.date
        let presets: [(String, LogDateFilter)] = [
            ("Last 24 hours", .last24Hours), ("Last 7 days", .last7Days), ("Last 30 days", .last30Days),
        ]
        var rows: [PopoverRow] = presets.map { title, filter in
            let pick: () -> Void = { [weak self] in self?.store.filters.date = filter }
            return .option(
                title: title,
                icon: .clock,
                iconColor: Theme.Color.textMuted,
                note: nil,
                isOn: current == filter,
                action: pick
            )
        }
        var isRange = false
        var from = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        var to = Date()
        if case .range(let start, let end) = current {
            isRange = true
            from = start
            to = end
        }
        rows.append(.divider)
        rows.append(selectRangeRow(isOn: isRange))
        guard rangeOpen || isRange else { return PopoverContent(rows: rows) }
        let range = PopoverFooter.range(from: GitFormat.day(from), to: GitFormat.day(to)) { [weak self] start, end in
            self?.store.filters.date = .range(from: min(start, end), to: max(start, end))
        }
        return PopoverContent(rows: rows, footer: range)
    }

    /// `Select…`: shows the From and To fields without closing the popover.
    private func selectRangeRow(isOn: Bool) -> PopoverRow {
        .expander(
            title: "Select…",
            icon: .calendar,
            note: rangeOpen || isOn ? nil : "a range of days",
            isOn: isOn
        ) { [weak self] in self?.rangeOpen.toggle() }
    }

    private func pathContent(_ query: String) -> PopoverContent {
        let search = "Find a file or folder"
        guard let files = store.trackedFiles else {
            return PopoverContent(search: search, rows: [], footer: .hint("Reading files…"))
        }
        let chosen = store.filters.paths
        let folders = foldersOfPaths(files)
        var rows: [PopoverRow] = []
        var budget = LogPanelMetrics.pathRowsLimit
        for (dir, inside) in folders where !dir.isEmpty && budget > 0 {
            let shown = query.isEmpty || matches(dir, query) ? inside : inside.filter { matches($0, query) }
            guard query.isEmpty || matches(dir, query) || !shown.isEmpty else { continue }
            let on = chosen.contains(dir)
            let some = !on && inside.contains { chosen.contains($0) }
            let open = openDirs.contains(dir) || !query.isEmpty
            rows.append(
                .check(
                    title: dir,
                    icon: .folder,
                    indent: 0,
                    state: on ? .all : (some ? .some : .none),
                    isOpen: open,
                    toggle: { [weak self] in self?.togglePath(dir, folder: dir, siblings: inside) },
                    expand: { [weak self] in
                        guard let self else { return }
                        if self.openDirs.contains(dir) { self.openDirs.remove(dir) } else { self.openDirs.insert(dir) }
                    }
                )
            )
            budget -= 1
            guard open else { continue }
            for file in shown.prefix(budget) {
                rows.append(
                    fileRow(
                        file,
                        folder: dir,
                        siblings: inside,
                        folderOn: on,
                        indent: LogPanelMetrics.treeIndent + DesignTokens.Space.s4
                    )
                )
                budget -= 1
            }
        }
        let rootFiles = folders.first { $0.dir.isEmpty }?.files ?? []
        for file in rootFiles where matches(file, query) && budget > 0 {
            rows.append(fileRow(file, folder: nil, siblings: [], folderOn: false, indent: 0))
            budget -= 1
        }
        return PopoverContent(search: search, rows: rows, footer: .hint("Shows commits that touch any checked path"))
    }

    private func foldersOfPaths(_ files: [String]) -> [(dir: String, files: [String])] {
        if let pathIndex, pathIndex.files == files { return pathIndex.folders }
        var byFolder: [String: [String]] = [:]
        for file in files {
            byFolder[file.lastIndex(of: "/").map { String(file[...$0]) } ?? "", default: []].append(file)
        }
        let folders = byFolder.keys.sorted().map { (dir: $0, files: byFolder[$0] ?? []) }
        pathIndex = (files, folders)
        return folders
    }

    private func fileRow(_ file: String, folder: String?, siblings: [String], folderOn: Bool, indent: CGFloat)
        -> PopoverRow
    {
        let name = folder.map { String(file.dropFirst($0.count)) } ?? file
        let on = folderOn || store.filters.paths.contains(file)
        return .check(
            title: name,
            icon: .file,
            indent: indent,
            state: on ? .all : .none,
            isOpen: nil,
            toggle: { [weak self] in self?.togglePath(file, folder: folder, siblings: siblings) },
            expand: {}
        )
    }

    /// Checks or unchecks a path; a file of a checked folder unchecks the folder and keeps its other files.
    private func togglePath(_ path: String, folder: String?, siblings: [String]) {
        var paths = store.filters.paths
        if path == folder {
            if paths.contains(path) {
                paths.removeAll { $0 == path }
            } else {
                paths.removeAll { siblings.contains($0) }
                paths.append(path)
            }
        } else if let folder, paths.contains(folder) {
            paths.removeAll { $0 == folder }
            paths += siblings.filter { $0 != path }
        } else if paths.contains(path) {
            paths.removeAll { $0 == path }
        } else {
            paths.append(path)
        }
        store.filters.paths = paths
    }

    // MARK: - Files of the commit

    /// The files of the selected commit: a click or Return opens Review on the commit at that file, the arrows
    /// only move, as in the Files tree.
    private func setUpFiles() {
        setUp(details.tree) { [weak self] path in self?.openFile(path) }
        details.onGroupTree = { [weak self] tree, index in
            self?.setUp(tree) { [weak self] path in
                // The first parent's group shows what the top's files do: the merge against that parent.
                let parents = self?.store.selectedParents ?? []
                let parent = index > 0 && index < parents.count ? parents[index].hash : nil
                self?.openFile(path, against: parent)
            }
        }
    }

    /// Sets up a tree of the commit's files: `open` opens a file on a click or Return.
    private func setUp(_ files: ChangedFilesTree, open: @escaping (String) -> Void) {
        files.selectsOnMove = false
        files.onSelect = open
        files.keymap = { [weak self] in self?.store.project?.app?.settings.keymap ?? [:] }
        files.menuEntries = { [weak self] scope in self?.fileMenu(scope) ?? [] }
        files.onTreeCommand = { [weak self] command, scope in self?.perform(command, scope) }
    }

    /// Copy path and Copy @path for agent, as in the other trees; the file may be gone since the commit,
    /// so there is no Reveal in Finder.
    private func fileMenu(_ scope: ReviewScope) -> [MenuEntry] {
        guard let (path, isFolder) = Self.row(of: scope), let root = store.project?.main.path else { return [] }
        let keymap = store.project?.app?.settings.keymap ?? [:]
        func item(_ command: TreeCommand, _ icon: Icon, hint: String) -> MenuEntry {
            let key = Keymap.keys(of: command, in: keymap)
            return .item(
                MenuItem(command.command.name, icon: icon, key: key, hint: hint) { [weak self] in
                    self?.perform(command, scope)
                }
            )
        }
        let reference = TreeActions.reference(path, isFolder: isFolder)
        return [
            item(.copyPath, .copy, hint: root.appending(path: path).path(percentEncoded: false)),
            item(.copyReference, .at, hint: "Copies \(reference) for an agent prompt"),
        ]
    }

    private func perform(_ command: TreeCommand, _ scope: ReviewScope) {
        guard let (path, isFolder) = Self.row(of: scope), let root = store.project?.main.path else { return }
        switch command {
        case .copyPath:
            let absolute = root.appending(path: path).path(percentEncoded: false)
            CopyNotice.copy(absolute, as: isFolder ? .folderPath : .path, in: window)
        case .copyReference:
            CopyNotice.copy(TreeActions.reference(path, isFolder: isFolder), as: .reference, in: window)
        case .reveal, .rename, .delete:
            break
        }
    }

    private static func row(of scope: ReviewScope) -> (path: String, isFolder: Bool)? {
        switch scope {
        case .file(let path): (path, false)
        case .folder(let path), .unversionedFolder(let path): (path, true)
        case .unversioned, .projectUnversioned, .project, .all: nil
        }
    }

    // MARK: - Actions

    /// Opens Review on the selected commit at `path`; a merge commit against `parent`, its first when `nil`.
    private func openFile(_ path: String, against parent: String? = nil) {
        guard let commit = store.selected, let project = store.project else { return }
        feature?.openInReview(project, commit: commit, path: store.repositoryPath(of: path, in: commit), parent: parent)
    }

    /// Open in Review of a commit row: its double-click, ↵ and menu.
    private func openInReview(_ commit: Commit) {
        guard let project = store.project else { return }
        feature?.openInReview(project, commit: commit)
    }

    /// The right-click menu of a commit row, which the click selected: Open in Review and Copy hash.
    private func showMenu(of commit: Commit) {
        guard let window else { return }
        let entries = Self.menuEntries(
            of: commit,
            open: { [weak self] in self?.openInReview(commit) },
            copyHash: { [weak window] in CopyNotice.copy(commit.hash, as: .hash, in: window) },
            cherryPick: store.store(of: commit.project).flatMap { repository in
                // The branches read are the selected commit's: of another one, they tell nothing of this one.
                let holdsIt = store.selectedHash == commit.hash && store.selectedBranches.contains("HEAD")
                return feature?.cherryPickItem(commit, in: repository, holdsIt: holdsIt)
            }
        )
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(window.mouseLocationOutsideOfEventStream))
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
        guard let project = store.project else { return }
        Task {
            await feature?.showCommit(
                project,
                request: CommitRequest(copy: project.main, allFiles: true, message: "Initial commit") { _ in }
            )
        }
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
        let treeWidth = isTreeHidden ? 0 : shownTreeWidth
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
        if !isTreeHidden { tree.resize(width: Self.treeScrollWidth(column: treeWidth)) }
        let barHeight = layoutBar(width: logWidth)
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

    /// Places Hide branches, the search, the chips, the count and Fetch and refresh in the bar; returns the bar's
    /// height.
    private func layoutBar(width: CGFloat) -> CGFloat {
        let chips = (projectChip.isHidden ? [] : [projectChip]) + [branchChip, userChip, dateChip, pathsChip]
        let frames = Self.filterBar(
            width: width,
            chips: chips.map(\.fittingWidth),
            count: count.stringValue.isEmpty ? nil : count.fittingWidth,
            toggle: TreeControlsMetrics.button,
            button: FetchRefreshButton.side
        )
        treeToggle.frame = frames.toggle ?? .zero
        search.frame = frames.search
        for (chip, frame) in zip(chips, frames.chips) { chip.frame = frame }
        if let line = frames.count {
            bar.place(count, x: line.minX, top: line.minY, height: line.height, width: line.width)
        }
        fetchButton.frame = frames.button ?? .zero
        return frames.height
    }

    /// Frames of the filter bar's parts in a log `width` wide, and the bar's height.
    struct FilterBarFrames: Equatable {
        /// Hide branches, first on the first line; `nil` without it.
        var toggle: NSRect?
        var search: NSRect
        var chips: [NSRect]
        /// The count of matching commits, flush right on its line, left of the button on the first; `nil` while no
        /// filter is set.
        var count: NSRect?
        /// Fetch and refresh, flush right on the first line; `nil` without one.
        var button: NSRect?
        var height: CGFloat
    }

    /// Lays out the filter bar as a wrapping row.
    ///
    /// The search gives up room down to its least width, then the chips and the count that still do not fit move to
    /// lines below, so none reaches the details. The toggle starts the first line, 4 before the search; the button
    /// keeps its right end, 8 from what stands before it.
    ///
    /// - Parameters:
    ///   - width: The log column's width.
    ///   - chips: The chips' fitting widths, in order.
    ///   - count: The count's fitting width, `nil` without a count.
    ///   - toggle: The side of Hide branches, `0` without it.
    ///   - button: The side of Fetch and refresh, `0` without it.
    /// - Returns: Frames in the bar's flipped coordinates and its height, 34 per line.
    static func filterBar(
        width: CGFloat,
        chips: [CGFloat],
        count: CGFloat?,
        toggle: CGFloat = 0,
        button: CGFloat = 0
    ) -> FilterBarFrames {
        typealias Dims = LogPanelMetrics
        let pad = DesignTokens.Space.s8
        let inner = max(0, width - pad * 2)
        // The first line starts after the toggle and ends before the button, each with its gap; it never wraps.
        let lead = toggle > 0 ? min(toggle + Dims.filterGap, inner) : 0
        let reserved = button > 0 ? min(button + Dims.countGap, max(0, inner - lead)) : 0
        let firstInner = inner - lead - reserved
        let searchLeast = min(Dims.searchMinimum, firstInner)
        // The line of each chip, then of the count, with the search at its least width on line 0.
        let items =
            chips.map { (width: min($0, inner), gap: Dims.filterGap) }
            + (count.map { [(width: min($0, inner), gap: Dims.countGap)] } ?? [])
        var lineOf: [Int] = []
        var line = 0
        var used = searchLeast
        for item in items {
            if used + item.gap + item.width > (line == 0 ? firstInner : inner) {
                line += 1
                used = item.width
            } else {
                used += item.gap + item.width
            }
            lineOf.append(line)
        }
        // The search takes back what its line has left, up to its widest.
        let firstLine = zip(items, lineOf).filter { $0.1 == 0 }.reduce(searchLeast) { $0 + $1.0.gap + $1.0.width }
        let searchWidth = min(Dims.searchMaximum, searchLeast + max(0, firstInner - firstLine))
        let margin = (Dims.filterBar - Dims.chipHeight) / 2
        let pitch = Dims.chipHeight + Dims.filterGap
        var frames = FilterBarFrames(
            toggle: toggle > 0
                ? NSRect(x: pad, y: (Dims.filterBar - toggle) / 2, width: toggle, height: toggle) : nil,
            search: NSRect(x: pad + lead, y: margin, width: searchWidth, height: Dims.searchHeight),
            chips: [],
            count: nil,
            button: button > 0
                ? NSRect(x: width - pad - button, y: (Dims.filterBar - button) / 2, width: button, height: button)
                : nil,
            height: Dims.filterBar + CGFloat(line) * pitch
        )
        var x = pad + lead + searchWidth
        for (index, item) in items.enumerated() {
            let isFirst = lineOf[index] > 0 && (index == 0 || lineOf[index - 1] != lineOf[index])
            x = isFirst ? pad : x + item.gap
            let y = margin + CGFloat(lineOf[index]) * pitch
            if index < chips.count {
                frames.chips.append(NSRect(x: x, y: y, width: item.width, height: Dims.chipHeight))
                x += item.width
            } else {
                let right = width - pad - (lineOf[index] == 0 ? reserved : 0)
                frames.count = NSRect(x: right - item.width, y: y, width: item.width, height: Dims.chipHeight)
            }
        }
        return frames
    }
}

extension GitLogPanel: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        store.filters.text = search.field.stringValue
    }

    /// Esc clears the search, and once it is empty leaves it.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if search.field.stringValue.isEmpty {
            window?.makeFirstResponder(nil)
        } else {
            search.field.stringValue = ""
            store.filters.text = ""
        }
        return true
    }
}

/// The branches column: Local and Remote, folders, branches; a click picks a branch, a double-click filters the log.
package final class BranchTree: FlippedView {
    struct Row: Equatable {
        var title: String
        var depth: Int
        var icon: GitIcon?
        /// The ref a double-click filters by.
        var ref: String?
        /// The project of a folder of several repositories the ref is of.
        var project: String?
        /// Text at the right end, muted: a project's current branch.
        var detail: String?
        /// A project of a folder of several: its name stands out.
        var isProject = false
        /// Local, Remote or a folder in them: a click folds it.
        ///
        /// Folders are keyed `Local/feature`, `Remote/origin`.
        var group: String?
        var isOpen = true
        /// The branch of a branch row, which the right click can make a favourite.
        var branch: BranchRef?
        var isFavourite = false
        /// The HEAD row on top: picked and filtered by as a branch, without a branch's menu.
        var isHead = false

        /// The HEAD row on top, which filters by `HEAD`.
        static func head(_ title: String) -> Row {
            var row = Row(title: title, depth: 0, icon: nil, ref: LogBranch.head)
            row.isHead = true
            return row
        }

        /// The branch of a branch row as the selection keeps it; `nil` for HEAD, groups, folders and projects.
        var key: BranchKey? {
            branch.map { BranchKey(project: project, ref: $0.fullName) }
        }
    }

    /// A click on a branch row or the HEAD row, with the ⇧ and ⌘ it was made with.
    var onClickBranch: ((Row, NSEvent.ModifierFlags) -> Void)?
    /// The second click of a double-click on a branch row or the HEAD row, made without ⇧ and ⌘; the first came as
    /// a click.
    var onDoubleClickBranch: ((Row) -> Void)?
    var onToggleGroup: ((String) -> Void)?
    /// A right click on a branch row.
    var onMenu: ((Row) -> Void)?
    private var views: [TreeRowView] = []
    private var width: CGFloat = 0
    private var shown: (rows: [Row], selection: BranchTreeSelection)?

    /// The branches of the rows shown, top to bottom: what a ⇧-click's range runs over.
    var shownBranches: [BranchKey] {
        shown?.rows.compactMap(\.key) ?? []
    }

    /// Left edges of the chevron slot and the icon of a row at `depth` in the branch tree.
    ///
    /// Every row keeps the slot, empty without a chevron, as the Files tree does: ★ main and the folders
    /// share one icon column, and a branch in a folder sits one step right of the folder's icon.
    static func columns(depth: Int) -> (chevron: CGFloat, icon: CGFloat) {
        let chevron = DesignTokens.Space.s8 + CGFloat(depth) * LogPanelMetrics.treeIndent
        return (chevron, chevron + LogPanelMetrics.treeIcon + DesignTokens.Space.s6)
    }

    /// The corners each row rounds: selected rows next to each other read as one block, rounded at its ends.
    static func selectionCorners(_ selected: [Bool]) -> [CACornerMask] {
        selected.indices.map { index in
            guard selected[index] else { return .all }
            var corners = CACornerMask.all
            if index > 0, selected[index - 1] { corners.subtract(.top) }
            if index < selected.count - 1, selected[index + 1] { corners.subtract(.bottom) }
            return corners
        }
    }

    func show(rows: [Row], selection: BranchTreeSelection) {
        // The panel renders on every key typed in its search; the branches rarely change.
        if let shown, shown.rows == rows, shown.selection == selection { return }
        shown = (rows, selection)
        views.forEach { $0.removeFromSuperview() }
        let picked = rows.map { row in
            row.isHead ? selection.isHeadPicked : row.key.map(selection.keys.contains) ?? false
        }
        let corners = Self.selectionCorners(picked)
        views = rows.indices.map { index in
            let row = rows[index]
            let view = TreeRowView(row: row, isSelected: picked[index], corners: corners[index])
            view.onPress = { [weak self] modifiers in
                if let group = row.group { self?.onToggleGroup?(group) }
                if row.key != nil || row.isHead { self?.onClickBranch?(row, modifiers) }
            }
            if row.branch != nil || row.isHead {
                view.onDoubleClick = { [weak self] in self?.onDoubleClickBranch?(row) }
            }
            if row.branch != nil {
                view.onMenu = { [weak self] in self?.onMenu?(row) }
            }
            addSubview(view)
            return view
        }
        resize(width: width)
    }

    func resize(width: CGFloat) {
        self.width = width
        for (index, view) in views.enumerated() {
            let inset = LogPanelMetrics.treeRowInset
            view.frame = NSRect(
                x: inset,
                y: CGFloat(index) * LogPanelMetrics.treeRow,
                width: max(0, width - inset * 2),
                height: LogPanelMetrics.treeRow
            )
        }
        setFrameSize(NSSize(width: width, height: CGFloat(views.count) * LogPanelMetrics.treeRow))
    }
}

/// The branches picked in the tree for Delete, apart from the Branch filter: a click picks one, a ⇧-click picks a
/// range and a ⌘-click adds or removes one, all without touching the log.
///
/// Kept as branches rather than rows: the rows are built again on every reload and every fold.
struct BranchTreeSelection: Equatable {
    private(set) var keys: Set<BranchKey> = []
    /// Where a ⇧-click's range starts: the branch last clicked or ⌘-clicked.
    private(set) var anchor: BranchKey?
    /// The HEAD row is picked, always alone: it is no branch to delete with others.
    private(set) var isHeadPicked = false

    /// A click or a right click on an unpicked branch: that branch alone.
    mutating func pick(_ key: BranchKey) {
        keys = [key]
        anchor = key
        isHeadPicked = false
    }

    /// A click on the HEAD row, with or without ⇧ and ⌘: that row alone.
    mutating func pickHead() {
        keys = []
        anchor = nil
        isHeadPicked = true
    }

    /// A ⇧-click: the branches shown from the anchor to `key`, both in; the anchor stays.
    ///
    /// With the anchor not shown, folded away or gone, `key` alone, which becomes the anchor.
    ///
    /// - Parameters:
    ///   - key: The branch ⇧-clicked.
    ///   - shown: The branches of the rows shown, top to bottom.
    mutating func extend(to key: BranchKey, shown: [BranchKey]) {
        guard let anchor, let from = shown.firstIndex(of: anchor), let to = shown.firstIndex(of: key) else {
            pick(key)
            return
        }
        keys = Set(shown[min(from, to)...max(from, to)])
    }

    /// A ⌘-click: adds `key`, or removes it when picked; it becomes the anchor either way.
    mutating func toggle(_ key: BranchKey) {
        if keys.remove(key) == nil { keys.insert(key) }
        anchor = key
        isHeadPicked = false
    }

    /// Drops the branches no longer in the repositories, after a reload.
    mutating func keep(only existing: Set<BranchKey>) {
        keys.formIntersection(existing)
        if let anchor, !existing.contains(anchor) { self.anchor = nil }
    }
}

/// A row of the branches column: `☆ main`, `▾ Local`, `📁 origin`.
///
/// A favourite's icon is a lit star; the right click adds or removes it.
private final class TreeRowView: ClickableSurface {
    /// A click, with the ⇧ and ⌘ it was made with.
    var onPress: ((NSEvent.ModifierFlags) -> Void)? {
        didSet { onClick = onPress.map { press in { press([]) } } }
    }
    /// The second click of a double-click made without ⇧ and ⌘; without it, every click is a press.
    var onDoubleClick: (() -> Void)?
    /// A right click, or a ⌃-click.
    var onMenu: (() -> Void)?
    private let row: BranchTree.Row
    private let chevron: IconView?
    private let icon: GitIconView?
    private let title: TextLabel
    private let detail: TextLabel?
    /// The ⌃-click opened the menu; its mouse-up must not count as a click.
    private var isMenuClick = false
    private let isSelected: Bool
    /// The pointer is over the row: a fainter fill than the selected rows'.
    private var isHovered = false {
        didSet { restyle() }
    }
    private var hoverArea: NSTrackingArea?

    init(row: BranchTree.Row, isSelected: Bool, corners: CACornerMask) {
        self.isSelected = isSelected
        self.row = row
        chevron =
            row.group == nil
            ? nil
            : IconView(
                row.isOpen ? .chevronDown : .chevronRight,
                size: LogPanelMetrics.treeChevron,
                color: Theme.Color.textMuted
            )
        icon = row.icon.map { GitIconView($0, color: Theme.Color.textMuted) }
        let color =
            isSelected || row.isProject || row.isHead
            ? Theme.Color.textPrimary : Theme.Color.textBody
        title = TextLabel(row.title, style: DesignTokens.Text.small, color: color)
        if row.isProject { title.font = DesignTokens.Text.title.resized(to: DesignTokens.Text.small.size) }
        detail = row.detail.map { TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted) }
        super.init(
            background: isSelected ? Theme.Color.surfaceSelected : nil,
            cornerRadius: DesignTokens.Radius.sm
        )
        roundedCorners = corners
        if let chevron { addSubview(chevron) }
        if let icon { addSubview(icon) }
        addSubview(title)
        if let detail { addSubview(detail) }
        showStar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The icon of a branch as the branch menu marks it: the tag of the current branch, a filled star
    /// of a favourite, both together, else the branch in the remote purple.
    private func showStar() {
        guard let icon, let branch = row.branch else { return }
        icon.fill = nil
        icon.color = Theme.Color.accentText
        switch (row.isFavourite, branch.isCurrent) {
        case (true, true):
            // Solid, as the shared icon set draws it.
            icon.icon = .currentBranchFavourite
            icon.fill = Theme.Color.accentText
        case (true, false):
            icon.icon = .star
            icon.fill = Theme.Color.accentText
        case (false, true):
            icon.icon = .currentBranch
        case (false, false):
            icon.icon = row.icon ?? .branch
            icon.color = Theme.Color.statusRemote
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverArea = area
        isHovered = isMouseInside
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    private func restyle() {
        background = isSelected ? Theme.Color.surfaceSelected : (isHovered ? Theme.Color.surfaceSelectedInactive : nil)
    }

    // ⌃-click is the Mac's right click: open the menu on the way down and swallow the mouse-up.
    override func mouseDown(with event: NSEvent) {
        isMenuClick = event.modifierFlags.contains(.control) && onMenu != nil
        if isMenuClick { onMenu?() }
    }

    override func mouseUp(with event: NSEvent) {
        if isMenuClick {
            isMenuClick = false
            return
        }
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.clickCount == 2, event.modifierFlags.isDisjoint(with: [.shift, .command]), let onDoubleClick {
            onDoubleClick()
        } else {
            onPress?(event.modifierFlags)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let onMenu { onMenu() } else { super.rightMouseDown(with: event) }
    }

    override func layout() {
        super.layout()
        typealias Dims = LogPanelMetrics
        // The columns count from the tree's edge; the row stands in from it.
        let edge = BranchTree.columns(depth: row.depth)
        let columns = (chevron: edge.chevron - Dims.treeRowInset, icon: edge.icon - Dims.treeRowInset)
        let size = Dims.treeIcon
        if let chevron {
            let side = Dims.treeChevron
            chevron.frame = NSRect(
                x: columns.chevron + (size - side) / 2,
                y: (bounds.height - side) / 2,
                width: side,
                height: side
            )
        }
        var x = columns.icon
        if let icon {
            icon.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
            x += size + DesignTokens.Space.s6
        }
        var right = bounds.width - DesignTokens.Space.s8
        if let detail {
            // The name keeps half the row; the branch gives way first.
            let width = min(detail.fittingWidth, max(0, (right - x) / 2))
            place(detail, x: right - width, height: bounds.height, width: width)
            right -= width + DesignTokens.Space.s6
        }
        place(title, x: x, height: bounds.height, width: max(0, right - x))
        removeAllToolTips()
        if row.ref != nil { addToolTip(bounds, owner: self, userData: nil) }
    }
}

extension TreeRowView: NSViewToolTipOwner {
    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard let ref = row.ref else { return "" }
        return row.project.map { "Double-click to show commits of \(ref) in \($0)" }
            ?? "Double-click to show commits of \(ref)"
    }
}

/// The selected commit: its files on top, its message below, each block scrolling by itself; the edge between
/// them drags.
private final class CommitDetails: FlippedView {
    /// The files as a tree, the same as Review's CHANGED FILES.
    var tree: ChangedFilesTree { files.tree }
    /// Sets up the tree of a parent's group of a merge commit, by the parent's place among the commit's parents.
    var onGroupTree: ((ChangedFilesTree, Int) -> Void)? {
        get { files.onGroupTree }
        set { files.onGroupTree = newValue }
    }
    /// The edge between the files and the message; the panel drags it and keeps the share.
    let handle = DividerHandle(.vertical)
    /// Share of the height the files take, `nil` for the default; the layout keeps it in limits.
    var filesShare: Double? {
        didSet { if filesShare != oldValue { needsLayout = true } }
    }
    /// Height the files take at the last layout, the divider under them included.
    private(set) var filesHeight: CGFloat = 0
    private let files = CommitFilesView()
    private let filesScroll = ChromeScrollView()
    /// Draws the divider under the files.
    private let filesEdge = Surface()
    private let filesLabel = TextLabel("", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    /// Expand all and Collapse all at the end of the FILES line.
    private let controls = TreeControls(locates: false)
    private let message = CommitMessageView()
    private let messageScroll = ChromeScrollView()
    private var shown: Shown?
    /// True once Show all listed every branch of the shown commit.
    private var showsAllBranches = false

    private struct Shown: Equatable {
        var commit: Commit?
        var files: [GitFileEntry]
        var parents: [MergeParentFiles]
        var mergeLine: String?
        var body: String
        var branches: [String]
    }
    /// The folds of the top tree, for Expand all and Collapse all with the groups'.
    private var topFolds = TreeFolds(canExpand: false, canCollapse: false)

    override init(frame: NSRect) {
        super.init(frame: frame)
        filesEdge.dividers = [.bottom]
        for scroll in [filesScroll, messageScroll] {
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
        }
        filesScroll.documentView = files
        messageScroll.documentView = message
        [filesEdge, filesLabel, controls, filesScroll, messageScroll, handle].forEach(addSubview)
        controls.onExpandAll = { [weak self] in self?.files.expandAll() }
        controls.onCollapseAll = { [weak self] in self?.files.collapseAll() }
        tree.onFoldsChange = { [weak self] folds in
            self?.topFolds = folds
            self?.updateControls()
        }
        files.onGroupsChange = { [weak self] in self?.updateControls() }
        message.branches.onShowAll = { [weak self] in
            guard let self, let shown else { return }
            showsAllBranches = true
            message.show(
                commit: shown.commit,
                mergeLine: shown.mergeLine,
                body: shown.body,
                branches: shown.branches,
                showsAll: true
            )
            needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the selected commit; a merge commit's `files` are those it changed against every parent, `parents` its
    /// groups under them.
    func show(
        commit: Commit?,
        files: [GitFileEntry],
        parents: [MergeParentFiles] = [],
        mergeLine: String? = nil,
        body: String,
        branches: [String]
    ) {
        isHidden = commit == nil
        let next = Shown(
            commit: commit,
            files: files,
            parents: parents,
            mergeLine: mergeLine,
            body: body,
            branches: branches
        )
        guard shown != next else { return }
        let otherCommit = shown?.commit?.hash != commit?.hash
        shown = next
        guard commit != nil else { return }
        if otherCommit {
            showsAllBranches = false
            for scroll in [filesScroll, messageScroll] { scroll.documentView?.scroll(.zero) }
        }
        // A clean merge has none of its own above its groups: `0 FILES` would read as no files at all.
        filesLabel.stringValue =
            files.isEmpty && !parents.isEmpty ? "FILES" : files.count == 1 ? "1 FILE" : "\(files.count) FILES"
        // Every folder opens again for another commit, and every group closes: the folds are not kept.
        let rows: [ReviewFile] = files.map { parents.isEmpty ? ReviewFile($0) : ReviewFile(uncounted: $0) }
        tree.show(rows, selected: nil, resetFolds: otherCommit)
        self.files.show(parents, resetFolds: otherCommit)
        message.show(
            commit: commit,
            mergeLine: mergeLine,
            body: body,
            branches: branches,
            showsAll: showsAllBranches
        )
        updateControls()
        needsLayout = true
    }

    /// Expand all has a closed folder or group to open, Collapse all an open one to close.
    private func updateControls() {
        let groups = files.groups
        controls.update(
            TreeFolds(
                canExpand: topFolds.canExpand || groups.contains { !$0.isOpen },
                canCollapse: topFolds.canCollapse || groups.contains { $0.isOpen }
            )
        )
    }

    override func layout() {
        super.layout()
        typealias Dims = LogPanelMetrics
        let width = bounds.width
        filesHeight = PanelLimits.gitCommitFiles(share: filesShare, height: bounds.height)
        filesEdge.frame = NSRect(x: 0, y: 0, width: width, height: filesHeight)
        let x = Dims.detailsPadding.width
        let inner = max(0, width - x * 2)
        let controlsWidth = controls.width
        let header = Dims.filesHeader
        place(filesLabel, x: x, top: Dims.filesHeaderTop, height: header, width: max(0, inner - controlsWidth))
        let controlsHeight = TreeControlsMetrics.button
        controls.frame = NSRect(
            x: x + inner - controlsWidth,
            y: Dims.filesHeaderTop + (header - controlsHeight) / 2,
            width: controlsWidth,
            height: controlsHeight
        )
        let scrollTop = Dims.filesHeaderTop + header + Dims.filesHeaderBottom
        // The divider takes the files' last point.
        filesScroll.frame = NSRect(x: 0, y: scrollTop, width: width, height: max(0, filesHeight - 1 - scrollTop))
        files.resize(width: filesScroll.contentSize.width)
        let thickness = Metrics.resizeHandleThickness
        handle.frame = NSRect(x: 0, y: filesHeight - (thickness + 1) / 2, width: width, height: thickness)
        messageScroll.frame = NSRect(x: 0, y: filesHeight, width: width, height: max(0, bounds.height - filesHeight))
        message.resize(width: messageScroll.contentSize.width)
    }
}

/// The files of a commit as a tree whose chevrons line up with FILES above, as under CHANGED FILES; under a merge
/// commit's own files, a group per parent.
private final class CommitFilesView: FlippedView {
    let tree = ChangedFilesTree()
    private(set) var groups: [MergeParentGroupView] = []
    /// Sets up the tree of a new group, by its parent's place among the commit's parents.
    var onGroupTree: ((ChangedFilesTree, Int) -> Void)?
    /// A group opened or closed.
    var onGroupsChange: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(tree)
        tree.onResize = { [weak self] in
            guard let self else { return }
            self.resize(width: self.frame.width)
        }
    }

    /// Shows the groups of a merge commit's parents, none for another commit.
    func show(_ parents: [MergeParentFiles], resetFolds: Bool) {
        while groups.count > parents.count { groups.removeLast().removeFromSuperview() }
        while groups.count < parents.count {
            let group = MergeParentGroupView()
            let index = groups.count
            onGroupTree?(group.tree, index)
            group.onResize = { [weak self] in
                guard let self else { return }
                resize(width: frame.width)
                onGroupsChange?()
            }
            groups.append(group)
            addSubview(group)
        }
        for (group, parent) in zip(groups, parents) {
            group.show(parent, resetFolds: resetFolds || group.parent?.hash != parent.hash)
        }
        resize(width: frame.width)
    }

    /// Opens every folder and every group.
    func expandAll() {
        tree.expandAll()
        for group in groups {
            group.isOpen = true
            group.tree.expandAll()
        }
    }

    /// Closes every folder and every group.
    func collapseAll() {
        tree.collapseAll()
        for group in groups {
            group.tree.collapseAll()
            group.isOpen = false
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func resize(width: CGFloat) {
        typealias Dims = LogPanelMetrics
        // The rows pad themselves.
        let x = Dims.detailsPadding.width - ReviewMetrics.fileRowPadding
        let inner = max(0, width - x - DesignTokens.Space.s6)
        tree.resize(width: inner)
        tree.setFrameOrigin(NSPoint(x: x, y: 0))
        var y = tree.frame.height
        for group in groups {
            group.resize(width: inner)
            group.setFrameOrigin(NSPoint(x: x, y: y))
            y += group.frame.height + ReviewMetrics.fileRowGap
        }
        setFrameSize(NSSize(width: width, height: y + Dims.filesBottom))
    }
}

/// The message of a commit and where it stands: subject, blank line and body; hash, author, email and date;
/// the branches that hold it.
private final class CommitMessageView: FlippedView {
    let branches = CommitBranchesLine()
    private let text = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
    /// `Merge of feature/login · merged cleanly` under a merge commit's message.
    private let mergeLine = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let meta = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted).wraps()

    override init(frame: NSRect) {
        super.init(frame: frame)
        [text, mergeLine, meta, branches].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(commit: Commit?, mergeLine line: String?, body: String, branches names: [String], showsAll: Bool) {
        guard let commit else { return }
        text.attributedStringValue = Self.message(subject: commit.subject, body: body)
        mergeLine.stringValue = line ?? ""
        mergeLine.isHidden = line == nil
        meta.attributedStringValue = Self.meta(of: commit)
        branches.isHidden = names.isEmpty
        branches.show(names, all: showsAll)
        resize(width: frame.width)
    }

    func resize(width: CGFloat) {
        typealias Dims = LogPanelMetrics
        let x = Dims.detailsPadding.width
        let inner = max(0, width - x * 2)
        var y = Dims.messageTop
        let textHeight = max(DesignTokens.Text.body.lineHeight, text.fittingHeight(width: inner))
        text.frame = NSRect(x: x, y: y, width: inner, height: textHeight)
        y += textHeight + Dims.detailsGap
        if !mergeLine.isHidden {
            let lineHeight = max(DesignTokens.Text.small.lineHeight, mergeLine.fittingHeight(width: inner))
            mergeLine.frame = NSRect(x: x, y: y, width: inner, height: lineHeight)
            y += lineHeight + Dims.detailsGap
        }
        let metaHeight = max(DesignTokens.Text.monoSmall.lineHeight, meta.fittingHeight(width: inner))
        meta.frame = NSRect(x: x, y: y, width: inner, height: metaHeight)
        y += metaHeight
        if !branches.isHidden {
            y += Dims.detailsGap
            let branchesHeight = branches.fit(width: inner)
            branches.frame = NSRect(x: x, y: y, width: inner, height: branchesHeight)
            y += branchesHeight
        }
        setFrameSize(NSSize(width: width, height: y + Dims.detailsPadding.height))
    }

    /// The subject in the strong weight, then the body after a blank line.
    private static func message(subject: String, body: String) -> NSAttributedString {
        let style = DesignTokens.Text.body
        let paragraph = lines(style)
        let text = NSMutableAttributedString(
            string: subject,
            attributes: [
                .font: DesignTokens.Text.title.resized(to: style.size),
                .foregroundColor: Theme.Color.textPrimary.nsColor,
                .paragraphStyle: paragraph,
            ]
        )
        if !body.isEmpty {
            text.append(
                NSAttributedString(
                    string: "\n\n" + body,
                    attributes: [
                        .font: style.nsFont, .foregroundColor: Theme.Color.textBody.nsColor, .paragraphStyle: paragraph,
                    ]
                )
            )
        }
        return text
    }

    /// `5500080 Novak.J <alice@example.com> on 26.10.26 at 12:00`; the email and the date wrap whole.
    private static func meta(of commit: Commit) -> NSAttributedString {
        let font = DesignTokens.Text.monoSmall.nsFont
        let text = NSMutableAttributedString(
            attributedString: GitFormat.text(GitText.short(commit.hash), font, Theme.Color.statusWaiting)
        )
        text.append(GitFormat.text(" \(commit.author)", font, Theme.Color.textBody))
        if let project = commit.project { text.append(GitFormat.text(" · \(project)", font, Theme.Color.textMuted)) }
        if !commit.email.isEmpty { text.append(GitFormat.text(" <\(commit.email)>", font, Theme.Color.textMuted)) }
        let date = ("on " + GitFormat.dayAndTime(commit.date)).replacingOccurrences(of: " ", with: "\u{A0}")
        text.append(GitFormat.text(" " + date, font, Theme.Color.textMuted))
        text.addAttribute(
            .paragraphStyle,
            value: lines(DesignTokens.Text.monoSmall),
            range: NSRange(location: 0, length: text.length)
        )
        return text
    }

    /// Word-wrapped lines of the style's height.
    fileprivate static func lines(_ style: TextStyle) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = style.lineHeight
        paragraph.maximumLineHeight = style.lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        return paragraph
    }
}

/// `In 7 branches: HEAD, main, feature, origin/main, … Show all`, wrapped to the column; Show all lists every
/// branch in place.
///
/// Drawn with its own layout manager, so Show all can follow the last name on its line and be clicked there.
private final class CommitBranchesLine: FlippedView {
    /// Called on a click on Show all.
    var onShowAll: (() -> Void)?
    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer()
    /// The characters of Show all, `nil` while every branch is listed.
    private var linkRange: NSRange?
    /// Where Show all is drawn, in the view's coordinates.
    private var linkRect: NSRect?

    /// Branches listed before the rest hide behind Show all.
    private static let shownBeforeShowAll = 4
    /// More branches than this hide behind Show all.
    private static let listedWhole = 5

    override init(frame: NSRect) {
        super.init(frame: frame)
        // A label's cell insets its text by 2, so the line starts where the message and the meta above start.
        container.lineFragmentPadding = 2
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ names: [String], all: Bool) {
        let style = DesignTokens.Text.small
        let font = style.nsFont
        let cut = !all && names.count > Self.listedWhole
        let listed = cut ? Array(names.prefix(Self.shownBeforeShowAll)) : names
        let text = NSMutableAttributedString()
        let count = names.count == 1 ? "1 branch" : "\(names.count) branches"
        text.append(GitFormat.text("In \(count): ", font, Theme.Color.textMuted))
        text.append(GitFormat.text(listed.joined(separator: ", "), font, Theme.Color.textBody))
        linkRange = nil
        if cut {
            text.append(GitFormat.text(", … ", font, Theme.Color.textMuted))
            // One word, so it never breaks across lines.
            let link = "Show\u{A0}all"
            linkRange = NSRange(location: text.length, length: (link as NSString).length)
            text.append(GitFormat.text(link, font, Theme.Color.accentText))
        }
        text.addAttribute(
            .paragraphStyle,
            value: CommitMessageView.lines(style),
            range: NSRange(location: 0, length: text.length)
        )
        storage.setAttributedString(text)
        setAccessibilityValue(text.string.replacingOccurrences(of: "\u{A0}", with: " "))
        setAccessibilityCustomActions(
            cut ? [NSAccessibilityCustomAction(name: "Show all") { [weak self] in self?.showAll() ?? false }] : nil
        )
        needsDisplay = true
    }

    /// Lays the text out `width` wide; returns its height.
    func fit(width: CGFloat) -> CGFloat {
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        linkRect = linkRange.map {
            let glyphs = layoutManager.glyphRange(forCharacterRange: $0, actualCharacterRange: nil)
            return layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        return ceil(layoutManager.usedRect(for: container).height)
    }

    override func draw(_ dirtyRect: NSRect) {
        layoutManager.drawGlyphs(forGlyphRange: layoutManager.glyphRange(for: container), at: .zero)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let linkRect { addCursorRect(linkRect, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let linkRect, linkRect.contains(point) else { return super.mouseDown(with: event) }
        _ = showAll()
    }

    private func showAll() -> Bool {
        guard linkRange != nil else { return false }
        onShowAll?()
        return true
    }
}

extension ReviewFile {
    /// The entry of a commit's file for the tree; binary files have no counts.
    fileprivate init(_ entry: GitFileEntry) {
        self.init(
            path: entry.path,
            oldPath: entry.oldPath,
            kind: entry.kind,
            additions: entry.additions ?? 0,
            deletions: entry.deletions ?? 0,
            unreadable: entry.additions == nil ? .binary : nil
        )
    }

    /// The entry of a merge commit's own file, with nothing in place of its counts: git counts a combined diff
    /// against the first parent only, so they would not be the merge's own lines.
    fileprivate init(uncounted entry: GitFileEntry) {
        // Text whose lines are not counted shows nothing where the counts go.
        self.init(
            path: entry.path,
            oldPath: entry.oldPath,
            kind: entry.kind,
            additions: 0,
            deletions: 0,
            unreadable: .notUTF8
        )
    }
}
