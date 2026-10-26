import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Git log panel.
private enum LogPanelMetrics {
    /// Branches 200 wide, details 260 by default (see `PanelLimits.gitColumns`); the log takes the rest.
    static let treePadding: CGFloat = 6
    static let treeRow: CGFloat = 24
    static let treeIndent: CGFloat = 16
    static let treeIcon: CGFloat = 13
    static let treeChevron: CGFloat = 10
    /// The filter bar: 34 tall per line, `padding: 0 8px`, chips 4 apart both ways, text field 110 to 220 wide.
    static let filterBar: CGFloat = 34
    static let filterGap: CGFloat = 4
    /// Least room between the last chip and the count of matching commits.
    static let countGap: CGFloat = 8
    static let searchMinimum: CGFloat = 110
    static let searchMaximum: CGFloat = 220
    static let searchHeight: CGFloat = 26
    static let searchIcon: CGFloat = 12
    static let chipHeight: CGFloat = 26
    static let tableTop: CGFloat = 2
    /// The "No commits match" row: 40 tall, `padding: 0 16px`.
    static let emptyRow: CGFloat = 40
    /// Details: `padding: 12px 14px`, 10 between parts.
    static let detailsPadding = NSSize(width: 14, height: 12)
    static let detailsGap: CGFloat = 10
    static let subjectLine: CGFloat = 18
    static let metaLine: CGFloat = 16
    static let filesLabelTop: CGFloat = 4
    /// Paths rows shown at once; typing finds the others.
    static let pathRowsLimit = 400
}

/// The Git log panel ⌘9: branches, the log with its graph and filters, and the selected commit.
final class GitLogPanel: FlippedView {
    private let store: GitLogStore
    private let diff: CommitDiffStore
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
    private let branchChip = FilterChip(name: "Branch")
    private let userChip = FilterChip(name: "User")
    private let dateChip = FilterChip(name: "Date")
    private let pathsChip = FilterChip(name: "Paths")
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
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
    private let detailsScroll = ChromeScrollView()
    private let empty: EmptyStateView
    private var openChip: FilterChip?
    private var popover: FilterPopover?
    private var rangeOpen = false
    private var openDirs: Set<String> = []
    /// Tracked files by folder, folders sorted, for the list they were grouped from: the Paths
    /// popover filters them on every key, and grouping thousands of files each time held it up.
    private var pathIndex: (files: [String], folders: [(dir: String, files: [String])])?
    /// Branch tree groups the user opened (true) or closed (false); the others keep their default.
    private var folds: [String: Bool] = [:]
    private var loop: ObservationLoop?
    private var sizeLoop: ObservationLoop?
    private var gitSignature: String?
    /// The bar of a merge or rebase stopped in the main checkout, under the panel's header.
    private let operationBar = OperationBar()
    /// True while the bar's Abort, Skip or Continue runs.
    private var isFinishingOperation = false
    private weak var project: ProjectStore?
    private let treeHandle = DividerHandle(.horizontal)
    private let detailsHandle = DividerHandle(.horizontal)
    /// Widths of the columns when the current drag began.
    private var dragStart: CGFloat = 0
    /// Widths the user dragged the columns to, `nil` for the default; the layout keeps them in limits.
    ///
    /// Come from the app state, and from the edge itself while it is dragged.
    private var wantedTreeWidth: Double?
    private var wantedDetailsWidth: Double?

