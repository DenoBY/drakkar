import AppKit
import DrakkarCore

/// Sizes of the Git log panel.
enum LogPanelMetrics {
    /// Branches 200 wide, details 260 by default (see `PanelLimits.gitColumns`); the log takes the rest.
    static let treePadding: CGFloat = DesignTokens.Space.s6
    static let treeRow: CGFloat = DesignTokens.Size.s24
    static let treeIndent: CGFloat = DesignTokens.Space.s16
    static let treeIcon: CGFloat = 16
    static let treeChevron: CGFloat = 10
    /// A row's fill stands this far in from the tree's edges, rounded, as the sidebar's rows do.
    static let treeRowInset: CGFloat = DesignTokens.Space.s4
    /// The filter bar: 34 tall per line, `padding: 0 8px`, chips 4 apart both ways, text field 110 to 220 wide.
    static let filterBar = Scale.length(34)
    static let filterGap: CGFloat = DesignTokens.Space.s4
    /// Least room between the last chip and Fetch and refresh.
    static let buttonGap: CGFloat = DesignTokens.Space.s8
    static let searchMinimum = Scale.length(110)
    static let searchMaximum = Scale.length(220)
    static let searchHeight: CGFloat = DesignTokens.Size.s26
    static let searchIcon: CGFloat = 12
    static let chipHeight: CGFloat = DesignTokens.Size.s26
    /// How long the branches column takes to close or open.
    static let treeSlide: TimeInterval = 0.2
    static let tableTop: CGFloat = DesignTokens.Space.s2
    /// The "No commits match" row: 40 tall, `padding: 0 16px`.
    static let emptyRow: CGFloat = DesignTokens.Size.s40
    /// Details: 14 at the sides; the message `padding: 10px 14px 12px`, 10 between its parts.
    static let detailsPadding = Scale.size(width: 14, height: 12)
    static let detailsGap: CGFloat = DesignTokens.Space.s10
    static let messageTop: CGFloat = DesignTokens.Space.s10
    /// The FILES line over the commit's files: 8 above, 24 tall for its buttons, 4 below; 6 under the last row.
    static let filesHeaderTop: CGFloat = DesignTokens.Space.s8
    static let filesHeader: CGFloat = DesignTokens.Size.s24
    static let filesHeaderBottom: CGFloat = DesignTokens.Space.s4
    static let filesBottom: CGFloat = DesignTokens.Space.s6
    /// Paths rows shown at once; typing finds the others.
    static let pathRowsLimit = 400
}
