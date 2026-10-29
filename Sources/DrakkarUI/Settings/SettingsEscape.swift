import AppKit
import SwiftUI

extension View {
    /// Runs `action` on Esc while `isActive` and the view is shown, and keeps the key from the window: an
    /// open menu or list closes first, before a sheet's Cancel or a field's revert hears Esc.
    func closesOnEscape(when isActive: Bool = true, _ action: @escaping () -> Void) -> some View {
        modifier(EscapeKeyMonitor(isActive: isActive, action: action))
    }
}

private struct EscapeKeyMonitor: ViewModifier {
    var isActive: Bool
    var action: () -> Void
    @State private var monitor = EscapeMonitor()

    func body(content: Content) -> some View {
        content
            .onAppear {
                monitor.action = action
                if isActive { monitor.start() }
            }
            .onChange(of: isActive) { _, active in
                monitor.action = action
                if active { monitor.start() } else { monitor.stop() }
            }
            .onDisappear { monitor.stop() }
    }
}

/// The key monitor of ``EscapeKeyMonitor``, kept across the view's updates.
@MainActor
private final class EscapeMonitor {
    var action: () -> Void = {}
    private var monitor: Any?
    private static let escape: UInt16 = 53

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == Self.escape, event.window === NSApp.keyWindow else { return event }
            self.action()
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}