    init(store: GitLogStore, diff: CommitDiffStore, project: ProjectStore, feature: GitFeature) {
        self.store = store
        self.project = project
        self.diff = diff
        self.feature = feature
        let commit = ChromeButton("Commit…", style: .link)
        commit.textFont = Typography.row
        empty = EmptyStateView(
            title: "No commits yet",
            message: "The log starts with your first commit.",
            actions: [commit]
        )
        super.init(frame: .zero)
        commit.onPress = { [weak self] in self?.commitFirst() }
        setUp()
        wantedTreeWidth = project.app?.gitTreeWidth
        wantedDetailsWidth = project.app?.gitDetailsWidth
        loop = ObservationLoop { [weak self] in self?.render() }
        // Apart from `render`: the widths change alone, when a drag in any window ends.
        sizeLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            wantedTreeWidth = self.project?.app?.gitTreeWidth
            wantedDetailsWidth = self.project?.app?.gitDetailsWidth
            needsLayout = true
        }
        Task { await store.reload() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setUp() {
        for scroll in [treeScroll, tableScroll, detailsScroll] {
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
        }
        tableScroll.hasHorizontalScroller = true
        treeScroll.documentView = tree
        // Names that do not fit truncate; the column never scrolls sideways.
        treeScroll.tracksContentWidth = true
        tableScroll.documentView = table
        detailsScroll.documentView = details
        detailsScroll.tracksContentWidth = true
        tree.onPick = { [weak self] ref in self?.toggleBranch(ref) }
        tree.onToggleFavourite = { [weak self] branch in self?.project?.toggleFavourite(branch) }
        tree.onMenu = { [weak self] branch in self?.showMenu(of: branch) }
        tree.onToggleGroup = { [weak self] group in
            guard let self else { return }
            self.folds[group] = !self.isOpen(group)
            self.render()
        }
        table.onSelect = { [weak self] hash in self?.store.select(hash) }
        setUpFiles()
        bar.dividers = [.bottom]
        search.field.delegate = self
        for chip in [branchChip, userChip, dateChip, pathsChip] {
            chip.onClick = { [weak self, weak chip] in
                guard let self, let chip else { return }
                self.toggle(chip)
            }
            bar.addSubview(chip)
        }
        branchChip.onClear = { [weak self] in self?.store.filters.branch = nil }
        userChip.onClear = { [weak self] in self?.store.filters.author = nil }
        dateChip.onClear = { [weak self] in self?.store.filters.date = nil }
        pathsChip.onClear = { [weak self] in self?.store.filters.paths = [] }
        bar.addSubview(search)
        bar.addSubview(count)
        clearFilters.textFont = DesignTokens.Text.small.nsFont
        clearFilters.onPress = { [weak self] in self?.store.clearFilters() }
        noMatch.addSubview(noMatchText)
        noMatch.addSubview(clearFilters)
        [treeScroll, bar, tableScroll, noMatch, detailsScroll, empty, operationBar].forEach(addSubview)
        operationBar.onAbort = { [weak self] in self?.countChangesThenAsk(.abort) }
        operationBar.onSkip = { [weak self] in self?.countChangesThenAsk(.skip) }
        operationBar.onContinue = { [weak self] in
            guard let self, let operation = project?.inProgress else { return }
            finishOperation { await $0.continueOperation(operation) }
        }
        let treeEdge = Surface()
        treeEdge.dividers = [.right]
        treeEdge.identifier = NSUserInterfaceItemIdentifier("treeEdge")
        let detailsEdge = Surface()
        detailsEdge.dividers = [.left]
        detailsEdge.identifier = NSUserInterfaceItemIdentifier("detailsEdge")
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

    // MARK: - Render

    private func render() {
        reloadWhenGitMoved()
        let hasCommits = store.hasCommits
        empty.isHidden = hasCommits
        treeHandle.isHidden = !hasCommits
        detailsHandle.isHidden = !hasCommits
        [treeScroll, bar, tableScroll, detailsScroll].forEach { $0.isHidden = !hasCommits }
        subviews.filter { $0.identifier != nil }.forEach { $0.isHidden = !hasCommits }
        let operation = hasCommits ? project?.inProgress : nil
        if let operation { operationBar.show(operation, isBusy: isFinishingOperation) }
        operationBar.isHidden = operation == nil
        let filters = store.filters
        tree.show(rows: treeRows(), selected: filters.branch)
        branchChip.show(value: filters.branch, isOpen: openChip === branchChip)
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
        table.show(commits: store.commits, graph: store.graph, remotes: store.remotes, selected: store.selectedHash)
        noMatch.isHidden = !hasCommits || !store.commits.isEmpty || store.isLoading
        noMatchText.stringValue = filters.isActive ? "No commits match these filters" : (store.error ?? "No commits")
        clearFilters.isHidden = !filters.isActive
        let current = diff.commit?.hash == store.selectedHash ? diff.path : nil
        details.show(commit: store.selected, files: store.selectedFiles, current: current)
        // Read here so the files arriving after the Paths popover opened redraw it.
        _ = store.trackedFiles
        popover?.rebuild()
        needsLayout = true
    }

    /// Reads the log again when the branch, its counts or the changes move, as after a commit or a fetch.
    private func reloadWhenGitMoved() {
        guard let project = store.project else { return }
        let signature =
            "\(project.main.branch ?? "")|\(project.ahead)|\(project.behind)|\(project.uncommittedCount)|\(project.repository)"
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
    /// Remote and the other folders of Local start closed; a remote's folder opens with Remote.
    private func isOpenByDefault(_ group: String) -> Bool {
        if group == "Local" { return true }
        if group == "Remote" { return false }
        guard group.hasPrefix("Local/") else { return true }
        let folder = group.dropFirst("Local/".count) + "/"
        return store.refs.contains { $0.kind == .local && $0.isCurrent && $0.name.hasPrefix(folder) }
    }

    private func treeRows() -> [BranchTree.Row] {
        let refs = store.refs
        var rows = [BranchTree.Row(title: "HEAD (current branch)", depth: 0, icon: nil, ref: nil)]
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
    private func folderRows(_ branches: [BranchRef], depth: Int) -> [BranchTree.Row] {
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
                rows.append(branchRow(leaf, title: leaf.name, depth: depth))
                continue
            }
            let key = "Local/\(item.name)"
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
                rows.append(
                    branchRow(branch, title: String(branch.name.dropFirst(item.name.count + 1)), depth: depth + 1)
                )
            }
        }
        return rows
    }

    private func branchRow(_ branch: BranchRef, title: String, depth: Int) -> BranchTree.Row {
        var row = BranchTree.Row(title: title, depth: depth, icon: .branch, ref: branch.name)
        row.branch = branch
        row.isFavourite = project?.isFavourite(branch) ?? false
        return row
    }

    /// The right-click menu of a branch row: Add to or Remove from favourites.
    private func showMenu(of branch: BranchRef) {
        guard let project, let window else { return }
        let menu = PopupMenu([.item(GitFeature.favouriteItem(project, ref: branch))], width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(window.mouseLocationOutsideOfEventStream))
    }

    private func toggleBranch(_ ref: String) {
        store.filters.branch = store.filters.branch == ref ? nil : ref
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
        case branchChip: branchContent(query)
        case userChip: userContent(query)
        case dateChip: dateContent()
        default: pathContent(query)
        }
    }

