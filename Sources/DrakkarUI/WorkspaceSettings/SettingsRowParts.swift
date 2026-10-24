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
    /// Names the row, such as `ws-3`, for the scenarios that click it.
    var label: String
    /// Opens the menu in the window, at the click in window coordinates.
    var open: (NSWindow, NSPoint) -> Void

    func makeNSView(context: Context) -> MenuClickView {
        MenuClickView()
    }

    func updateNSView(_ view: MenuClickView, context: Context) {
        view.label = label
        view.open = open
    }
}

/// The view of ``MenuClickArea``: a right click or ⌃-click opens the row's menu; other clicks pass on.
package final class MenuClickView: NSView {
    /// Names the row the view lies over.
    package var label = ""
    var open: ((NSWindow, NSPoint) -> Void)?

    override package func rightMouseDown(with event: NSEvent) {
        openMenu(event)
    }

    override package func mouseDown(with event: NSEvent) {
        // ⌃-click is a right click on a Mac.
        if event.modifierFlags.contains(.control) { openMenu(event) } else { super.mouseDown(with: event) }
    }

    override package func menu(for event: NSEvent) -> NSMenu? { nil }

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
struct MenuAnchor: NSViewRepresentable {
    var box: MenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        box.view = view
    }
}
