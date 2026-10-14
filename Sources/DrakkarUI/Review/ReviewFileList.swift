import AppKit
import DrakkarCore
import DrakkarState

/// CHANGED FILES in the sidebar of the Review mode: the header and a ``ChangedFilesTree`` of the changed
/// files with note counts and line counts.
///
/// A file shows in the diff as the keyboard reaches it; →, Return and Tab on a file hand the keyboard to
/// the diff. A right-click on a row or on the header opens its menu; ⌥⌘Z rolls back the current row.
package final class ReviewFileList: Surface {
    var onSelect: ((String) -> Void)? {
        get { tree.onSelect }
        set { tree.onSelect = newValue }
    }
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
        set { tree.onEnterDiff = newValue }
    }
    /// Keys the tree does not use, such as the diff's own keys; true when handled.
    var onOtherKey: ((NSEvent) -> Bool)? {
        get { tree.onOtherKey }
        set { tree.onOtherKey = newValue }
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

    init() {
        super.init()
        controls.onExpandAll = { [weak tree] in tree?.expandAll() }
        controls.onCollapseAll = { [weak tree] in tree?.collapseAll() }
        tree.onFoldsChange = { [weak controls] folds in controls?.update(folds) }
        header.attributedStringValue = NSAttributedString(
            string: "CHANGED FILES",
            attributes: [
                .font: DesignTokens.Text.labelCaps.nsFont,
                .foregroundColor: Theme.Color.textMuted.nsColor,
                .kern: DesignTokens.Text.labelCaps.tracking * DesignTokens.Text.labelCaps.size,
            ]
        )
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = tree
        scrollView.tracksContentWidth = true
        noFiles.isHidden = true
        controls.update(TreeFolds(canExpand: false, canCollapse: false))
        [header, count, controls, noFiles, scrollView].forEach(addSubview)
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
    ///   - unversionedOpen: True when the UNVERSIONED group shows its files.
    ///   - isLoading: True while the changes are read: an empty list says nothing yet.
    func show(
        _ files: [ReviewFile],
        tracked: Int,
        selected: String?,
        notes: [String: Int],
        unversionedOpen: Bool,
        isLoading: Bool = false
    ) {
        noFiles.isHidden = !files.isEmpty || isLoading
        let total = "\(tracked)"
        if count.stringValue != total {
            count.stringValue = total
            needsLayout = true
        }
        tree.show(files, selected: selected, notes: notes, unversionedOpen: unversionedOpen)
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
        scrollView.frame = NSRect(x: padding, y: top, width: inner, height: max(0, bounds.height - top - padding))
        tree.resize(width: scrollView.contentSize.width)
    }
}