    private func matches(_ text: String, _ query: String) -> Bool {
        query.isEmpty || text.localizedCaseInsensitiveContains(query)
    }

    private func branchContent(_ query: String) -> PopoverContent {
        let current = store.filters.branch
        var rows: [PopoverRow] = [
            .option(
                title: "All branches",
                icon: .list,
                iconColor: Theme.Color.textMuted,
                note: nil,
                isOn: current == nil
            ) { [weak self] in
                self?.store.filters.branch = nil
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
                        icon: kind == .tag ? .tag : (favourite ? .star : .branch),
                        iconColor: favourite ? Theme.Color.accentText : Theme.Color.statusRemote,
                        note: ref.isCurrent ? "HEAD" : nil,
                        isOn: current == ref.name
                    ) { [weak self] in self?.store.filters.branch = ref.name }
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

    /// The files of the selected commit: a click or Return opens the file's diff in a tab, the arrows only
    /// move, as in the Files tree.
    private func setUpFiles() {
        let files = details.tree
        files.selectsOnMove = false
        files.onSelect = { [weak self] path in self?.openFile(path) }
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
        case .unversioned, .all: nil
        }
    }

    // MARK: - Actions

    private func openFile(_ path: String) {
        guard let commit = store.selected, let project = store.project else { return }
        feature?.openDiff(project, commit: commit, path: path)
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
        let (treeWidth, detailsWidth) = columnWidths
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
        for edge in subviews where edge.identifier != nil {
            edge.frame =
                edge.identifier?.rawValue == "treeEdge"
                ? NSRect(x: 0, y: top, width: treeWidth, height: height)
                : NSRect(x: bounds.width - detailsWidth, y: top, width: detailsWidth, height: height)
        }
        treeScroll.frame = NSRect(
            x: 0,
            y: top + Dims.treePadding,
            width: treeWidth - 1,
            height: height - Dims.treePadding * 2
        )
        tree.resize(width: treeScroll.contentSize.width)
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
        detailsScroll.frame = NSRect(
            x: bounds.width - detailsWidth + 1,
            y: top,
            width: detailsWidth - 1,
            height: height
        )
        details.resize(width: detailsScroll.contentSize.width)
    }

    /// Places the search, the chips and the count in the bar; returns the bar's height.
    private func layoutBar(width: CGFloat) -> CGFloat {
        let chips = [branchChip, userChip, dateChip, pathsChip]
        let frames = Self.filterBar(
            width: width,
            chips: chips.map(\.fittingWidth),
            count: count.stringValue.isEmpty ? nil : count.fittingWidth
        )
        search.frame = frames.search
        for (chip, frame) in zip(chips, frames.chips) { chip.frame = frame }
        if let line = frames.count {
            bar.place(count, x: line.minX, top: line.minY, height: line.height, width: line.width)
        }
        return frames.height
    }

    /// Frames of the filter bar's parts in a log `width` wide, and the bar's height.
    struct FilterBarFrames: Equatable {
        var search: NSRect
        var chips: [NSRect]
        /// The count of matching commits, flush right on its line; `nil` while no filter is set.
        var count: NSRect?
        var height: CGFloat
    }

    /// Lays out the filter bar as a wrapping row: the search gives up room down to its least width, then
    /// the chips and the count that still do not fit move to lines below, so none reaches the details.
    ///
    /// - Parameters:
    ///   - width: The log column's width.
    ///   - chips: The chips' fitting widths, in order.
    ///   - count: The count's fitting width, `nil` without a count.
    /// - Returns: Frames in the bar's flipped coordinates and its height, 34 per line.
    static func filterBar(width: CGFloat, chips: [CGFloat], count: CGFloat?) -> FilterBarFrames {
        typealias Dims = LogPanelMetrics
        let pad = DesignTokens.Space.s8
        let inner = max(0, width - pad * 2)
        let searchLeast = min(Dims.searchMinimum, inner)
        // The line of each chip, then of the count, with the search at its least width on line 0.
        let items =
            chips.map { (width: min($0, inner), gap: Dims.filterGap) }
            + (count.map { [(width: min($0, inner), gap: Dims.countGap)] } ?? [])
        var lineOf: [Int] = []
        var line = 0
        var used = searchLeast
        for item in items {
            if used + item.gap + item.width > inner {
                line += 1
                used = item.width
            } else {
                used += item.gap + item.width
            }
            lineOf.append(line)
        }
        // The search takes back what its line has left, up to its widest.
        let firstLine = zip(items, lineOf).filter { $0.1 == 0 }.reduce(searchLeast) { $0 + $1.0.gap + $1.0.width }
        let searchWidth = min(Dims.searchMaximum, searchLeast + max(0, inner - firstLine))
        let margin = (Dims.filterBar - Dims.chipHeight) / 2
        let pitch = Dims.chipHeight + Dims.filterGap
        var frames = FilterBarFrames(
            search: NSRect(x: pad, y: margin, width: searchWidth, height: Dims.searchHeight),
            chips: [],
            count: nil,
            height: Dims.filterBar + CGFloat(line) * pitch
        )
        var x = pad + searchWidth
        for (index, item) in items.enumerated() {
            let isFirst = lineOf[index] > 0 && (index == 0 || lineOf[index - 1] != lineOf[index])
            x = isFirst ? pad : x + item.gap
            let y = margin + CGFloat(lineOf[index]) * pitch
            if index < chips.count {
                frames.chips.append(NSRect(x: x, y: y, width: item.width, height: Dims.chipHeight))
                x += item.width
            } else {
                frames.count = NSRect(x: width - pad - item.width, y: y, width: item.width, height: Dims.chipHeight)
            }
        }
        return frames
    }
}

extension GitLogPanel: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        store.filters.text = search.field.stringValue
    }
}

