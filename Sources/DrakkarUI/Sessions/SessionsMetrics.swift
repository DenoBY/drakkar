import AppKit
import DrakkarCore

/// Sizes of the Sessions list.
enum SessionListMetrics {
    // MARK: - Filters row

    /// As tall as the inner tab strip, its controls on the strip's line; `padding: 0 16px; gap: 8px`.
    static let filtersHeight = Metrics.tabStripHeight
    static let filtersPadding: CGFloat = DesignTokens.Space.s16
    static let filtersGap: CGFloat = DesignTokens.Space.s8
    /// The text filter: `width: 280px; height: 28px; padding: 0 8px`, icon 13, × 18 with an 11 icon.
    static let queryWidth = Scale.length(280)
    static let queryHeight: CGFloat = DesignTokens.Space.s28
    static let queryPadding: CGFloat = DesignTokens.Space.s8
    static let queryIcon: CGFloat = 13
    static let clearSize: CGFloat = 18
    static let clearIcon: CGFloat = 11
    /// The Branch menu under its chip: `width: 300px`.
    static let branchMenuWidth = Scale.length(300)
    /// Toggles: 28 tall, `padding: 0 10px; gap: 6px`, a 12-point box with 3-point corners.
    static let toggleHeight: CGFloat = DesignTokens.Space.s28
    static let togglePadding: CGFloat = DesignTokens.Space.s10
    static let toggleGap: CGFloat = DesignTokens.Space.s6
    static let toggleBox: CGFloat = 12
    static let toggleBoxRadius: CGFloat = 3
    static let toggleBoxBorder: CGFloat = 1.5
    /// The tick: a 9-point icon in the 12-point box, stroke 3.5 on its 24-point grid.
    static let tickInset: CGFloat = 1.5
    static let tickStroke: CGFloat = 3.5

    // MARK: - List

    /// `padding: 4px 20px 16px`.
    static let listTop: CGFloat = DesignTokens.Space.s4
    static let listSide: CGFloat = DesignTokens.Space.s20
    static let listBottom: CGFloat = DesignTokens.Space.s16
    /// `Loading sessions from dev-1…` over the rows: `padding: 6px 26px` under the list's top.
    static let loadingInset = Scale.length(26)
    static let loadingPadding: CGFloat = DesignTokens.Space.s6
    /// Day heading: 30 tall, 8 above every heading but the first, `padding: 0 10px; gap: 8px`.
    static let headingHeight = Scale.length(30)
    static let headingGap: CGFloat = DesignTokens.Space.s8
    static let headingCountGap: CGFloat = DesignTokens.Space.s8
    /// Row: 32 tall, `padding: 0 10px; column-gap: 12px`.
    static let rowHeight = Scale.length(32)
    static let rowPadding: CGFloat = DesignTokens.Space.s10
    static let columnGap: CGFloat = DesignTokens.Space.s12
    /// Columns `16px … auto 150px 96px 100px 84px`.
    static let glyphColumn: CGFloat = DesignTokens.Space.s16
    static let branchColumn = Scale.length(150)
    static let messagesColumn = Scale.length(96)
    static let statusColumn = Scale.length(100)
    static let whenColumn = Scale.length(84)
    /// The `sdk` tag: `padding: 0 5px`, 4-point corners, 16 tall, 8 after the title.
    static let tagPadding = Scale.length(5)
    static let tagHeight: CGFloat = DesignTokens.Space.s16
    static let tagGap: CGFloat = DesignTokens.Space.s8
    /// The `ask` tag of a conversation about code: mono-tiny, `padding: 0 4px`, as tall as the `sdk` one; its code
    /// follows 8 after it.
    static let askTagPadding: CGFloat = DesignTokens.Space.s4
    /// The star slot after the title: 18 square, 6 after the title, a 13-point star.
    static let starSlot: CGFloat = 18
    static let starGap: CGFloat = DesignTokens.Space.s6
    static let starIcon: CGFloat = 13
    /// The right-click menu of a row.
    static let rowMenuWidth = Scale.length(232)
    /// Row buttons: 24 tall, `padding: 0 10px`, `gap: 6px`.
    static let actionHeight: CGFloat = DesignTokens.Space.s24
    static let actionPadding: CGFloat = DesignTokens.Space.s10
    static let actionGap: CGFloat = DesignTokens.Space.s6
    /// The rename field: 24 tall, `padding: 0 8px`.
    static let renamePadding: CGFloat = DesignTokens.Space.s8
    /// `↵ rename · Esc cancel` under the rename field: 4 below it, 6 above the row's bottom; the row grows by it.
    static let renameHintGap: CGFloat = DesignTokens.Space.s4
    static let renameHintHeight = CGFloat(DesignTokens.Text.monoSmall.lineHeight)
    static let renameHintBottom: CGFloat = DesignTokens.Space.s6
    static let renamingRowHeight =
        (rowHeight + actionHeight) / 2 + renameHintGap + renameHintHeight + renameHintBottom
    /// Branch mark and name: `gap: 6px`; status dot 8 and word: `gap: 6px`.
    static let markGap: CGFloat = DesignTokens.Space.s6
    /// Search highlights: 3-point corners.
    static let highlightRadius: CGFloat = 3
    /// Empty state: in the middle of the area and at least 24 from its top, `gap: 10px`, icon 22, Clear filters 28
    /// tall with `padding: 0 12px`.
    static let emptyMinTop: CGFloat = DesignTokens.Space.s24
    static let emptyGap: CGFloat = DesignTokens.Space.s10
    static let emptyIcon: CGFloat = 22
    static let emptyTitleHeight: CGFloat = DesignTokens.Space.s20
    /// Hints of every empty state: at most 420 wide, 18-point lines.
    static let emptyHintWidth = Scale.length(420)
    static let emptyHintLine = Scale.length(18)
    static let clearButtonHeight: CGFloat = DesignTokens.Space.s28
    static let clearButtonPadding: CGFloat = DesignTokens.Space.s12

