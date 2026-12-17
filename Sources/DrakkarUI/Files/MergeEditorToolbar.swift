import AppKit
import DrakkarCore
import DrakkarState

/// The bar over the columns: ↑ ↓ through the conflicts, the non-conflicting changes of a side or both, Resolve
/// simple, the fold of unchanged lines, and the counter at the right.
final class MergeEditorToolbar: Surface {
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onApplyNonConflicting: ((MergeEditorModel.Sides) -> Void)?
    var onResolveSimple: (() -> Void)?
    var onToggleFold: (() -> Void)?
    private let previous = PathButton(path: FilesIcon.arrowUp, iconSize: MergeEditorMetrics.arrowIcon)
    private let next = PathButton(path: FilesIcon.arrowDown, iconSize: MergeEditorMetrics.arrowIcon)
    private let firstSeparator = Surface(background: Theme.Color.borderDivider)
    private let left = ToolButton(.glyph("»"), title: "Left")
    private let all = ToolButton(.glyph("»«"), title: "All")
    private let right = ToolButton(.glyph("«"), title: "Right")
    private let secondSeparator = Surface(background: Theme.Color.borderDivider)
    private let resolveSimple = ToolButton(.icon(.magicWand), title: "Resolve simple")
    private let thirdSeparator = Surface(background: Theme.Color.borderDivider)
    private let fold = ChromeButton(icon: .expandAll, style: .statusIcon)
    private let dot = StatusDotView(.waiting, diameter: Metrics.dotMedium)
    private let summary = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)

    init(left leftName: String, right rightName: String) {
        super.init()
        dividers = [.bottom]
        previous.color = Theme.Color.textMuted
        next.color = Theme.Color.textMuted
        previous.toolTip = "Previous conflict"
        next.toolTip = "Next conflict"
        previous.setAccessibilityLabel("Previous conflict")
        next.setAccessibilityLabel("Next conflict")
        left.toolTip = "Apply non-conflicting changes from the left (\(leftName))"
        all.toolTip = "Apply non-conflicting changes from both sides"
        right.toolTip = "Apply non-conflicting changes from the right (\(rightName))"
        fold.iconSize = MergeEditorMetrics.foldIcon
        previous.onPress = { [weak self] in self?.onPrevious?() }
        next.onPress = { [weak self] in self?.onNext?() }
        left.onPress = { [weak self] in self?.onApplyNonConflicting?(.left) }
        all.onPress = { [weak self] in self?.onApplyNonConflicting?(.both) }
        right.onPress = { [weak self] in self?.onApplyNonConflicting?(.right) }
        resolveSimple.onPress = { [weak self] in self?.onResolveSimple?() }
        fold.onPress = { [weak self] in self?.onToggleFold?() }
        [
            previous, next, firstSeparator, left, all, right, secondSeparator, resolveSimple, thirdSeparator, fold,
            dot, summary,
        ]
        .forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ model: MergeEditorModel) {
        let fromLeft = model.openNonConflicting(.left)
        let fromRight = model.openNonConflicting(.right)
        left.isEnabled = fromLeft > 0
        right.isEnabled = fromRight > 0
        all.isEnabled = fromLeft + fromRight > 0
        resolveSimple.isEnabled = model.simpleConflictCount > 0
        let hasConflict = model.openConflictCount > 0
        previous.isEnabled = hasConflict
        next.isEnabled = hasConflict
        // The icon shows what a click does, as Expand all and Collapse all of a tree.
        fold.icon = model.isCollapsed ? .expandAll : .collapseAll
        fold.setAccessibilityLabel(model.isCollapsed ? "Expand unchanged" : "Collapse unchanged")
        let isDone = !model.hasUnaccepted
        dot.style = isDone ? .done : .waiting
        summary.stringValue = model.summary
        summary.color = isDone ? Theme.Color.textBody : Theme.Color.statusWaiting
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let height = bounds.height
        var x = Dims.toolbarPadding
        func put(_ view: NSView, width: CGFloat, height viewHeight: CGFloat) {
            view.frame = NSRect(x: x, y: ((height - viewHeight) / 2).rounded(), width: width, height: viewHeight)
            x += width + Dims.toolbarGap
        }
        put(previous, width: Dims.iconButton, height: Dims.iconButton)
        put(next, width: Dims.iconButton, height: Dims.iconButton)
        put(firstSeparator, width: 1, height: Dims.separatorHeight)
        for button in [left, all, right] {
            put(button, width: button.fittingWidth, height: Dims.toolButtonHeight)
        }
        put(secondSeparator, width: 1, height: Dims.separatorHeight)
        put(resolveSimple, width: resolveSimple.fittingWidth, height: Dims.toolButtonHeight)
        put(thirdSeparator, width: 1, height: Dims.separatorHeight)
        put(fold, width: Dims.iconButton, height: Dims.iconButton)
        let summaryWidth = summary.fittingWidth
        let summaryX = bounds.width - Dims.toolbarPadding - summaryWidth
        place(summary, x: summaryX, height: height, width: summaryWidth)
        let diameter = Metrics.dotMedium
        dot.frame = NSRect(
            x: summaryX - Dims.summaryGap - diameter,
            y: (height - diameter) / 2,
            width: diameter,
            height: diameter
        )
    }
}