/// The branches column: Local and Remote, folders, branches; a click filters the log.
final class BranchTree: FlippedView, ClipWidthDocument {
    struct Row: Equatable {
        var title: String
        var depth: Int
        var icon: GitIcon?
        /// The ref a click filters by.
        var ref: String?
        /// Local, Remote or a folder in them: a click folds it.
        ///
        /// Folders are keyed `Local/feature`, `Remote/origin`.
        var group: String?
        var isOpen = true
        /// The branch of a branch row, which a star or the right click can make a favourite.
        var branch: BranchRef?
        var isFavourite = false
    }

    var onPick: ((String) -> Void)?
    var onToggleGroup: ((String) -> Void)?
    /// A click on a branch row's star.
    var onToggleFavourite: ((BranchRef) -> Void)?
    /// A right click on a branch row.
    var onMenu: ((BranchRef) -> Void)?
    private var views: [TreeRowView] = []
    private var width: CGFloat = 0
    private var shown: (rows: [Row], selected: String?)?

    /// Left edges of the chevron slot and the icon of a row at `depth` in the branch tree.
    ///
    /// Every row keeps the slot, empty without a chevron, as the Files tree does: ★ main and the folders
    /// share one icon column, and a branch in a folder sits one step right of the folder's icon.
    static func columns(depth: Int) -> (chevron: CGFloat, icon: CGFloat) {
        let chevron = DesignTokens.Space.s8 + CGFloat(depth) * LogPanelMetrics.treeIndent
        return (chevron, chevron + LogPanelMetrics.treeIcon + DesignTokens.Space.s6)
    }