    // MARK: - Fonts

    /// Branch names in rows: mono 11.5.
    static var branchFont: NSFont { DesignTokens.Text.monoHint.nsFont }
}

/// Sizes of the Session screen.
enum SessionScreenMetrics {
    /// Path bar: `min-height: 32px; padding: 0 16px 0 8px; gap: 6px`; back link 24 tall with
    /// `padding: 0 8px 0 4px`, chevron 14 and `gap: 4px`.
    static let pathHeight = Scale.length(32)
    static let pathLeft: CGFloat = DesignTokens.Space.s8
    static let pathGap: CGFloat = DesignTokens.Space.s6
    static let backHeight: CGFloat = DesignTokens.Space.s24
    static let backLeft: CGFloat = DesignTokens.Space.s4
    static let backRight: CGFloat = DesignTokens.Space.s8
    static let backChevron: CGFloat = 14
    static let backGap: CGFloat = DesignTokens.Space.s4
    /// The glyph before the title: `margin-left: 4px`.
    static let glyphMargin: CGFloat = DesignTokens.Space.s4
    /// The ★ toggle after the title: 22 square, `margin-left: 2px`, a 14-point star.
    static let favouriteButton: CGFloat = 22
    static let favouriteMargin: CGFloat = DesignTokens.Space.s2
    static let favouriteIcon: CGFloat = 14
    /// Session bar and find bar: `min-height: 38px; padding: 0 16px; gap: 10px` (find bar `gap: 8px`).
    static let barHeight = Scale.length(38)
    static let barPadding: CGFloat = DesignTokens.Space.s16
    static let barGap: CGFloat = DesignTokens.Space.s10
    static let findGap: CGFloat = DesignTokens.Space.s8
    /// Bar buttons: 28 tall, `padding: 0 10px` (Fork 12, Continue 14), icon 13, `gap: 6px`.
    static let buttonHeight: CGFloat = DesignTokens.Space.s28
    static let buttonPadding: CGFloat = DesignTokens.Space.s10
    static let forkPadding: CGFloat = DesignTokens.Space.s12
    static let continuePadding = Scale.length(14)
    static let buttonIcon: CGFloat = 13
    static let buttonGap: CGFloat = DesignTokens.Space.s6
    /// The find field: 300 wide; the match count at least 64 wide; arrows and × 26 square.
    static let findWidth = Scale.length(300)
    static let matchWidth = Scale.length(64)
    static let iconButton: CGFloat = 26
    static let arrowIcon: CGFloat = 13
    static let closeIcon: CGFloat = 12
    /// PROMPTS column: 340 wide by default, head 36 tall with `padding: 0 8px 0 14px`.
    static let promptsWidth = Scale.length(340)
    /// Widths the user may drag the PROMPTS column to.
    static let promptsWidthRange: ClosedRange<CGFloat> = 240...560
    /// Width a dragged PROMPTS column always leaves the conversation.
    static let transcriptMinWidth: CGFloat = 400
    static let promptsHead = Scale.length(36)
    static let promptsHeadLeft = Scale.length(14)
    static let promptsHeadRight: CGFloat = DesignTokens.Space.s8
    static let promptsCountGap: CGFloat = DesignTokens.Space.s6
    /// Between the ↑ and ↓ buttons: `gap: 4px`.
    static let promptsHeadGap: CGFloat = DesignTokens.Space.s4
    /// Prompt rows: list `padding: 8px; gap: 2px`, row `padding: 6px 8px`, number column 16, `gap: 6px`.
    static let promptsListPadding: CGFloat = DesignTokens.Space.s8
    static let promptGap: CGFloat = DesignTokens.Space.s2
    static let promptPaddingV: CGFloat = DesignTokens.Space.s6
    static let promptPaddingH: CGFloat = DesignTokens.Space.s8
    static let promptNumber: CGFloat = DesignTokens.Space.s16
    static let promptColumnGap: CGFloat = DesignTokens.Space.s6
    /// Text 18 a line, two lines at most; meta 16 under it after 2.
    static let promptLine = Scale.length(18)
    static let promptLines = 2
    static let promptMetaGap: CGFloat = DesignTokens.Space.s2
    static let promptMeta: CGFloat = DesignTokens.Space.s16
    /// The match badge: `padding: 0 5px`, 4-point corners.
    static let badgePadding = Scale.length(5)
}

/// Fonts of the Sessions mode between the token sizes.
enum SessionFonts {
    /// Bold text of accent buttons (Continue, Rename): 12 points, semibold.
    static var accentButton: NSFont { DesignTokens.Text.title.resized(to: DesignTokens.Text.small.size) }
    /// The match count of the find bar: mono 11.5.
    static var matchCount: NSFont { DesignTokens.Text.monoHint.nsFont }
    /// The note after the find bar's arrows: 11.5.
    static var findHint: NSFont { DesignTokens.Text.hint.nsFont }
}

/// Divider lines and borders of the Sessions mode: one point.
enum SessionLine {
    static let width: CGFloat = 1
}

/// Sizes of the status bars of the Sessions list and screen: `gap: 18px; padding: 0 14px`, as the
/// project's own bar (whose metrics are private to `SidebarView`).
enum SessionStatusMetrics {
    static let gap = Scale.length(18)
    static let padding = Scale.length(14)
    /// Labels carry a little slack on the right; the gap takes it back.
    static let labelSlack: CGFloat = 4
}
