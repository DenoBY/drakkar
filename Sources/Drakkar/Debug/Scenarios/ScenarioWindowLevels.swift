#if DEBUG
import AppKit

/// Keeps a scenario's windows under every window of the user's apps, just over the desktop: the run never
/// covers the screen the user works on.
///
/// Each window that shows at a usual level drops by the same amount, so the scenario's windows keep their
/// order among themselves (a dialog over its window, a panel over both). Nothing else changes for them:
/// presses go through accessibility, events straight to the window, and `screencapture -l` takes a window
/// whatever covers it.
@MainActor
enum ScenarioWindowLevels {
    /// How far a window drops: from ``NSWindow/Level/normal`` to just over the desktop's icons.
    private static let drop = Int(CGWindowLevelForKey(.desktopIconWindow)) + 1 - NSWindow.Level.normal.rawValue

    /// Lowers every window from now on, the ones AppKit shows later too.
    static func keepBehind() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didUpdateNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { lowerWindows() }
        }
    }

    /// Drops each window still at a usual level; one AppKit raised again drops again.
    private static func lowerWindows() {
        for window in NSApp.windows where window.level.rawValue >= NSWindow.Level.normal.rawValue + drop / 2 {
            window.level = NSWindow.Level(rawValue: window.level.rawValue + drop)
        }
    }
}
#endif
