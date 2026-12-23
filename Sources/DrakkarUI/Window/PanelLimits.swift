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

    /// The width to lay the right column out at while it holds the Ask panel.
    ///
    /// - Parameters:
    ///   - wanted: Width the user dragged to, `nil` for the default.
    ///   - totalWidth: Width of the column and the work area left of it together.
    /// - Returns: The width within `Metrics.askPanelWidthRange`, leaving the work area at least
    ///   `Metrics.workAreaMinWidth` unless that would take the column under its narrowest.
    package static func askPanelWidth(_ wanted: Double?, totalWidth: CGFloat) -> CGFloat {
        columnWidth(wanted ?? Metrics.askPanelWidth, in: Metrics.askPanelWidthRange, totalWidth: totalWidth)
    }

    /// The width to lay the right column out at while it holds the Changes panel alone, as
    /// ``askPanelWidth(_:totalWidth:)`` keeps it in `Metrics.changesPanelWidthRange`.
    package static func changesPanelWidth(_ wanted: Double?, totalWidth: CGFloat) -> CGFloat {
        columnWidth(wanted ?? Metrics.changesPanelWidth, in: Metrics.changesPanelWidthRange, totalWidth: totalWidth)
    }

    private static func columnWidth(_ wanted: CGFloat, in range: ClosedRange<CGFloat>, totalWidth: CGFloat) -> CGFloat {
        max(range.lowerBound, min(wanted, range.upperBound, totalWidth - Metrics.workAreaMinWidth))
    }

    /// The height of the Changes panel over Ask in the right column.
    ///
    /// - Parameters:
    ///   - share: Share of the column the user dragged Changes to, `nil` for the default 45%.
    ///   - columnHeight: Height of the column.
    /// - Returns: The height, leaving each panel its least; `nil` in a column too low for both.
    package static func changesHeight(_ share: Double?, columnHeight: CGFloat) -> CGFloat? {
        let tallest = columnHeight - Metrics.askPanelMinHeight - Metrics.borderWidth
        guard tallest >= Metrics.changesPanelMinHeight else { return nil }
        return min(max((columnHeight * (share ?? 0.45)).rounded(), Metrics.changesPanelMinHeight), tallest)
    }

    /// Whether the sidebar goes as a panel comes in the right column: the column at its narrowest and the work area do
    /// not fit beside it.
    ///
    /// - Parameters:
    ///   - panelsWidth: Width between the rails.
    ///   - sidebarWidth: Width the sidebar is laid out at.
    ///   - narrowest: The narrowest the column gets.
    /// - Returns: True when the sidebar must go.
    package static func columnHidesSidebar(panelsWidth: CGFloat, sidebarWidth: CGFloat, narrowest: CGFloat) -> Bool {
        panelsWidth - sidebarWidth - narrowest < Metrics.workAreaMinWidth
    }

    /// The width to lay the Session screen's PROMPTS column out at.
    ///
    /// - Parameters:
    ///   - wanted: Width the user dragged to, `nil` for the default.
    ///   - totalWidth: Width of the conversation and the column together.
    /// - Returns: The width within `SessionScreenMetrics.promptsWidthRange`, leaving the conversation at
    ///   least `SessionScreenMetrics.transcriptMinWidth` unless that would take the column under its narrowest.
    package static func sessionPromptsWidth(_ wanted: Double?, totalWidth: CGFloat) -> CGFloat {
        let range = SessionScreenMetrics.promptsWidthRange
        let widest = min(range.upperBound, totalWidth - SessionScreenMetrics.transcriptMinWidth)
        let width = wanted.map { CGFloat($0) } ?? SessionScreenMetrics.promptsWidth
        return max(range.lowerBound, min(width, widest))
    }

    /// The height to lay the Git log out at.
    ///
    /// - Parameters:
    ///   - wanted: Height the user dragged to, `nil` for the default.
    ///   - areaHeight: Height of the current mode's work area and the log together.
    /// - Returns: The default height, at most half the area; or the dragged height, at least
    ///   `GitLogMetrics.minHeight` and leaving `GitLogMetrics.workAreaReserve` above for the work
    ///   area, which wins in a very short window.
    package static func gitLogHeight(_ wanted: Double?, areaHeight: CGFloat) -> CGFloat {
        guard let wanted else { return max(0, min(GitLogMetrics.height, areaHeight / 2)) }
        let tallest = areaHeight - GitLogMetrics.workAreaReserve
        return max(0, min(max(CGFloat(wanted), GitLogMetrics.minHeight), tallest))
    }

    /// The widths of the Git log's branches and details columns.
    ///
    /// - Parameters:
    ///   - tree: Branches width the user dragged to, `nil` for the default.
    ///   - details: Details width the user dragged to, `nil` for the default.
    ///   - totalWidth: Width of the whole panel.
    /// - Returns: Details within 220 and half the panel; branches within 120 and 40% of it; the log
    ///   keeps at least 200 unless the panel is too narrow for that.
    package static func gitColumns(
        tree: Double?,
        details: Double?,
        totalWidth: CGFloat
    ) -> (tree: CGFloat, details: CGFloat) {
        let minLog: CGFloat = 200
        let detailsWanted = details.map { CGFloat($0) } ?? 260
        let detailsWidth = max(220, min(detailsWanted, totalWidth / 2))
        let treeWanted = tree.map { CGFloat($0) } ?? 200
        let treeWidest = max(120, min(totalWidth * 0.4, totalWidth - detailsWidth - minLog))
        let treeWidth = max(120, min(treeWanted, treeWidest))
        return (treeWidth, detailsWidth)
    }

    /// The height of the files of the Git log's selected commit, at the top of the details column.
    ///
    /// - Parameters:
    ///   - share: Share of the column the user dragged the files to, `nil` for the default 70%.
    ///   - height: Height of the details column.
    /// - Returns: At least 60, leaving the message below at least 80, which wins in a very short column.
    package static func gitCommitFiles(share: Double?, height: CGFloat) -> CGFloat {
        let wanted = height * CGFloat(share ?? 0.7)
        return max(0, min(max(wanted, 60), height - 80))
    }
}