    func show(rows: [Row], selected: String?) {
        // The panel renders on every key typed in its search; the branches rarely change.
        if let shown, shown.rows == rows, shown.selected == selected { return }
        shown = (rows, selected)
        views.forEach { $0.removeFromSuperview() }
        views = rows.map { row in
            let view = TreeRowView(row: row, isSelected: row.ref != nil && row.ref == selected)
            view.onClick = { [weak self] in
                if let group = row.group { self?.onToggleGroup?(group) }
                if let ref = row.ref { self?.onPick?(ref) }
            }
            if let branch = row.branch {
                view.onStar = { [weak self] in self?.onToggleFavourite?(branch) }
                view.onMenu = { [weak self] in self?.onMenu?(branch) }
            }
            addSubview(view)
            return view
        }
        resize(width: width)
    }

    func resize(width: CGFloat) {
        self.width = width
        for (index, view) in views.enumerated() {
            view.frame = NSRect(
                x: 0,
                y: CGFloat(index) * LogPanelMetrics.treeRow,
                width: width,
                height: LogPanelMetrics.treeRow
            )
        }
        setFrameSize(NSSize(width: width, height: CGFloat(views.count) * LogPanelMetrics.treeRow))
    }
}

/// A row of the branches column: `☆ main`, `▾ Local`, `📁 origin`.
///
/// A branch row's icon is its star: lit on a favourite, offered under the pointer, and a click on it
/// toggles the star instead of filtering.
private final class TreeRowView: ClickableSurface {
    /// A click on the star.
    var onStar: (() -> Void)?
    /// A right click, or a ⌃-click.
    var onMenu: (() -> Void)?
    private let row: BranchTree.Row
    private let chevron: IconView?
    private let icon: GitIconView?
    private let title: TextLabel
    /// The ⌃-click opened the menu; its mouse-up must not filter.
    private var isMenuClick = false
    private var isHovered = false {
        didSet { showStar() }
    }