/// `» Left` in the toolbar: a mono glyph or an icon and a word without a border, on a selected-surface square while
/// hovered.
final class ToolButton: NSControl {
    /// What stands before the word.
    enum Mark {
        case glyph(String)
        case icon(Icon)
    }

    var onPress: (() -> Void)?
    private let mark: Mark
    private let title: String
    private var hovering = false

    init(_ mark: Mark, title: String) {
        self.mark = mark
        self.title = title
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { hovering = false }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    private var markColor: RGBA {
        isEnabled ? (hovering ? Theme.Color.textPrimary : Theme.Color.textMuted) : Theme.Color.textDisabled
    }

    private func glyphText(_ glyph: String) -> NSAttributedString {
        NSAttributedString(
            string: glyph,
            attributes: [.font: MergeEditorFonts.glyph, .foregroundColor: markColor.nsColor]
        )
    }

    private var markWidth: CGFloat {
        switch mark {
        case .glyph(let glyph): glyphText(glyph).size().width
        case .icon: MergeEditorMetrics.toolIcon
        }
    }

    private var titleText: NSAttributedString {
        let color = isEnabled ? (hovering ? Theme.Color.textPrimary : Theme.Color.textBody) : Theme.Color.textDisabled
        return NSAttributedString(string: title, attributes: [.font: Typography.row, .foregroundColor: color.nsColor])
    }

    var fittingWidth: CGFloat {
        typealias Dims = MergeEditorMetrics
        return ceil(Dims.toolButtonPadding * 2 + markWidth + Dims.toolButtonGap + titleText.size().width)
    }

    override func draw(_ dirtyRect: NSRect) {
        typealias Dims = MergeEditorMetrics
        if isEnabled, hovering {
            Theme.Color.surfaceSelected.nsColor.setFill()
            let radius = CGFloat(DesignTokens.Radius.sm)
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        switch mark {
        case .glyph(let glyph):
            let text = glyphText(glyph)
            let size = text.size()
            text.draw(at: NSPoint(x: Dims.toolButtonPadding, y: ((bounds.height - size.height) / 2).rounded()))
        case .icon(let icon):
            let side = Dims.toolIcon
            let rect = NSRect(
                x: Dims.toolButtonPadding,
                y: ((bounds.height - side) / 2).rounded(),
                width: side,
                height: side
            )
            IconView.draw(icon, color: markColor, in: rect)
        }
        let title = titleText
        let titleSize = title.size()
        title.draw(
            at: NSPoint(
                x: Dims.toolButtonPadding + markWidth + Dims.toolButtonGap,
                y: ((bounds.height - titleSize.height) / 2).rounded()
            )
        )
    }

    override func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = isEnabled
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func resetCursorRects() {
        if isEnabled { addPointingHand() }
    }

    override func mouseUp(with event: NSEvent) {
        if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        switch mark {
        case .glyph(let glyph): "\(glyph) \(title)"
        case .icon: title
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }
}
