import AppKit
import DrakkarCore
import DrakkarState

/// The files of the Conflicts dialog still to resolve, with what each side did to them, and the buttons that
/// resolve the selected ones: Accept either side, Merge….
///
/// A click selects a row, ⌘-click adds or takes one away, ⇧-click selects the run from the first selected; a
/// double click asks for Merge….
final class ConflictsTable: FlippedView, DialogBody {
    /// Runs after a click changed the selection.
    var onSelect: (([String]) -> Void)?
    /// Runs on a double click, with the row's path.
    var onOpen: ((String) -> Void)?
    let acceptLeft = ChromeButton("", style: .secondary)
    let acceptRight = ChromeButton("", style: .secondary)
    let merge = ChromeButton("Merge…", style: .secondary)
    private(set) var selected: [String] = []
    private let box = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderDivider,
        cornerRadius: DesignTokens.Radius.md
    )
    private let header = ConflictsHeader()
    private var rows: [ConflictsRow] = []
    private let empty = TextLabel(
        "No conflicts left in this commit.",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let reason = DialogParts.note("")

    init() {
        super.init(frame: .zero)
        for button in [acceptLeft, acceptRight, merge] {
            button.textColor = Theme.Color.textPrimary
            button.alignsLeading = true
        }
        box.addSubview(header)
        box.addSubview(empty)
        [box, acceptLeft, acceptRight, merge, reason].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `entries` with `selected` among them; the side columns and Accept buttons name `left` and `right`.
    ///
    /// - Parameters:
    ///   - entries: The files still to resolve, in list order.
    ///   - selected: The selected paths.
    ///   - left: The workspace's name.
    ///   - right: The target's name.
    ///   - reason: Why Merge… is off, written under the buttons; `nil` for none.
    func show(_ entries: [ConflictEntry], selected: [String], left: String, right: String, reason: String?) {
        self.selected = selected
        header.show(left: left, right: right)
        acceptLeft.title = "Accept \(left)"
        acceptRight.title = "Accept \(right)"
        acceptLeft.isEnabled = !selected.isEmpty
        acceptRight.isEnabled = !selected.isEmpty
        self.reason.stringValue = reason ?? ""
        self.reason.isHidden = reason == nil
        rows.forEach { $0.removeFromSuperview() }
        rows = entries.map { entry in
            let row = ConflictsRow(entry)
            row.isSelected = selected.contains(entry.path)
            row.onClick = { [weak self] path, event in self?.click(path, event) }
            box.addSubview(row)
            return row
        }
        empty.isHidden = !entries.isEmpty
        needsLayout = true
    }

    private func click(_ path: String, _ event: NSEvent) {
        if event.clickCount == 2 {
            onOpen?(path)
            return
        }
        let paths = rows.map(\.path)
        if event.modifierFlags.contains(.command) {
            selected = selected.contains(path) ? selected.filter { $0 != path } : selected + [path]
        } else if event.modifierFlags.contains(.shift), let first = selected.first,
            let from = paths.firstIndex(of: first), let to = paths.firstIndex(of: path)
        {
            selected = Array(paths[min(from, to)...max(from, to)])
            // The first selected stays the anchor of the next ⇧-click.
            if to < from { selected.reverse() }
        } else {
            selected = [path]
        }
        for row in rows { row.isSelected = selected.contains(row.path) }
        onSelect?(selected)
    }

    // MARK: - Layout

    private var boxHeight: CGFloat {
        let listed = max(1, rows.count)
        return ReviewMetrics.conflictsHeader + DesignTokens.Space.s4 + CGFloat(listed) * ReviewMetrics.conflictsRow
            + DesignTokens.Space.s4
    }

    private func buttonsHeight(width: CGFloat) -> CGFloat {
        let buttons = Metrics.dialogButtonHeight * 3 + DesignTokens.Space.s8 * 2
        guard !reason.isHidden else { return buttons }
        return buttons + DesignTokens.Space.s8 + reason.fittingHeight(width: ReviewMetrics.conflictsButtons)
    }

    /// The table's height: the box or the buttons beside it, whichever is taller.
    func height(forWidth width: CGFloat) -> CGFloat {
        max(boxHeight, buttonsHeight(width: width))
    }

    override func layout() {
        super.layout()
        let side = ReviewMetrics.conflictsButtons
        let boxWidth = max(0, bounds.width - side - ReviewMetrics.conflictsButtonsGap)
        // The box takes the height a resized dialog gives the table; its rows stay at the top.
        box.frame = NSRect(x: 0, y: 0, width: boxWidth, height: max(boxHeight, bounds.height))
        header.frame = NSRect(x: 0, y: 0, width: boxWidth, height: ReviewMetrics.conflictsHeader)
        var y = ReviewMetrics.conflictsHeader + DesignTokens.Space.s4
        let margin = ReviewMetrics.conflictsRowMargin
        for row in rows {
            row.frame = NSRect(x: margin, y: y, width: boxWidth - margin * 2, height: ReviewMetrics.conflictsRow)
            y += ReviewMetrics.conflictsRow
        }
        box.place(
            empty,
            x: ReviewMetrics.conflictsHeaderLeft,
            top: y,
            height: ReviewMetrics.conflictsRow,
            width: boxWidth - ReviewMetrics.conflictsHeaderLeft * 2
        )
        let x = boxWidth + ReviewMetrics.conflictsButtonsGap
        var top: CGFloat = 0
        for button in [acceptLeft, acceptRight, merge] {
            button.frame = NSRect(x: x, y: top, width: side, height: Metrics.dialogButtonHeight)
            top += Metrics.dialogButtonHeight + DesignTokens.Space.s8
        }
        reason.frame = NSRect(x: x, y: top, width: side, height: reason.fittingHeight(width: side))
    }
}

/// `File   ⑂ fix-reattach   ⑂ main` over the rows.
private final class ConflictsHeader: Surface {
    private let file = TextLabel("File", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let left = ConflictsHeader.branch()
    private let right = ConflictsHeader.branch()

    init() {
        super.init()
        dividers = [.bottom]
        [file, left.icon, left.name, right.icon, right.name].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func branch() -> (icon: IconView, name: TextLabel) {
        (
            IconView(.branch, size: ReviewMetrics.branchIcon, color: Theme.Color.statusRemote),
            TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        )
    }

    func show(left: String, right: String) {
        self.left.name.stringValue = left
        self.right.name.stringValue = right
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let side = ReviewMetrics.conflictsSide
        let rightX = bounds.width - ReviewMetrics.conflictsHeaderRight - side
        let leftX = rightX - ReviewMetrics.conflictsColumnGap - side
        place(file, x: ReviewMetrics.conflictsHeaderLeft, height: height)
        for (column, x) in [(self.left, leftX), (self.right, rightX)] {
            let icon = ReviewMetrics.branchIcon
            column.icon.frame = NSRect(x: x, y: (height - icon) / 2, width: icon, height: icon)
            let nameX = x + icon + DesignTokens.Space.s6
            place(column.name, x: nameX, height: height, width: min(column.name.fittingWidth, x + side - nameX))
        }
    }
}

/// One file of the table: its icon, name in red as a conflict, folder, `synced file`, and what each side did.
private final class ConflictsRow: Surface {
    let path: String
    var onClick: ((String, NSEvent) -> Void)?
    var isSelected = false {
        didSet {
            background = isSelected ? Theme.Color.surfaceSelected : nil
            folder.color = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        }
    }
    private let icon: FileIconView
    private let name: TextLabel
    private let folder: TextLabel
    private let syncedTag: AgentFileTag?
    private let left: TextLabel
    private let right: TextLabel

    init(_ entry: ConflictEntry) {
        path = entry.path
        let parts = FilePath(entry.path)
        icon = FileIconView(FileIconContent(fileName: parts.name))
        name = TextLabel(parts.name, font: Typography.row, color: Theme.Color.statusError)
        folder = TextLabel(parts.folder, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        syncedTag = entry.isSynced ? AgentFileTag() : nil
        left = Self.side(of: entry, left: true)
        right = Self.side(of: entry, left: false)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        ([icon, name, folder, left, right] + (syncedTag.map { [$0] } ?? [])).forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        setAccessibilityLabel(entry.path)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// What one side did: `modified` in blue, `deleted` muted, `added` in green.
    private static func side(of entry: ConflictEntry, left: Bool) -> TextLabel {
        switch left ? entry.branch : entry.incoming {
        case .modified: TextLabel("modified", style: DesignTokens.Text.small, color: Theme.Color.statusWorking)
        case .deleted: TextLabel("deleted", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        case .added: TextLabel("added", style: DesignTokens.Text.small, color: Theme.Color.statusDone)
        }
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(path, event)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let side = ReviewMetrics.conflictsSide
        let gap = ReviewMetrics.conflictsColumnGap
        let rightX = bounds.width - ReviewMetrics.conflictsRowRight - side
        let leftX = rightX - gap - side
        place(left, x: leftX, height: height, width: side)
        place(right, x: rightX, height: height, width: side)
        var x = ReviewMetrics.conflictsRowLeft
        let end = leftX - gap
        icon.frame = NSRect(x: x, y: (height - FileIcon.slot) / 2, width: FileIcon.slot, height: FileIcon.slot)
        x += FileIcon.slot + DesignTokens.Space.s8
        let nameWidth = min(name.fittingWidth, max(0, end - x))
        place(name, x: x, height: height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s8
        let tagWidth = syncedTag.map { $0.fittingSize.width + DesignTokens.Space.s8 } ?? 0
        let folderWidth = min(folder.fittingWidth, max(0, end - x - tagWidth))
        place(folder, x: x, height: height, width: folderWidth)
        folder.isHidden = folderWidth <= 0
        if folderWidth > 0 { x += folderWidth + DesignTokens.Space.s8 }
        if let syncedTag {
            place(syncedTag, x: x, height: height, width: min(syncedTag.fittingSize.width, max(0, end - x)))
        }
    }
}

/// A path split as the conflict lists show it: the name, and the folder after it in mono.
struct FilePath {
    let name: String
    let folder: String

    init(_ path: String) {
        let slash = path.lastIndex(of: "/")
        name = slash.map { String(path[path.index(after: $0)...]) } ?? path
        folder = slash.map { String(path[..<$0]) } ?? ""
    }
}

/// `Rebasing fix-reattach onto main · commit 2 of 5 · 9b07d4e Reattach to live sessions` on top of Conflicts
/// while a rebase waits.
final class ConflictsRebaseBar: Surface {
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary).wraps()

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        addSubview(message)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows where the rebase of `workspace` onto `target` stopped.
    func show(_ operation: GitOperation, workspace: String, target: String) {
        let small = DesignTokens.Text.small.nsFont
        let mono = DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size)
        let text = NSMutableAttributedString()
        text.append(GitFormat.text("Rebasing ", small, Theme.Color.textPrimary))
        text.append(GitFormat.text(workspace, mono, Theme.Color.textPrimary))
        text.append(GitFormat.text(" onto ", small, Theme.Color.textPrimary))
        text.append(GitFormat.text(target, mono, Theme.Color.textPrimary))
        if case .rebase(let step, let total) = operation.kind, total > 0 {
            text.append(GitFormat.text(" · commit \(step) of \(total)", small, Theme.Color.textPrimary))
        }
        if let replayed = operation.replayed {
            text.append(GitFormat.text(" · ", small, Theme.Color.textPrimary))
            text.append(GitFormat.text(GitText.short(replayed.hash), mono, Theme.Color.textMuted))
            text.append(GitFormat.text(" " + replayed.subject, small, Theme.Color.textPrimary))
        }
        message.attributedStringValue = text
        needsLayout = true
    }

    /// At least 40 tall; a long subject wraps and the bar grows.
    func height(forWidth width: CGFloat) -> CGFloat {
        let text = message.fittingHeight(width: width - ReviewMetrics.rebaseBarPadding * 2)
        return max(ReviewMetrics.rebaseBarHeight, text + DesignTokens.Space.s4 * 2)
    }

    override func layout() {
        super.layout()
        let width = bounds.width - ReviewMetrics.rebaseBarPadding * 2
        let height = message.fittingHeight(width: width)
        message.frame = NSRect(
            x: ReviewMetrics.rebaseBarPadding,
            y: (bounds.height - height) / 2,
            width: width,
            height: height
        )
    }
}
