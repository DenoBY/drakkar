import AppKit
import DrakkarCore
import DrakkarState

/// CHANGED FILES in the sidebar of the Review mode: the header and a ``ChangedFilesTree`` of the changed
/// files with note counts and line counts; under it AGENT FILES, the agent files a workspace changed,
/// while it has any (`Git.dc.html`, "Агентские файлы идут с merge").
///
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
    /// Whether the file ``onSelect`` reports was clicked rather than reached by the keyboard.
    var selectedByClick: Bool { (picker ?? tree).selectedByClick }
    /// Carry agent files in the header of AGENT FILES.
    var onCarryAgentFiles: (() -> Void)?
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
    var onUnversionedFold: ((Bool) -> Void)? {
        get { tree.onUnversionedFold }
        set { tree.onUnversionedFold = newValue }
    }
    private let header = TextLabel("CHANGED FILES", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let noFiles = TextLabel("No changed files", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let controls = TreeControls(locates: false)
    private let scrollView = ChromeScrollView()
    private let tree = ChangedFilesTree()
    /// The tree whose row was picked last: its click or key selected the file.
    private weak var picker: ChangedFilesTree?
    private let agentHeader = TextLabel("AGENT FILES", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let agentCount = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let carry = ChromeButton("Carry agent files", style: .link)
    private let agentScrollView = ChromeScrollView()
    private let agentTree = ChangedFilesTree()
    /// What the list shows: changed files, agent files, or both.
    private var shows = (files: true, agentFiles: false)

    init() {
        super.init()
        carry.textFont = DesignTokens.Text.caption.nsFont
        carry.onPress = { [weak self] in self?.onCarryAgentFiles?() }
        agentScrollView.drawsBackground = false
        agentScrollView.hasVerticalScroller = true
        agentScrollView.autohidesScrollers = true
        agentScrollView.documentView = agentTree
        agentScrollView.tracksContentWidth = true
        tree.onResize = { [weak self] in self?.relayoutForAgentFiles() }
        agentTree.onResize = { [weak self] in self?.relayoutForAgentFiles() }
        controls.onExpandAll = { [weak tree] in tree?.expandAll() }
        controls.onCollapseAll = { [weak tree] in tree?.collapseAll() }
        tree.onFoldsChange = { [weak controls] folds in controls?.update(folds) }
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = tree
        scrollView.tracksContentWidth = true
        noFiles.isHidden = true
        controls.update(TreeFolds(canExpand: false, canCollapse: false))
        [header, count, controls, noFiles, scrollView].forEach(addSubview)
        [agentHeader, agentCount, carry, agentScrollView].forEach {
            $0.isHidden = true
            addSubview($0)
        }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `files`, highlighting `selected`; `notes` counts notes per path.
    ///
    /// - Parameters:
    ///   - files: The changed files, untracked ones among them.
    ///   - tracked: How many are tracked: the header's count, which leaves the UNVERSIONED group out.
    ///   - selected: The file in the diff.
    ///   - notes: Notes per path.
    ///   - drafts: The pencil's hint of each path with a note draft.
    ///   - unversionedOpen: True when the UNVERSIONED group shows its files.
    ///   - isLoading: True while the changes are read: an empty list says nothing yet.
    func show(
        _ files: [ReviewFile],
        tracked: Int,
        selected: String?,
        notes: [String: Int],
        drafts: [String: String] = [:],
        unversionedOpen: Bool,
        isLoading: Bool = false
    ) {
        noFiles.isHidden = !files.isEmpty || isLoading || shows.agentFiles
        let total = "\(tracked)"
        if count.stringValue != total {
            count.stringValue = total
            needsLayout = true
        }
        tree.show(files, selected: selected, notes: notes, drafts: drafts, unversionedOpen: unversionedOpen)
        let showsFiles = !files.isEmpty || !shows.agentFiles
        if shows.files != showsFiles {
            shows.files = showsFiles
            [header, count, controls].forEach { $0.isHidden = !showsFiles }
            needsLayout = true
        }
    }

    /// Shows AGENT FILES under the changed files: the agent files the target changed, `conflicts` among
    /// them not carried; no files hide the section, as for the main checkout.
    ///
    /// Call before ``show(_:tracked:selected:notes:drafts:unversionedOpen:isLoading:)``, which hides
    /// CHANGED FILES when only agent files changed.
    func showAgentFiles(_ files: [ReviewFile], conflicts: Set<String>, selected: String?, notes: [String: Int]) {
        let isShown = !files.isEmpty
        if shows.agentFiles != isShown {
            shows.agentFiles = isShown
            [agentHeader, agentCount, carry, agentScrollView].forEach { $0.isHidden = !isShown }
            needsLayout = true
        }
        guard isShown else { return }
        let total = "\(files.count)"
        if agentCount.stringValue != total {
            agentCount.stringValue = total
            needsLayout = true
        }
        agentTree.show(files, selected: selected, notes: notes, conflicts: conflicts)
    }

    /// Lays the section out again when a tree grows or shrinks: it sits right under the changed files.
    private func relayoutForAgentFiles() {
        if shows.agentFiles { needsLayout = true }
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

    override package func layout() {
        super.layout()
        let padding = ReviewMetrics.filesPadding
        let rowHeight = ReviewMetrics.fileRowHeight
        let inner = bounds.width - padding * 2
        let textInset = padding + ReviewMetrics.fileRowPadding
        let headerTop = ReviewMetrics.filesTop
        let headerWidth = header.fittingWidth
        place(header, x: textInset, top: headerTop, height: rowHeight, width: headerWidth)
        let countX = textInset + headerWidth + ReviewMetrics.filesCountGap
        place(count, x: countX, top: headerTop, height: rowHeight, width: count.fittingWidth)
        let controlsWidth = controls.width
        controls.frame = NSRect(
            x: padding + inner - controlsWidth,
            y: headerTop,
            width: controlsWidth,
            height: rowHeight
        )
        let top = headerTop + rowHeight + ReviewMetrics.filesHeaderBottom
        place(noFiles, x: textInset, top: top, height: ReviewMetrics.noFilesHeight, width: inner - textInset)
        let room = max(0, bounds.height - top - padding)
        guard shows.agentFiles else {
            scrollView.frame = NSRect(x: padding, y: top, width: inner, height: room)
            tree.resize(width: scrollView.contentSize.width)
            return
        }
        layoutAgentFiles(top: shows.files ? top : headerTop, room: shows.files ? room : room + top - headerTop)
    }

    /// CHANGED FILES as tall as its rows, AGENT FILES under it; when both do not fit, each scrolls, the
    /// agent files taking at most half.
    private func layoutAgentFiles(top: CGFloat, room: CGFloat) {
        typealias Dims = ReviewMetrics
        let padding = Dims.filesPadding
        let inner = bounds.width - padding * 2
        let textInset = padding + Dims.fileRowPadding
        let sectionTop = shows.files ? Dims.agentFilesGap : 0
        let head = sectionTop + Dims.fileRowHeight + Dims.filesHeaderBottom
        let agentRows = min(agentTree.contentHeight, max(0, room / 2 - head))
        let filesHeight = shows.files ? min(tree.contentHeight, max(0, room - head - agentRows)) : 0
        scrollView.frame = NSRect(x: padding, y: top, width: inner, height: filesHeight)
        tree.resize(width: scrollView.contentSize.width)
        let headerTop = top + filesHeight + sectionTop
        let headerWidth = agentHeader.fittingWidth
        place(agentHeader, x: textInset, top: headerTop, height: Dims.fileRowHeight, width: headerWidth)
        let countX = textInset + headerWidth + Dims.filesCountGap
        place(agentCount, x: countX, top: headerTop, height: Dims.fileRowHeight, width: agentCount.fittingWidth)
        let carryWidth = carry.intrinsicContentSize.width
        place(
            carry,
            x: padding + inner - Dims.fileRowPadding - carryWidth,
            top: headerTop,
            height: Dims.fileRowHeight,
            width: carryWidth
        )
        let rowsTop = headerTop + Dims.fileRowHeight + Dims.filesHeaderBottom
        let rowsHeight = max(agentRows, min(agentTree.contentHeight, room - (rowsTop - top)))
        agentScrollView.frame = NSRect(x: padding, y: rowsTop, width: inner, height: max(0, rowsHeight))
        agentTree.resize(width: agentScrollView.contentSize.width)
    }
}
