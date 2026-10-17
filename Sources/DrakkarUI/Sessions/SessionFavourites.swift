import AppKit
import DrakkarCore
import DrakkarState

/// The menu command of favourite sessions, for the app menu's item (it has no shortcut).
///
/// The Sessions mode answers it while it has the keyboard: a terminal or the editor never sees
/// the item enabled.
@MainActor
@objc package protocol SessionMenuCommands {
    /// Stars or unstars the session open on the Session screen, or the selected row of the list.
    func toggleFavouriteSession(_ sender: Any?)
}

/// The star of favourite sessions: ★ in accent text, ☆ in a muted or brighter outline.
enum FavouriteStar {
    /// Draws the star into `rect`, filled when `isFavourite`.
    static func draw(in rect: NSRect, isFavourite: Bool, outline: RGBA = Theme.Color.textMuted) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let icon = Icon.star
        let scale = min(rect.width, rect.height) / 24
        let color = (isFavourite ? Theme.Color.accentText : outline).nsColor.cgColor
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        if isFavourite {
            context.addPath(icon.path)
            context.setFillColor(color)
            context.fillPath()
        }
        context.addPath(icon.path)
        context.setStrokeColor(color)
        context.setLineWidth(icon.strokeWidth)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }

    /// The menu item that stars or unstars a session.
    static func menuTitle(isFavourite: Bool) -> String {
        isFavourite ? "Remove from favourites" : "Add to favourites"
    }
}

/// The 22-point ★ toggle after the title of the Session screen.
///
/// It is the one control of the path bar, so it carries a tooltip.
final class FavouriteButton: NSControl {
    var onPress: (() -> Void)?
    private var isFavourite = false
    private var hovering = false

    func show(isFavourite: Bool) {
        guard isFavourite != self.isFavourite || toolTip == nil else { return }
        self.isFavourite = isFavourite
        toolTip = FavouriteStar.menuTitle(isFavourite: isFavourite)
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        typealias Dims = SessionScreenMetrics
        if hovering {
            Theme.Color.surfaceSelected.nsColor.setFill()
            let radius = DesignTokens.Radius.xs
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        let side = Dims.favouriteIcon
        FavouriteStar.draw(
            in: NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side),
            isFavourite: isFavourite,
            outline: hovering ? Theme.Color.textPrimary : Theme.Color.textMuted
        )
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

    override func mouseUp(with event: NSEvent) {
        // The second click of a double click would take the star off again.
        guard event.clickCount <= 1 else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func mouseDown(with event: NSEvent) {}

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { FavouriteStar.menuTitle(isFavourite: isFavourite) }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}
