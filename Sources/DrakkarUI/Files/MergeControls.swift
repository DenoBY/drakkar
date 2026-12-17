import AppKit
import DrakkarCore
import DrakkarState

/// The icons of the rows' buttons in the Merge… editor, as SVG paths on 14 points: `»` and `«`, `×`, and two nested
/// right angles of Append to Result, `┘┘` on the left side and `└└` on the right.
enum MergeIcon {
    static let takeLeft = "M3.5 3.5L7 7L3.5 10.5M7.25 3.5L10.75 7L7.25 10.5"
    static let takeRight = "M10.5 3.5L7 7L10.5 10.5M6.75 3.5L3.25 7L6.75 10.5"
    static let appendLeft = "M10 3.5V10.5H3.5M7.75 3.5V8.25H3.5"
    static let appendRight = "M4 3.5V10.5H10.5M6.25 3.5V8.25H10.5"
    static let ignore = "M4.25 4.25L9.75 9.75M9.75 4.25L4.25 9.75"
    static let viewBox: CGFloat = 14
}

extension PathButton {
    /// A button of the Merge… rows: a ``MergeIcon`` on an 18-point square, in the primary colour and on a
    /// selected-surface square while hovered; `×` of a joined conflict on the result's band only changes colour.
    static func mergeRow(_ icon: String, color: RGBA = Theme.Color.textBody, fillsOnHover: Bool = true) -> PathButton {
        let look = Look(
            viewBox: MergeIcon.viewBox,
            stroke: .points(MergeEditorMetrics.rowIconStroke),
            fill: fillsOnHover ? .whileHovered : .never,
            fillRadius: CGFloat(DesignTokens.Radius.xs),
            hoverColor: Theme.Color.textPrimary
        )
        let button = PathButton(path: icon, iconSize: MergeEditorMetrics.rowIcon, look: look)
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
