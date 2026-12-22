import AppKit
import DrakkarCore
import DrakkarState

extension PathButton {
    /// A button of the Merge… rows: a merge ``Icon`` on an 18-point square, in the primary colour and on a
    /// selected-surface square while hovered; `×` of a joined conflict on the result's band only changes colour.
    static func mergeRow(_ icon: Icon, color: RGBA = Theme.Color.textBody, fillsOnHover: Bool = true) -> PathButton {
        let look = Look(
            lineWidth: nil,
            fill: fillsOnHover ? .whileHovered : .never,
            fillRadius: CGFloat(DesignTokens.Radius.xs),
            hoverColor: Theme.Color.textPrimary
        )
        let button = PathButton(icon, iconSize: MergeEditorMetrics.rowIcon, look: look)
        button.color = color
        return button
    }
}

/// The controls riding on one column's rows, as tall and wide as the canvas; a click between them goes on to the rows
/// under it.
final class RowControls: FlippedView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// The colours a change waits in by its type: green added, blue modified, grey deleted, red a conflict, stronger the
/// current one.
struct MergePalette {
    /// The fill of the change's rows and ribbons.
    var fill: RGBA
    /// The tone of its outline and markers, over nothing.
    var tone: RGBA

    init(_ type: MergeEditorModel.ChangeType, isCurrent: Bool) {
        switch type {
        case .added:
            fill = Theme.Color.mergeAddFill
            tone = Theme.Color.mergeMarkerAdd
        case .deleted:
            fill = Theme.Color.mergeDeleteFill
            tone = Theme.Color.mergeMarkerDelete
        case .modified:
            fill = Theme.Color.mergeChangeFill
            tone = Theme.Color.mergeMarkerChange
        case .conflict:
            fill = isCurrent ? Theme.Color.mergeConflictCurrentFill : Theme.Color.mergeConflictFill
            tone = Theme.Color.mergeMarkerConflict
        }
    }
}

/// Review's strip across a column where its unchanged lines are folded: a click on the words opens all of them, beside
/// them a step there; the part a click would open lights under the mouse.
final class FoldStrip: PressControl {
    /// Runs on a click with what it opens.
    var onOpen: ((DiffFoldOpening) -> Void)?
    private let fold: DiffFold
    private let isAccessible: Bool
    private var lit: DiffFoldOpening? {
        didSet { if lit != oldValue { needsDisplay = true } }
    }

    init(fold: DiffFold, isAccessible: Bool) {
        self.fold = fold
        self.isAccessible = isAccessible
        super.init(frame: .zero)
        // A narrow column cuts the words rather than letting them run over the gutters.
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The dashes in the column's code font, the words and steps as in Review.
    private var strip: DiffFoldStrip {
        DiffFoldStrip(
            dashFont: FilesFonts.code,
            labelFont: DesignTokens.Text.Base.small.nsFont,
            inset: MergeEditorMetrics.codePadding
        )
    }

    private func opening(at event: NSEvent) -> DiffFoldOpening {
        strip.opening(of: fold, atX: convert(event.locationInWindow, from: nil).x, visible: bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        strip.draw(fold, lit: lit, in: bounds, visible: bounds, fill: Theme.Color.surfaceSidebar.nsColor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        resetTrackingArea([.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect])
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        lit = opening(at: event)
    }

    override func mouseMoved(with event: NSEvent) {
        lit = opening(at: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        lit = nil
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?(opening(at: event))
    }

    override func accessibilityPerformPress() -> Bool {
        onOpen?(.whole)
        return true
    }

    override func isAccessibilityElement() -> Bool { isAccessible }

    override func accessibilityLabel() -> String? { "Show \(fold.hiddenCount) unchanged lines" }
}
