import AppKit
import DrakkarCore

// MARK: - Rolling back one block of changes

extension DiffView {
    /// The blocks of changes the selection or the cursor's row touches, top to bottom; none in Final.
    func pickedBlocks() -> [ChangeBlock] {
        guard rollsBackBlocks, mode != .final, options.lines == .review, let pick else { return [] }
        return uniqueBlocks(pick.rows)
    }

    /// Rolls back the blocks under the selection or the cursor (Rollback this change, ⌥⌘Z).
    func rollBackPicked() {
        let blocks = pickedBlocks()
        guard !blocks.isEmpty else { return }
        delegate?.diffView(self, rollBack: blocks)
    }

    /// Rolls back the block ↶ stands on.
    func rollBackHoveredBlock() {
        guard let block = hoveredBlock else { return }
        hideRollbackButton()
        delegate?.diffView(self, rollBack: [block])
    }

    /// Shows ↶ on the block of `line` as with the mouse on it, background and all.
    ///
    /// For the hover state of the Review harness, which sends no mouse events; the next mouse move
    /// puts ↶ where the mouse is.
    package func showRollbackHover(on line: DiffLineID) {
        guard scroll(to: line), let index = rowIndexByID[line] else { return }
        updateRollbackHover(at: NSPoint(x: content.columns.codeX, y: content.layout.top(of: index) + 1))
        rollbackButton.showsHover = !rollbackButton.isHidden
    }

    /// Shows ↶ on the block under the mouse, or hides it.
    ///
    /// The button stands in the note column on the block's first row; a note dot there keeps its place
    /// and ↶ goes one row down, or takes the dot's place while the block is one row.
    /// - Parameter point: The mouse in the rows' coordinates; `nil` when it left them. Without it the
    ///   mouse is looked up, for a scroll or rows that changed under a still mouse.
    func updateRollbackHover(at point: NSPoint? = nil) {
        guard rollsBackBlocks, mode != .final, let window, let document else {
            hideRollbackButton()
            return
        }
        let mouse = point ?? content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard content.visibleRect.contains(mouse), let rows = blockRows(at: mouse.y),
            let first = self.rows[rows.lowerBound].line,
            let block = document.diff.changeBlock(
                of: first.kind,
                oldNumber: first.oldNumber,
                newNumber: first.newNumber
            )
        else {
            hideRollbackButton()
            return
        }
        let hasDot = noteLines.contains(first.id)
        let row = hasDot && rows.count > 1 ? rows.lowerBound + 1 : rows.lowerBound
        content.hiddenNoteLine = hasDot && rows.count == 1 ? first.id : nil
        hoveredBlock = block
        let size = DiffMetrics.rollbackButton
        rollbackButton.frame = NSRect(
            x: content.columns.noteX + (metrics.noteColumn - size) / 2,
            y: content.layout.top(of: row) + (metrics.rowHeight - size) / 2,
            width: size,
            height: size
        )
        rollbackButton.isHidden = false
    }

    private func hideRollbackButton() {
        hoveredBlock = nil
        rollbackButton.isHidden = true
        content.hiddenNoteLine = nil
    }

    /// The rows of the changed block at `y`, `nil` over unchanged code, a fold or a header.
    private func blockRows(at y: CGFloat) -> ClosedRange<Int>? {
        guard let index = content.layout.row(at: y), rows[index].line?.change != nil else { return nil }
        var lower = index
        while lower > 0, rows[lower - 1].line?.change != nil { lower -= 1 }
        var upper = index
        while upper + 1 < rows.count, rows[upper + 1].line?.change != nil { upper += 1 }
        return lower...upper
    }

    private func uniqueBlocks(_ lines: [DiffRowLine]) -> [ChangeBlock] {
        guard let diff = document?.diff else { return [] }
        var blocks: [ChangeBlock] = []
        for line in lines {
            guard let block = diff.changeBlock(of: line.kind, oldNumber: line.oldNumber, newNumber: line.newNumber),
                !blocks.contains(block)
            else { continue }
            blocks.append(block)
        }
        return blocks
    }
}

/// ↶ in the note column of a hovered block of changes: a bare icon, a faint rounded background only
/// while the mouse is on it, as on `ReviewHunkRollback.dc.html`.
final class DiffRollbackButton: NSView {
    var onPress: (() -> Void)?
    private let icon = IconView(.rollback, size: DiffMetrics.rollbackIcon)
    /// True while the mouse is on the button: the icon bright on a faint background.
    var showsHover = false {
        didSet { updateLook() }
    }
    private var pressing = false

    init() {
        let size = DiffMetrics.rollbackButton
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        toolTip = "Rollback this change ⌥⌘Z"
        let inset = (size - DiffMetrics.rollbackIcon) / 2
        icon.frame = NSRect(x: inset, y: inset, width: DiffMetrics.rollbackIcon, height: DiffMetrics.rollbackIcon)
        addSubview(icon)
        updateLook()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var isHidden: Bool {
        didSet { if isHidden { showsHover = false } }
    }

    private func updateLook() {
        icon.color = showsHover ? Theme.Color.textBody : Theme.Color.textMuted
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard showsHover else { return }
        Theme.Color.textPrimary.nsColor.withAlphaComponent(DiffMetrics.rollbackHoverAlpha).setFill()
        let radius = DesignTokens.Radius.xs
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        showsHover = true
    }

    override func mouseExited(with event: NSEvent) {
        showsHover = false
    }

    override func mouseDown(with event: NSEvent) {
        pressing = true
    }

    override func mouseUp(with event: NSEvent) {
        let fire = pressing && bounds.contains(convert(event.locationInWindow, from: nil))
        pressing = false
        if fire { onPress?() }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { "Rollback this change" }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}
