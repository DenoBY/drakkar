import AppKit

/// The window of a UI test: past the edge of every display, so a test that orders it in, or code that
/// does, as a Git dialog does, never shows it over the user's work.
///
/// macOS moves a titled window back onto a display when it orders it in; this one keeps its frame. A
/// submenu's window is not placed beside it but on the main display, as the window is on none: a test
/// that opens a submenu keeps a plain window on a display that nothing orders in, which shows no child
/// windows.
final class OffscreenWindow: NSWindow {
    /// Further down and left than any arrangement of displays reaches.
    static let origin = NSPoint(x: -30_000, y: -30_000)

    /// Creates a window with a content area of `size`, kept when it closes.
    ///
    /// - Parameters:
    ///   - size: The size of the content area.
    ///   - styleMask: The window's style; titled by default.
    init(size: NSSize, styleMask: NSWindow.StyleMask = [.titled]) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        // Ordering a window in or out starts an animation that waits on a dispatch thread for a main run loop the
        // tests never run: 64 such windows take every thread of the pool, and every process run stalls with it.
        animationBehavior = .none
        // The origin given to init is not kept: macOS places a new window itself.
        setFrameOrigin(Self.origin)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
