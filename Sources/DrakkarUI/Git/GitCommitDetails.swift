import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The selected commit: its files on top, its message below, each block scrolling by itself; the edge between
/// them drags.
final class CommitDetails: FlippedView {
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
