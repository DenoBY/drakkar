import AppKit

/// How far the dragged edges of the project window may go.
///
/// The app keeps the size the user dragged to; these limits apply at every layout, so a window
/// made narrower or shorter later still leaves room for the work area.
package enum PanelLimits {
    /// The width to lay the sidebar out at.
    ///
    /// - Parameters:
    ///   - wanted: Width the user dragged to, `nil` for the default.
    ///   - totalWidth: Width of the sidebar and the work area together.
    /// - Returns: The width within `Metrics.sidebarWidthRange`, leaving the work area at least
    ///   `Metrics.workAreaMinWidth` unless that would take the sidebar under its narrowest.
    package static func sidebarWidth(_ wanted: Double?, totalWidth: CGFloat) -> CGFloat {
        let range = Metrics.sidebarWidthRange
        let widest = min(range.upperBound, totalWidth - Metrics.workAreaMinWidth)
        let width = wanted.map { CGFloat($0) } ?? Metrics.sidebarWidth
        return max(range.lowerBound, min(width, widest))
    }

    /// The height to lay the Git log out at.
    ///
    /// - Parameters:
    ///   - wanted: Height the user dragged to, `nil` for the default.
    ///   - areaHeight: Height of the Workspaces work area: tab strip, panes and the log.
    /// - Returns: The default height, at most half the area; or the dragged height, at least
    ///   `GitLogMetrics.minHeight` and leaving `GitLogMetrics.workAreaReserve` above for the tab
    ///   strip and the panes, which win in a very short window.
    package static func gitLogHeight(_ wanted: Double?, areaHeight: CGFloat) -> CGFloat {
        guard let wanted else { return max(0, min(GitLogMetrics.height, areaHeight / 2)) }
        let tallest = areaHeight - GitLogMetrics.workAreaReserve
        return max(0, min(max(CGFloat(wanted), GitLogMetrics.minHeight), tallest))
    }

    /// The width to lay out the CHANGED FILES column of the Review tab at.
    ///
    /// - Parameters:
    ///   - wanted: Width the user dragged to, `nil` for the default.
    ///   - totalWidth: Width of the column and the diff together.
    /// - Returns: The width within `ReviewMetrics.filesWidthRange`, leaving the diff at least
    ///   `ReviewMetrics.diffMinWidth` unless that would take the column under its narrowest.
    package static func reviewFilesWidth(_ wanted: Double?, totalWidth: CGFloat) -> CGFloat {
        let range = ReviewMetrics.filesWidthRange
        let widest = min(range.upperBound, totalWidth - ReviewMetrics.diffMinWidth)
        let width = wanted.map { CGFloat($0) } ?? ReviewMetrics.filesWidth
        return max(range.lowerBound, min(width, widest))
    }
}
