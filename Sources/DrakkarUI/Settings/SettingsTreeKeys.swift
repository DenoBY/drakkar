import AppKit
import DrakkarState
import SwiftUI

extension View {
    /// Passes the arrows and ↵ to `press` while `isActive`, the view is in its window and nothing there is being typed in.
    ///
    /// It listens to the window, not to a focus of its own: a click on a row of the tree gives no focus, and a key
    /// that does not apply goes on untouched to the field or editor it was meant for.
    func treeKeys(isActive: Bool, press: @escaping (TreeKey) -> Void) -> some View {
        background(TreeKeysArea(isActive: isActive, press: press).accessibilityHidden(true))
    }
}

private struct TreeKeysArea: NSViewRepresentable {
    var isActive: Bool
    var press: (TreeKey) -> Void

    func makeNSView(context: Context) -> TreeKeysView {
        TreeKeysView()
    }

    func updateNSView(_ view: TreeKeysView, context: Context) {
        view.isActive = isActive
        view.press = press
    }
}

/// Holds the key monitor of ``View/treeKeys(isActive:press:)`` for as long as it lies in a window.
final class TreeKeysView: NSView {
    var isActive = false
    var press: ((TreeKey) -> Void)?
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let key = self.key(of: event) else { return event }
            self.press?(key)
            return nil
        }
    }

    /// The key of the tree that `event` presses; `nil` when it belongs to something else.
    func key(of event: NSEvent) -> TreeKey? {
        guard isActive, let window, event.window === window, !(window.firstResponder is NSText) else { return nil }
        if let key = event.treeKey { return key }
        let isPlainReturn =
            Self.returnKeys.contains(event.keyCode)
            && event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
        // ↵ held down would flicker the row open and closed.
        return isPlainReturn && !event.isARepeat ? .enter : nil
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    isolated deinit {
        stop()
    }

    /// Return and the keypad's Enter.
    private static let returnKeys: Set<UInt16> = [36, 76]
}