    init(row: BranchTree.Row, isSelected: Bool) {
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
            isSelected || (row.ref == nil && row.group == nil && row.icon == nil)
            ? Theme.Color.textPrimary : Theme.Color.textBody
        title = TextLabel(row.title, style: DesignTokens.Text.small, color: color)
        super.init(background: isSelected ? Theme.Color.surfaceSelected : nil)
        if let chevron { addSubview(chevron) }
        if let icon { addSubview(icon) }
        addSubview(title)
        showStar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func showStar() {
        guard let icon, let branch = row.branch else { return }
        if row.isFavourite {
            icon.icon = .star
            icon.color = Theme.Color.accentText
            icon.fill = branch.isCurrent ? Theme.Color.accentText : nil
        } else if isHovered {
            icon.icon = .star
            icon.color = Theme.Color.textBody
            icon.fill = nil
        } else {
            icon.icon = row.icon ?? .branch
            icon.color = Theme.Color.textMuted
            icon.fill = nil
        }
    }

    /// Where a click toggles the star: the icon, a little wider, the row's full height.
    private var starArea: NSRect? {
        guard row.branch != nil, let icon else { return nil }
        let slack = DesignTokens.Space.s4
        return NSRect(x: icon.frame.minX - slack, y: 0, width: icon.frame.width + slack * 2, height: bounds.height)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        if row.branch != nil {
            // A star click rebuilds the rows and a scroll moves them under a resting pointer: the row
            // there gets no mouseEntered, and only `.assumeInside` brings its mouseExited.
            let inside = isPointerInside
            var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
            if inside { options.insert(.assumeInside) }
            addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
            isHovered = inside
        }
        super.updateTrackingAreas()
    }

    private var isPointerInside: Bool {
        guard let window, window.isKeyWindow else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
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
        if let onStar, starArea?.contains(convert(event.locationInWindow, from: nil)) == true {
            onStar()
            return
        }
        super.mouseUp(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let onMenu { onMenu() } else { super.rightMouseDown(with: event) }
    }

    override func layout() {
        super.layout()
        typealias Dims = LogPanelMetrics
        let columns = BranchTree.columns(depth: row.depth)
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
        place(title, x: x, height: bounds.height, width: max(0, bounds.width - x - DesignTokens.Space.s8))
        // Two tooltip areas: the star says what a click on it does, the rest of the row what it filters.
        removeAllToolTips()
        guard row.ref != nil else { return }
        if let star = starArea {
            addToolTip(star, owner: self, userData: nil)
            addToolTip(
                NSRect(x: star.maxX, y: 0, width: max(0, bounds.width - star.maxX), height: bounds.height),
                owner: self,
                userData: nil
            )
            addToolTip(NSRect(x: 0, y: 0, width: star.minX, height: bounds.height), owner: self, userData: nil)
        } else {
            addToolTip(bounds, owner: self, userData: nil)
        }
    }
}

extension TreeRowView: NSViewToolTipOwner {
    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        if starArea?.contains(point) == true {
            return row.isFavourite ? "Remove from favourites" : "Add to favourites"
        }
        return row.ref.map { "Show commits of \($0)" } ?? ""
    }
}

/// The selected commit: subject, hash, author, date and its files.
private final class CommitDetails: FlippedView, ClipWidthDocument {
    /// The files as a tree, the same as Review's CHANGED FILES.
    let tree = ChangedFilesTree()
    private let subject = TextLabel(
        "",
        font: DesignTokens.Text.title.resized(to: DesignTokens.Text.body.size),
        color: Theme.Color.textPrimary
    )
    .wraps()
    private let meta = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted).wraps()
    private let filesLabel = TextLabel("", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    /// Expand all and Collapse all at the end of the FILES line.
    private let controls = TreeControls(locates: false)
    private var width: CGFloat = 0
    private var shown: Shown?

    private struct Shown: Equatable {
        var hash: String?
        var files: [GitFileEntry]
        var current: String?
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        [subject, meta, filesLabel, controls, tree].forEach(addSubview)
        controls.onExpandAll = { [weak tree] in tree?.expandAll() }
        controls.onCollapseAll = { [weak tree] in tree?.collapseAll() }
        tree.onFoldsChange = { [weak controls] folds in controls?.update(folds) }
        tree.onResize = { [weak self] in
            guard let self else { return }
            self.resize(width: self.width)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(commit: Commit?, files: [GitFileEntry], current: String?) {
        let next = Shown(hash: commit?.hash, files: files, current: current)
        guard shown != next else { return }
        let otherCommit = shown?.hash != next.hash
        shown = next
        isHidden = commit == nil
        guard let commit else { return }
        subject.stringValue = commit.subject
        let font = DesignTokens.Text.monoSmall.nsFont
        let text = NSMutableAttributedString(
            attributedString: GitFormat.text(GitText.short(commit.hash), font, Theme.Color.statusWaiting)
        )
        text.append(GitFormat.text("  \(commit.author)  \(GitFormat.date(commit.date))", font, Theme.Color.textMuted))
        meta.attributedStringValue = text
        filesLabel.stringValue = files.count == 1 ? "1 FILE" : "\(files.count) FILES"
        // Every folder opens again for another commit: the folds are not kept.
        tree.show(files.map(ReviewFile.init), selected: current, resetFolds: otherCommit)
        resize(width: width)
    }

    func resize(width: CGFloat) {
        self.width = width
        typealias Dims = LogPanelMetrics
        let x = Dims.detailsPadding.width
        let inner = max(0, width - x * 2)
        var y = Dims.detailsPadding.height
        let subjectHeight = max(Dims.subjectLine, subject.fittingHeight(width: inner))
        subject.frame = NSRect(x: x, y: y, width: inner, height: subjectHeight)
        y += subjectHeight + Dims.detailsGap
        let metaHeight = max(Dims.metaLine, meta.fittingHeight(width: inner))
        meta.frame = NSRect(x: x, y: y, width: inner, height: metaHeight)
        y += metaHeight + Dims.detailsGap + Dims.filesLabelTop
        let controlsWidth = controls.width
        place(filesLabel, x: x, top: y, height: Dims.metaLine, width: max(0, inner - controlsWidth))
        // The 24-point buttons centre on the 16-point FILES line and reach into the gaps around it.
        let controlsHeight = TreeControlsMetrics.button
        controls.frame = NSRect(
            x: x + inner - controlsWidth,
            y: y + (Dims.metaLine - controlsHeight) / 2,
            width: controlsWidth,
            height: controlsHeight
        )
        y += Dims.metaLine + Dims.detailsGap
        // The rows pad themselves: their chevrons line up with FILES above, as under CHANGED FILES.
        let rowPadding = ReviewMetrics.fileRowPadding
        tree.resize(width: max(0, width - (x - rowPadding) - DesignTokens.Space.s6))
        tree.setFrameOrigin(NSPoint(x: x - rowPadding, y: y))
        y += tree.frame.height + Dims.detailsPadding.height
        setFrameSize(NSSize(width: width, height: y))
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
}
