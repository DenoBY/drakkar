import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// CHANGED FILES in the Changes panel: the header and a ``ChangedFilesTree`` of the changed
/// files with note counts and line counts; under it SYNCED FILES, the agent files a workspace changed,
/// while it has any or could not compare them: one row, closed until opened, and open a tree like
/// CHANGED FILES of at most half the height, so CHANGED FILES keeps the rest.
///
/// The arrows go on from the last row of CHANGED FILES to the SYNCED FILES row and its files.
/// A file shows in the diff as the keyboard reaches it; →, Return and Tab on a file hand the keyboard to
/// the diff. A right-click on a row or on the header opens its menu; ⌥⌘Z rolls back the current row.
package final class ReviewFileList: Surface {
    var onSelect: ((String) -> Void)? {
        didSet {
            tree.onSelect = { [weak self] path in
                self?.picker = self?.tree
                self?.onSelect?(path)
            }
            agentTree.onSelect = { [weak self] path in
                self?.picker = self?.agentTree
                self?.onSelect?(path)
            }
        }
    }
    /// A file was double-clicked.
    var onKeep: ((String) -> Void)? {
        get { tree.onKeep }
        set {
            tree.onKeep = newValue
            agentTree.onKeep = newValue
        }
    }
    /// Whether the file ``onSelect`` reports was clicked rather than reached by the keyboard.
    var selectedByClick: Bool { (picker ?? tree).selectedByClick }
    /// Carry synced files in the row of SYNCED FILES.
    var onCarryAgentFiles: (() -> Void)? {
        get { agentHeader.onCarry }
        set { agentHeader.onCarry = newValue }
    }
    /// SYNCED FILES was opened or closed.
    var onAgentFilesFold: ((Bool) -> Void)?
    /// The menu of a file, a folder or the header (`.all`).
    var menuEntries: ((ReviewScope) -> [MenuEntry])? {
        get { tree.menuEntries }
        set { tree.menuEntries = newValue }
    }
    /// Settings › Keymap, for the shortcuts of the trees' menu.
    var keymap: () -> [String: String] {
        get { tree.keymap }
        set { tree.keymap = newValue }
    }
    /// A shortcut of the row menu on the current row (Copy path, Reveal in Finder, Delete…).
    var onTreeCommand: ((TreeCommand, ReviewScope) -> Void)? {
        get { tree.onTreeCommand }
        set { tree.onTreeCommand = newValue }
    }
    /// ⌥⌘Z on the current row.
    var onRollback: ((ReviewScope) -> Void)? {
        get { tree.onRollback }
        set { tree.onRollback = newValue }
    }
    /// Called when a key asks to go into the diff.
    var onEnterDiff: (() -> Void)? {
        get { tree.onEnterDiff }
        set {
            tree.onEnterDiff = newValue
            agentTree.onEnterDiff = newValue
        }
    }
    /// Keys the tree does not use, such as the diff's own keys; true when handled.
    var onOtherKey: ((NSEvent) -> Bool)? {
        get { tree.onOtherKey }
        set {
            tree.onOtherKey = newValue
            agentTree.onOtherKey = newValue
        }
    }
    /// The UNVERSIONED group was opened or closed.
    var onUnversionedFold: ((String, Bool) -> Void)? {
        get { tree.onUnversionedFold }
        set { tree.onUnversionedFold = newValue }
    }
    /// `vs <base> ▾` of a project was clicked: its prefix and the view to open its base list under.
    var onProjectBase: ((String, NSView) -> Void)? {
        get { tree.onProjectBase }
        set { tree.onProjectBase = newValue }
    }
    private let header = TextLabel("CHANGED FILES", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let noFiles = TextLabel("No changed files", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    /// `All projects ▾` of a copy of several repositories, before the tree buttons.
    let projectPicker = ChromeButton("All projects", style: .plain)
    private let controls = TreeControls(locates: false)
    private let scrollView = ChromeScrollView()
    private let tree = ChangedFilesTree()
    /// The tree whose row was picked last: its click or key selected the file.
    private weak var picker: ChangedFilesTree?
    private let agentHeader = AgentFilesHeader()
    private let agentScrollView = ChromeScrollView()
    private let agentTree = ChangedFilesTree()
    /// What the list shows: changed files, agent files, or both.
    private var shows = (files: true, agentFiles: false)
    /// True while SYNCED FILES lists its files.
    private var agentFilesOpen = false

    init() {
        super.init()
        wireAgentFiles()
        agentScrollView.drawsBackground = false
        agentScrollView.hasVerticalScroller = true
        agentScrollView.clipInsets = Self.scrollClipInsets
        agentScrollView.documentView = agentTree
        agentTree.countsFolderFiles = false
        agentTree.listLabel = "Synced files"
        agentScrollView.tracksContentWidth = true
        tree.onResize = { [weak self] in self?.relayoutForAgentFiles() }
        agentTree.onResize = { [weak self] in self?.relayoutForAgentFiles() }
        controls.onExpandAll = { [weak tree] in tree?.expandAll() }
        controls.onCollapseAll = { [weak tree] in tree?.collapseAll() }
        tree.onFoldsChange = { [weak controls] folds in controls?.update(folds) }
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.clipInsets = Self.scrollClipInsets
        scrollView.documentView = tree
        scrollView.tracksContentWidth = true
        noFiles.isHidden = true
        controls.update(TreeFolds(canExpand: false, canCollapse: false))
        projectPicker.trailingIcon = .chevronDown
        projectPicker.textFont = DesignTokens.Text.small.nsFont
        projectPicker.toolTip = "Show the changes of one project"
        projectPicker.isHidden = true
        [header, count, projectPicker, controls, noFiles, scrollView].forEach(addSubview)
        [agentHeader, agentScrollView].forEach {
            $0.isHidden = true
            addSubview($0)
        }
    }

    /// The fold of SYNCED FILES and the arrows across the two sections.
    private func wireAgentFiles() {
        agentHeader.onFold = { [weak self] isOpen in
            guard let self else { return }
            setAgentFilesOpen(isOpen)
            onAgentFilesFold?(isOpen)
        }
        // The row of SYNCED FILES takes no keyboard, as UNVERSIONED does not: arrows pass over it.
        tree.onPastEdge = { [weak self] edge in
            guard let self, edge == .bottom, shows.agentFiles, agentFilesOpen else { return }
            agentTree.takeFocus(at: .top)
        }
        agentTree.onPastEdge = { [weak self] edge in
            guard let self, edge == .top, shows.files else { return }
            tree.takeFocus(at: .bottom)
        }
    }

    /// Shows SYNCED FILES open or closed at once; the owner is told and shows the same back.
    private func setAgentFilesOpen(_ isOpen: Bool) {
        guard agentFilesOpen != isOpen else { return }
        agentFilesOpen = isOpen
        agentHeader.fold(isOpen)
        agentScrollView.isHidden = !isOpen
        needsLayout = true
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `files`, highlighting `selected`; `notes` counts notes per path.
    ///
    /// - Parameters:
    ///   - files: The changed files, untracked ones among them.
    ///   - projects: The projects of a copy of several repositories, each heading its files.
    ///   - tracked: How many are tracked: the header's count, which leaves the UNVERSIONED group out.
    ///   - selected: The file in the diff.
    ///   - notes: Notes per path.
    ///   - drafts: The pencil's hint of each path with a note draft.
    ///   - openUnversioned: The UNVERSIONED groups that show their files (``ReviewTreeRow/unversionedGroup``).
    ///   - isLoading: True while the changes are read: an empty list says nothing yet.
    func show(
        _ files: [ReviewFile],
        projects: [ReviewTreeProject] = [],
        tracked: Int,
        selected: String?,
        notes: [String: Int],
        drafts: [String: String] = [:],
        openUnversioned: Set<String>,
        isLoading: Bool = false
    ) {
        noFiles.isHidden = !files.isEmpty || isLoading || shows.agentFiles
        let total = plural(tracked, "file", "files")
        if count.stringValue != total {
            count.stringValue = total
            needsLayout = true
        }
        tree.show(
            files,
            projects: projects,
            selected: selected,
            notes: notes,
            drafts: drafts,
            openUnversioned: openUnversioned
        )
        let showsFiles = !files.isEmpty || !shows.agentFiles
        if shows.files != showsFiles {
            shows.files = showsFiles
            [header, controls].forEach { $0.isHidden = !showsFiles }
            agentHeader.canFold = showsFiles
            needsLayout = true
        }
    }

    /// Shows SYNCED FILES under the changed files: the agent files the target changed, `conflicts` among
    /// them not carried and `unreadable` ones a side could not read; no files hide the section, as for the
    /// main checkout, unless the comparison itself `failed`.
    ///
    /// Call before ``show(_:projects:tracked:selected:notes:drafts:openUnversioned:isLoading:)``, which hides
    /// CHANGED FILES when only agent files changed.
    ///
    /// - Parameters:
    ///   - files: The changed agent files, in the order the section lists them.
    ///   - conflicts: Paths of the files not carried.
    ///   - unreadable: Paths of the files and folders a side could not read; each is one of `files`.
    ///   - failed: True when the agent files could not be compared at all: one closed row that says so.
    ///   - selected: The file in the diff.
    ///   - notes: Notes per path.
    ///   - drafts: The pencil's hint of each path with a note draft.
    ///   - isOpen: True when the section lists its files; closed it is one row. A failed one stays closed.
    func showAgentFiles(
        _ files: [ReviewFile],
        conflicts: Set<String>,
        unreadable: Set<String> = [],
        failed: Bool = false,
        selected: String?,
        notes: [String: Int],
        drafts: [String: String] = [:],
        isOpen: Bool
    ) {
        let isShown = !files.isEmpty || failed
        // The store opens the section while CHANGED FILES is empty; a failed one has nothing to list.
        let lists = isOpen && !failed
        if shows.agentFiles != isShown || agentFilesOpen != lists {
            shows.agentFiles = isShown
            agentFilesOpen = lists
            agentHeader.isHidden = !isShown
            agentScrollView.isHidden = !isShown || !lists
            needsLayout = true
        }
        guard isShown else { return }
        if failed {
            agentHeader.showFailed()
        } else {
            let marked = files.filter { conflicts.contains($0.path) || unreadable.contains($0.path) }.count
            agentHeader.show(count: files.count, conflicts: marked, isOpen: lists)
        }
        agentTree.show(
            files,
            selected: selected,
            notes: notes,
            drafts: drafts,
            conflicts: conflicts,
            unreadable: unreadable
        )
    }

    /// Lays the section out again when a tree grows or shrinks: it sits right under the changed files.
    private func relayoutForAgentFiles() {
        if shows.agentFiles { needsLayout = true }
    }

    /// Whether one of its trees has the keyboard.
    var hasKeyboard: Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
    }

    /// Gives the tree the keyboard; false when the window keeps it elsewhere.
    @discardableResult
    package func takeKeyboard() -> Bool {
        tree.takeFocus()
    }

    override package func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        tree.takeFocus()
    }

    // MARK: - Menu

    override package func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.y < scrollView.frame.minY else { return }
        tree.showMenu(.all, row: nil, at: event.locationInWindow)
    }

    /// Opens the menu of the row keyed `path` (a path, or ``ReviewTreeRow/key`` of the group) under it,
    /// or the header's for `nil`.
    package func showMenu(forRow path: String?) {
        guard let path else {
            let anchor = convert(NSPoint(x: header.frame.minX, y: header.frame.maxY), to: nil)
            tree.showMenu(.all, row: nil, at: anchor)
            return
        }
        tree.showMenu(forRow: path)
    }

    /// The rows' left edge: the sidebar's padding and the list's own.
    static let rowsLeft = Metrics.sidebarPadding + ReviewMetrics.filesPadding
    /// The rows' distance from the right edge.
    static let rowsRight = Metrics.sidebarTrailingPadding + ReviewMetrics.filesPadding
    private static var scrollClipInsets: NSEdgeInsets {
        NSEdgeInsets(top: 0, left: rowsLeft, bottom: 0, right: rowsRight)
    }

    override package func layout() {
        super.layout()
        let padding = Self.rowsLeft
        let rowHeight = ReviewMetrics.fileRowHeight
        let inner = bounds.width - padding - Self.rowsRight
        let textInset = padding + ReviewMetrics.fileRowPadding
        let headerTop = ReviewMetrics.filesTop
        let headerWidth = header.fittingWidth
        place(header, x: textInset, top: headerTop, height: rowHeight, width: headerWidth)
        let countX = textInset + headerWidth + ReviewMetrics.filesCountGap
        place(count, x: countX, top: headerTop, height: rowHeight, width: count.fittingWidth)
        let controlsWidth = controls.width
        var controlsLeft = padding + inner - controlsWidth
        if !projectPicker.isHidden {
            let width = min(projectPicker.intrinsicContentSize.width, max(0, controlsLeft - countX))
            controlsLeft -= width
            let height = ReviewMetrics.projectPickerHeight
            projectPicker.frame = NSRect(
                x: controlsLeft,
                y: headerTop + (rowHeight - height) / 2,
                width: width,
                height: height
            )
        }
        count.isHidden = !shows.files || countX + count.fittingWidth > controlsLeft
        controls.frame = NSRect(
            x: padding + inner - controlsWidth,
            y: headerTop,
            width: controlsWidth,
            height: rowHeight
        )
        let top = headerTop + rowHeight + ReviewMetrics.filesHeaderBottom
        place(noFiles, x: textInset, top: top, height: ReviewMetrics.noFilesHeight, width: inner - textInset)
        let room = max(0, bounds.height - top - ReviewMetrics.filesPadding)
        guard shows.agentFiles else {
            scrollView.frame = NSRect(x: 0, y: top, width: bounds.width, height: room)
            tree.resize(width: scrollView.contentSize.width)
            return
        }
        layoutAgentFiles(top: shows.files ? top : headerTop, room: shows.files ? room : room + top - headerTop)
    }

    /// CHANGED FILES as tall as its rows, the SYNCED FILES row under it and, open, its tree, the section at
    /// most half the list's height beside CHANGED FILES; CHANGED FILES scrolls in what the section leaves.
    private func layoutAgentFiles(top: CGFloat, room: CGFloat) {
        typealias Dims = ReviewMetrics
        let padding = Self.rowsLeft
        let inner = bounds.width - padding - Self.rowsRight
        let sectionTop = shows.files ? Dims.agentFilesGap : 0
        let rowsGap = agentFilesOpen ? Dims.filesHeaderBottom : 0
        let head = sectionTop + Dims.fileRowHeight + rowsGap
        // Alone in the list the section has no CHANGED FILES to leave room for.
        let cap = max(0, (shows.files ? bounds.height / 2 : room) - head)
        let agentRows = agentFilesOpen ? min(agentTree.contentHeight, cap) : 0
        let section = head + agentRows
        let filesHeight = shows.files ? min(tree.contentHeight, max(0, room - section)) : 0
        scrollView.frame = NSRect(x: 0, y: top, width: bounds.width, height: filesHeight)
        tree.resize(width: scrollView.contentSize.width)
        let headerTop = top + filesHeight + sectionTop
        agentHeader.frame = NSRect(x: padding, y: headerTop, width: inner, height: Dims.fileRowHeight)
        let rowsTop = headerTop + Dims.fileRowHeight + rowsGap
        // A panel too low for the section cuts its rows, never the row of SYNCED FILES.
        let rowsHeight = max(0, min(agentRows, top + room - rowsTop))
        agentScrollView.frame = NSRect(x: 0, y: rowsTop, width: bounds.width, height: rowsHeight)
        agentTree.resize(width: agentScrollView.contentSize.width)
    }
}
