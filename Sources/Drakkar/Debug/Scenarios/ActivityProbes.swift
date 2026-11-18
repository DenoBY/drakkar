#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI

extension UIProbe {
    /// The corner of background activities on screen in the status bar of `window`.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when no activity shows there.
    func activityCorner(in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        let corner = views(in: window).first { $0.accessibilityIdentifier() == "backgroundTasks" }
        guard let corner else { throw ScenarioCheckFailure(expected: "the corner of background tasks", actual: "none") }
        return corner
    }

    /// True while the status bar of `window` shows no corner of background activities.
    func hasNoActivityCorner(in window: NSWindow) -> Bool {
        !views(in: window).contains { $0.accessibilityIdentifier() == "backgroundTasks" }
    }

    /// The list of background activities open over the corner in `window`; `nil` while it is closed.
    func activityList(in window: NSWindow) -> NSView? {
        views(in: window).first { $0.accessibilityIdentifier() == ActivityPopover.identifier }
    }
}
#endif
