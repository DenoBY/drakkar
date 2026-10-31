import AppKit
import DrakkarCore
import DrakkarState

/// The icons of the rows' buttons in the Merge… editor and Files' comparison, as SVG paths on 14 points: `»` and
/// `«`, `×`, two nested right angles of Append to Result, `┘┘` on the left side and `└└` on the right, and `✓` of
/// a side to use.
enum MergeIcon {
    static let takeLeft = "M3.5 3.5L7 7L3.5 10.5M7.25 3.5L10.75 7L7.25 10.5"
    static let takeRight = "M10.5 3.5L7 7L10.5 10.5M6.75 3.5L3.25 7L6.75 10.5"
    static let appendLeft = "M10 3.5V10.5H3.5M7.75 3.5V8.25H3.5"
    static let appendRight = "M4 3.5V10.5H10.5M6.25 3.5V8.25H10.5"
    static let ignore = "M4.25 4.25L9.75 9.75M9.75 4.25L4.25 9.75"
    static let tick = "M3.5 7.25L6 9.75L10.5 4.25"
    static let viewBox: CGFloat = 14
}

/// A stroked icon on an 18-point square: in its hover colour and on a selected-surface square while hovered; `×` of
/// a joined conflict on the result's band only changes colour.
final class IconButton: NSControl {
    var onPress: (() -> Void)?
    /// The icon's colour at rest and while hovered.
    var idle: RGBA {
        didSet { if idle != oldValue { needsDisplay = true } }
    }
    var hover: RGBA {
        didSet { if hover != oldValue { needsDisplay = true } }
    }
    /// What VoiceOver reads after the label: the button's state, such as a chosen side.
    var accessibleValue: String?
    private let icon: CGPath
    private let fillsOnHover: Bool
    private var hovering = false

    init(
        _ icon: String,
        idle: RGBA = Theme.Color.textBody,
        hover: RGBA = Theme.Color.textPrimary,
        fillsOnHover: Bool = true
    ) {
        self.icon = SVGPath.path(icon)
        self.idle = idle
        self.hover = hover
        self.fillsOnHover = fillsOnHover
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if hovering, fillsOnHover {
            Theme.Color.surfaceSelected.nsColor.setFill()
            let radius = CGFloat(DesignTokens.Radius.xs)
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = MergeEditorMetrics.rowIcon
        let scale = size / MergeIcon.viewBox
        context.saveGState()
        context.translateBy(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2)
        context.scaleBy(x: scale, y: scale)
        context.addPath(icon)
        context.setStrokeColor((hovering ? hover : idle).nsColor.cgColor)
        context.setLineWidth(MergeEditorMetrics.rowIconStroke / scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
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
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    // The code view under the gutter's edge must not take the click.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { toolTip }

    override func accessibilityValue() -> Any? {
        accessibleValue ?? super.accessibilityValue()
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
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
