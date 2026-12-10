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

    /// The row of the activity `summary` names, such as `Downloading Drakkar 0.1.3 · 54%`, in the open list.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the list is closed or has no such row.
    func activityRow(_ summary: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        guard let list = activityList(in: window) else {
            throw ScenarioCheckFailure(expected: "the list of background tasks", actual: "closed")
        }
        let row = UIProbe.subtree(list).first { $0.accessibilityLabel() == summary }
        guard let row else { throw ScenarioCheckFailure(expected: "the row of \(summary)", actual: "none") }
        return row
    }

    /// The list of background activities open over the corner in `window`; `nil` while it is closed.
    func activityList(in window: NSWindow) -> NSView? {
        views(in: window).first { $0.accessibilityIdentifier() == ActivityPopover.identifier }
    }
}
#endif
