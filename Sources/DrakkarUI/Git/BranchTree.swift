import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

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
    /// A right click on a branch row, at its point in the window.
    var onMenu: ((Row, NSPoint) -> Void)?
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
                view.onMenu = { [weak self] point in self?.onMenu?(row, point) }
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
    /// A right click, or a ⌃-click, at its point in the window.
    var onMenu: ((NSPoint) -> Void)?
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
        if row.isProject { title.font = DesignTokens.Text.smallSemibold.nsFont }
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
        if isMenuClick { onMenu?(event.locationInWindow) }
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
        if let onMenu { onMenu(event.locationInWindow) } else { super.rightMouseDown(with: event) }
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
