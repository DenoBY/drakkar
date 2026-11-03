import AppKit

/// A flipped button its subclass draws: `hovering` while the mouse is over it, the pointing hand, and `onPress` on a
/// click released inside or on the accessibility press.
class PressControl: NSControl {
    var onPress: (() -> Void)?
    private(set) var hovering = false

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        resetTrackingArea()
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

    // The view under the control must not take the click.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}
