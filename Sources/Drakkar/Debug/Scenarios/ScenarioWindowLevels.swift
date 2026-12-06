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

    /// True while ``uncovered(_:_:)`` holds the windows at their usual levels.
    private static var raised = false

    /// Brings the run's windows to their usual levels, `window` over the user's, while `body` runs, then puts them
    /// back behind; the app does not become active.
    ///
    /// For a picture or a film of a Markdown text: WebKit takes the page of a covered window for hidden and drops
    /// what it drew.
    static func uncovered(_ window: NSWindow, _ body: () async throws -> Void) async rethrows {
        raised = true
        for shown in NSApp.windows where shown.level.rawValue < NSWindow.Level.normal.rawValue {
            shown.level = NSWindow.Level(rawValue: shown.level.rawValue - drop)
        }
        // Over the windows of the app in front too, which a usual level of an app behind is not.
        window.level = .floating
        window.orderFrontRegardless()
        defer {
            raised = false
            lowerWindows()
        }
        try await body()
    }

    /// Drops each window still at a usual level; one AppKit raised again drops again.
    private static func lowerWindows() {
        guard !raised else { return }
        for window in NSApp.windows where window.level.rawValue >= NSWindow.Level.normal.rawValue + drop / 2 {
            window.level = NSWindow.Level(rawValue: window.level.rawValue + drop)
        }
    }
}
#endif
