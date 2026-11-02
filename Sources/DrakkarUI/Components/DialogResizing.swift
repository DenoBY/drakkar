import AppKit
import DrakkarCore
import DrakkarState

/// A dialog the user can resize, named by the key its size is remembered under.
///
/// One key per kind of dialog, never its title: the first commit's Commit shares `commit`.
package enum DialogSizeKey: String, CaseIterable {
    case commit
    case push
    case pushRejected
    case checkout
    case newBranch
    case rollback
    case mergeConflicts
    case mergeEditor
    case conflicts
    case pullRequest
    case runSetup
    case setupOutput
}

/// Keeps the sizes the user dragged resizable dialogs to.
@MainActor
package protocol DialogSizeMemory: AnyObject {
    /// The kept sizes by ``DialogSizeKey`` raw value.
    var dialogSizes: [String: DialogSize] { get }
    /// Keeps `size` for the dialog `dialog`; `nil` forgets it.
    func resizeDialog(_ dialog: String, to size: DialogSize?)
}

extension AppStore: DialogSizeMemory {}

/// The arithmetic of a resizable dialog's size.
package enum DialogSizing {
    /// A side of the card: the length the user chose, never shorter than the dialog's own `natural`
    /// length, and never longer than `limit`, the room the window leaves, which wins over both.
    package static func side(natural: CGFloat, chosen: CGFloat?, limit: CGFloat) -> CGFloat {
        min(max(natural, chosen ?? natural), limit)
    }

    /// Width of the leading pane of a split across a body `bodyWidth` wide: the share of the width it has
    /// at the dialog's default width, never narrower than its default `pane`, never wider than 480 points.
    ///
    /// - Parameters:
    ///   - pane: The pane's width at the default width.
    ///   - defaultWidth: The card's default width.
    ///   - bodyWidth: The body's width now.
    /// - Returns: The pane's width in whole points.
    package static func leadingPane(_ pane: CGFloat, defaultWidth: CGFloat, bodyWidth: CGFloat) -> CGFloat {
        let share = pane / (defaultWidth - DialogMetrics.border * 2)
        return min(max(pane, (bodyWidth * share).rounded()), max(pane, DialogMetrics.leadingPaneMaxWidth))
    }

    /// Width of the leading pane of a split the user dragged to `chosen`, in a body `bodyWidth` wide.
    ///
    /// - Parameters:
    ///   - chosen: The width the edge was dragged to.
    ///   - minimum: The narrowest the pane gets, which wins in a body too narrow for both minimums.
    ///   - trailingMinimum: The narrowest the pane after it gets.
    ///   - bodyWidth: The body's width now.
    /// - Returns: The pane's width in whole points.
    package static func draggedPane(
        _ chosen: CGFloat,
        minimum: CGFloat,
        trailingMinimum: CGFloat,
        bodyWidth: CGFloat
    ) -> CGFloat {
        max(minimum, min(chosen, bodyWidth - trailingMinimum)).rounded()
    }
}

/// An invisible band over an edge or a corner of a resizable dialog's card that drags the card bigger or
/// smaller; a double click puts it back to its default size.
///
/// The band reaches past the card, where AppKit does not look for a subview; ``DialogView`` finds it in its
/// own `hitTest`.
final class DialogResizeZone: NSView {
    /// The sides of the card a zone moves: one for an edge, two for a corner.
    struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1)
        static let right = Edges(rawValue: 2)
        static let top = Edges(rawValue: 4)
        static let bottom = Edges(rawValue: 8)
    }

    let edges: Edges
    /// Called on the press that starts a drag.
    var onBegin: (() -> Void)?
    /// Called while dragging with how far the mouse is from the press, in points: right and down are positive.
    var onDrag: ((NSSize) -> Void)?
    /// Called once when the mouse is released after a drag.
    var onEnd: (() -> Void)?
    /// Called on a double click.
    var onReset: (() -> Void)?

    private var pressPoint: NSPoint?
    private var didDrag = false

    init(_ edges: Edges) {
        self.edges = edges
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The cursor over the zone.
    var cursor: NSCursor {
        let position: NSCursor.FrameResizePosition =
            switch (edges.contains(.left), edges.contains(.right), edges.contains(.top), edges.contains(.bottom)) {
            case (true, _, true, _): .topLeft
            case (_, true, true, _): .topRight
            case (true, _, _, true): .bottomLeft
            case (_, true, _, true): .bottomRight
            case (true, _, _, _): .left
            case (_, true, _, _): .right
            case (_, _, true, _): .top
            default: .bottom
            }
        return NSCursor.frameResize(position: position, directions: .all)
    }

    // Most of the band lies outside the card, where a cursor rect would be clipped away; a tracking area
    // is not, and its cursor update goes to the view on top there, which `DialogView.hitTest` makes this one.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.cursorUpdate, .activeAlways], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        cursor.set()
    }

    // A drag over the card must not move the window behind it.
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            pressPoint = nil
            onReset?()
            return
        }
        pressPoint = event.locationInWindow
        didDrag = false
        // Held for the whole drag: the mouse leaves the thin band as soon as it moves fast.
        cursor.push()
        onBegin?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressPoint else { return }
        let point = event.locationInWindow
        didDrag = true
        // Window points grow upwards; the offset grows downwards, as the card's flipped coordinates do.
        onDrag?(NSSize(width: point.x - pressPoint.x, height: pressPoint.y - point.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard pressPoint != nil else { return }
        pressPoint = nil
        NSCursor.pop()
        if didDrag { onEnd?() }
    }

    // A dialog closed mid-drag (Esc with the button held, or by its owner) never sees the mouse go up.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, pressPoint != nil else { return }
        pressPoint = nil
        NSCursor.pop()
    }
}
