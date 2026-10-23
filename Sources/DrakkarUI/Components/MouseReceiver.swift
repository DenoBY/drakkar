import AppKit

extension NSView {
    /// True when a click at `windowPoint` would reach this view or one inside it, not a view on top.
    ///
    /// Tracking areas still see the moves under a dialog or menu over the view, which owns the
    /// cursor and hover there.
    package func receivesMouse(at windowPoint: NSPoint) -> Bool {
        guard let contentView = window?.contentView else { return false }
        // `hitTest(_:)` takes a point in the superview's space; the content view's own space is
        // flipped in Drakkar, so converting to it would mirror the point vertically.
        let point = contentView.superview?.convert(windowPoint, from: nil) ?? windowPoint
        return contentView.hitTest(point)?.isDescendant(of: self) == true
    }
}
