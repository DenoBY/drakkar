import AppKit
import DrakkarCore

/// The borderless window a submenu of a ``PopupMenu`` lives in: a child window of the menu's window, so
/// the submenu may reach past that window's edge, as a macOS submenu does.
///
/// It never becomes key: the window under the menus stays key and keeps them open, and the menu the
/// submenu opened from hands its keys on.
///
/// It has no window shadow: in dark appearance macOS draws a light rim with it, over the menu's own
/// `border-control` edge, and the submenu would stand out from the menu it opened from.
final class SubmenuPanel: NSPanel {
    init(frame: NSRect, appearance: NSAppearance?) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        self.appearance = appearance
        contentView = FlippedView(frame: NSRect(origin: .zero, size: frame.size))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Where the submenus of a ``PopupMenu`` go on screen.
package struct SubmenuPlacement {
    /// The side of the menu a submenu opens on while the screen has room there.
    package enum Side {
        case left, right
    }

    /// The side tried first.
    package var side: Side
    /// Room between the menu's edge and the submenu; negative overlaps them.
    package var gap: CGFloat

    /// On the left, 4 points off: Move to group on `WelcomeMore.dc.html` (`right: calc(100% + 10px)` of a
    /// row inset 6 in its menu).
    package static let left = SubmenuPlacement(side: .left, gap: 4)
    /// On the right, over the menu's edge by 2: a branch's actions in the branch menu
    /// (`Details.dc.html`: `left: 412px` beside a menu 400 wide at 14).
    package static let overlappingRight = SubmenuPlacement(side: .right, gap: -2)
    /// The submenu's top padding: its first entry is level with the row.
    static let rise: CGFloat = DesignTokens.Space.s6
    /// Stands in for the screen when the window has none, as in tests.
    static let anyScreen = NSRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000)

    /// Returns the submenu's frame, in screen coordinates, beside the menu it opens from.
    ///
    /// It goes on ``side`` of the menu, on the other side when the screen has no room there, its top entry
    /// level with the row; one that would leave the screen at the bottom moves up until it fits.
    ///
    /// - Parameters:
    ///   - row: The row the submenu opens from.
    ///   - menu: The menu the row is in.
    ///   - size: The submenu's size; a height over the screen's is cut to it.
    ///   - screen: The visible part of the screen.
    /// - Returns: The submenu's frame.
    func frame(beside row: NSRect, of menu: NSRect, size: NSSize, on screen: NSRect) -> NSRect {
        let right = menu.maxX + gap
        let left = menu.minX - gap - size.width
        let fitsRight = right + size.width <= screen.maxX
        let fitsLeft = left >= screen.minX
        let x: CGFloat
        switch side {
        case .right: x = fitsRight || !fitsLeft ? right : left
        case .left: x = fitsLeft || !fitsRight ? left : right
        }
        let height = min(size.height, screen.height)
        // Screen coordinates grow upwards.
        let top = min(row.maxY + Self.rise, screen.maxY)
        let y = max(top - height, screen.minY)
        return NSRect(x: min(max(x, screen.minX), screen.maxX - size.width), y: y, width: size.width, height: height)
    }
}
