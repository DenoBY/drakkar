import AppKit
import SwiftUI

/// A status dot that fades out and in while something runs, as ``StatusDotView/pulses`` does; still
/// when the user asked for less motion.
struct PulsingDot: View {
    var color: Color
    var diameter: CGFloat
    @State private var faded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: diameter, height: diameter)
            .opacity(faded ? Double(Metrics.pulseOpacity) : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: Metrics.pulseHalfPeriod).repeatForever(autoreverses: true)) {
                    faded = true
                }
            }
    }
}

/// Lays a right click (or ⌃-click) on a SwiftUI row over it, for a ``PopupMenu`` at the pointer.
struct MenuClickArea: NSViewRepresentable {
    /// Names the row, such as `ws-3`, for VoiceOver and the scenarios that click it.
    var label: String
    /// Lets every other click through to the row's own controls under it, such as `copy | sync` and ×.
    var passesOtherClicks = false
    /// Opens the menu in the window, at the click in window coordinates.
    var open: (NSWindow, NSPoint) -> Void

    func makeNSView(context: Context) -> MenuClickView {
        MenuClickView()
    }

    func updateNSView(_ view: MenuClickView, context: Context) {
        view.label = label
        view.passesOtherClicks = passesOtherClicks
        view.open = open
    }
}

/// The view of ``MenuClickArea``: a right click or ⌃-click opens the row's menu; other clicks pass on.
///
/// VoiceOver's Show Menu opens it near the row's bottom left.
package final class MenuClickView: NSView {
    /// Names the row the view lies over.
    package var label = ""
    var passesOtherClicks = false
    var open: ((NSWindow, NSPoint) -> Void)?

    override package var isFlipped: Bool { true }

    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard passesOtherClicks else { return super.hitTest(point) }
        // Only a right click or ⌃-click stops here.
        guard let event = NSApp?.currentEvent else { return nil }
        let isMenuClick =
            event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        return isMenuClick ? super.hitTest(point) : nil
    }

    override package func rightMouseDown(with event: NSEvent) {
        openMenu(event)
    }

    override package func mouseDown(with event: NSEvent) {
        // ⌃-click is a right click on a Mac.
        if event.modifierFlags.contains(.control) { openMenu(event) } else { super.mouseDown(with: event) }
    }

    override package func menu(for event: NSEvent) -> NSMenu? { nil }

    override package func isAccessibilityElement() -> Bool { passesOtherClicks }

    override package func accessibilityRole() -> NSAccessibility.Role? { .group }

    override package func accessibilityLabel() -> String? { label }

    override package func accessibilityPerformShowMenu() -> Bool {
        guard let window, let open else { return false }
        // Where a right click near the row's start would open it: the menu leaves the name in sight.
        let point = NSPoint(x: min(Self.showMenuInset, bounds.midX), y: bounds.maxY)
        open(window, convert(point, to: nil))
        return true
    }

    /// Where Show Menu opens the menu: this far from the row's leading edge, at its bottom.
    private static let showMenuInset: CGFloat = 40

    private func openMenu(_ event: NSEvent) {
        guard let window else { return }
        open?(window, event.locationInWindow)
    }
}

/// The AppKit view under a SwiftUI control (``MenuAnchor``), for a ``PopupMenu`` to open under it.
@MainActor
final class MenuAnchorBox {
    weak var view: NSView?
}

/// Lays an empty AppKit view under a SwiftUI control and keeps it in `box`.
///
/// Only a view in a window takes the box: `ViewThatFits` also builds the variant it does not show, and
/// that one's view, never in a window, would leave the menu nowhere to open.
struct MenuAnchor: NSViewRepresentable {
    var box: MenuAnchorBox

    func makeNSView(context: Context) -> MenuAnchorView {
        let view = MenuAnchorView()
        view.box = box
        return view
    }

    func updateNSView(_ view: MenuAnchorView, context: Context) {
        view.box = box
        if view.window != nil { box.view = view }
    }
}

/// The view of ``MenuAnchor``: takes its box once it is in a window.
final class MenuAnchorView: NSView {
    weak var box: MenuAnchorBox?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { box?.view = self }
    }
}
