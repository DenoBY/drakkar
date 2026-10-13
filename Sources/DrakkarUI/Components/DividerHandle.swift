import AppKit

/// An invisible strip over a panel's edge that drags it; double-click puts the edge back.
///
/// The owner draws the 1 pt divider line itself and places the strip, `resizeHandleThickness`
/// thick, centred on it, above the views on both sides.
package final class DividerHandle: NSView {
    /// Which way the edge moves.
    package enum Direction {
        /// A vertical edge, dragged left and right.
        case horizontal
        /// A horizontal edge, dragged up and down.
        case vertical
    }

    /// Called on the press that starts a drag; the owner remembers the size it starts from.
    package var onBegin: (() -> Void)?
    /// Called while dragging with how far the mouse is from the press, in points: right or up is
    /// positive.
    ///
    /// It comes many times a second: the owner resizes its own panel here and keeps the size it
    /// shares with other windows and saves for ``onEnd``.
    package var onDrag: ((CGFloat) -> Void)?
    /// Called once when the mouse is released after a drag that moved the edge.
    package var onEnd: (() -> Void)?
    /// Called on a double-click, to go back to the default size.
    package var onReset: (() -> Void)?

    private let direction: Direction
    private var pressPoint: NSPoint?
    private var didDrag = false

    /// Creates a strip that drags its edge in `direction`.
    package init(_ direction: Direction) {
        self.direction = direction
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var cursor: NSCursor {
        direction == .horizontal ? .resizeLeftRight : .resizeUpDown
    }

    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    // The strip overlaps the terminal and the sidebar rows, whose cursor rects overlap its own and
    // leave the winner undefined; a cursor update goes to the view on top, which is the strip.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.cursorUpdate, .inVisibleRect, .activeAlways], owner: self)
        )
    }

    override package func cursorUpdate(with event: NSEvent) {
        cursor.set()
    }

    // The edge sits in the window's content, not its title bar: a drag must not move the window.
    override package var mouseDownCanMoveWindow: Bool { false }

    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override package func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            pressPoint = nil
            onReset?()
            return
        }
        pressPoint = event.locationInWindow
        didDrag = false
        // Held for the whole drag: the mouse leaves the thin strip as soon as it moves fast.
        cursor.push()
        onBegin?()
    }

    override package func mouseDragged(with event: NSEvent) {
        guard let pressPoint else { return }
        let point = event.locationInWindow
        didDrag = true
        onDrag?(direction == .horizontal ? point.x - pressPoint.x : point.y - pressPoint.y)
    }

    override package func mouseUp(with event: NSEvent) {
        guard pressPoint != nil else { return }
        pressPoint = nil
        NSCursor.pop()
        window?.invalidateCursorRects(for: self)
        if didDrag { onEnd?() }
    }
}
