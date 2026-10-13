import AppKit
import DrakkarCore

/// Sizes of the Sessions list, read off `AllSessions.dc.html`.
enum SessionListMetrics {
    // MARK: - Filters row

    /// `min-height: 44px; padding: 0 16px; gap: 8px`.
    static let filtersHeight: CGFloat = 44
    static let filtersPadding: CGFloat = 16
    static let filtersGap: CGFloat = 8
    /// The text filter: `width: 280px; height: 28px; padding: 0 8px`, icon 13, × 18 with an 11 icon.
    static let queryWidth: CGFloat = 280
    static let queryHeight: CGFloat = 28
    static let queryPadding: CGFloat = 8
    static let queryIcon: CGFloat = 13
    static let clearSize: CGFloat = 18
    static let clearIcon: CGFloat = 11
    /// The Branch menu under its chip.
    static let branchMenuWidth: CGFloat = 320
    /// Toggles: 28 tall, `padding: 0 10px; gap: 6px`, a 12-point box with 3-point corners.
    static let toggleHeight: CGFloat = 28
    static let togglePadding: CGFloat = 10
    static let toggleGap: CGFloat = 6
    static let toggleBox: CGFloat = 12
    static let toggleBoxRadius: CGFloat = 3
    static let toggleBoxBorder: CGFloat = 1.5
    /// The tick: a 9-point icon in the 12-point box, stroke 3.5 on its 24-point grid.
    static let tickInset: CGFloat = 1.5
    static let tickStroke: CGFloat = 3.5

    // MARK: - List

    /// `padding: 4px 20px 16px`.
    static let listTop: CGFloat = 4
    static let listSide: CGFloat = 20
    static let listBottom: CGFloat = 16
    /// Day heading: 30 tall, 8 above every heading but the first, `padding: 0 10px; gap: 8px`.
    static let headingHeight: CGFloat = 30
    static let headingGap: CGFloat = 8
    static let headingCountGap: CGFloat = 8
    /// Letter spacing of the heading: `.1em` of 11 points.
    static let headingKern: CGFloat = 1.1
    /// Row: 32 tall, `padding: 0 10px; column-gap: 12px`.
    static let rowHeight: CGFloat = 32
    static let rowPadding: CGFloat = 10
    static let columnGap: CGFloat = 12
    /// Columns `16px … auto 150px 96px 100px 84px`.
    static let glyphColumn: CGFloat = 16
    static let branchColumn: CGFloat = 150
    static let messagesColumn: CGFloat = 96
    static let statusColumn: CGFloat = 100
    static let whenColumn: CGFloat = 84
    /// The `sdk` tag: `padding: 0 5px`, 4-point corners, 16 tall, 8 after the title.
    static let tagPadding: CGFloat = 5
    static let tagHeight: CGFloat = 16
    static let tagGap: CGFloat = 8
    /// The star slot after the title (`SessionFavourites.dc.html`): 18 square, 6 after the title,
    /// a 13-point star.
    static let starSlot: CGFloat = 18
    static let starGap: CGFloat = 6
    static let starIcon: CGFloat = 13
    /// The right-click menu of a row.
    static let rowMenuWidth: CGFloat = 232
    /// Row buttons: 24 tall, `padding: 0 10px`, `gap: 6px`; Esc has `padding: 0 8px`.
    static let actionHeight: CGFloat = 24
    static let actionPadding: CGFloat = 10
    static let escPadding: CGFloat = 8
    static let actionGap: CGFloat = 6
    /// The rename field: 24 tall, `padding: 0 8px`.
    static let renamePadding: CGFloat = 8
    /// Branch mark and name: `gap: 6px`; status dot 8 and word: `gap: 6px`.
    static let markGap: CGFloat = 6
    /// Search highlights: 3-point corners.
    static let highlightRadius: CGFloat = 3
    /// Empty state: 160 from the top, `gap: 10px`, icon 22, Clear filters 28 tall with `padding: 0 12px`.
    static let emptyTop: CGFloat = 160
    static let emptyGap: CGFloat = 10
    static let emptyIcon: CGFloat = 22
    static let emptyTitleHeight: CGFloat = 20
    static let emptyHintHeight: CGFloat = 16
    /// The hint of No favourite sessions yet: at most 420 wide, 18-point lines.
    static let emptyHintWidth: CGFloat = 420
    static let emptyHintLine: CGFloat = 18
    static let clearButtonHeight: CGFloat = 28
    static let clearButtonPadding: CGFloat = 12

    // MARK: - Fonts

    /// Branch names in rows: mono 11.5.
    static var branchFont: NSFont { DesignTokens.Text.monoSmall.resized(to: 11.5) }
}

/// Sizes of the Session screen, read off `Session.dc.html`.
enum SessionScreenMetrics {
    /// Path bar: `min-height: 32px; padding: 0 16px 0 8px; gap: 6px`; back link 24 tall with
    /// `padding: 0 8px 0 4px`, chevron 14 and `gap: 4px`.
    static let pathHeight: CGFloat = 32
    static let pathLeft: CGFloat = 8
    static let pathGap: CGFloat = 6
    static let backHeight: CGFloat = 24
    static let backLeft: CGFloat = 4
    static let backRight: CGFloat = 8
    static let backChevron: CGFloat = 14
    static let backGap: CGFloat = 4
    /// The glyph before the title: `margin-left: 4px`.
    static let glyphMargin: CGFloat = 4
    /// The ★ toggle after the title: 22 square, `margin-left: 2px`, a 14-point star.
    static let favouriteButton: CGFloat = 22
    static let favouriteMargin: CGFloat = 2
    static let favouriteIcon: CGFloat = 14
    /// Session bar and find bar: `min-height: 38px; padding: 0 16px; gap: 10px` (find bar `gap: 8px`).
    static let barHeight: CGFloat = 38
    static let barPadding: CGFloat = 16
    static let barGap: CGFloat = 10
    static let findGap: CGFloat = 8
    /// Bar buttons: 28 tall, `padding: 0 10px` (Fork 12, Continue 14), icon 13, `gap: 6px`.
    static let buttonHeight: CGFloat = 28
    static let buttonPadding: CGFloat = 10
    static let forkPadding: CGFloat = 12
    static let continuePadding: CGFloat = 14
    static let buttonIcon: CGFloat = 13
    static let buttonGap: CGFloat = 6
    /// A button that cannot run now is drawn at half strength.
    static let disabledAlpha: CGFloat = 0.5
    /// The find field: 300 wide; the match count at least 64 wide; arrows and × 26 square.
    static let findWidth: CGFloat = 300
    static let matchWidth: CGFloat = 64
    static let iconButton: CGFloat = 26
    static let arrowIcon: CGFloat = 13
    static let closeIcon: CGFloat = 12
    /// PROMPTS column: 272 wide, head 36 tall with `padding: 0 8px 0 14px`.
    static let promptsWidth: CGFloat = 272
    static let promptsHead: CGFloat = 36
    static let promptsHeadLeft: CGFloat = 14
    static let promptsHeadRight: CGFloat = 8
    static let promptsCountGap: CGFloat = 6
    /// Between the ↑ and ↓ buttons: `gap: 4px`.
    static let promptsHeadGap: CGFloat = 4
    /// Prompt rows: list `padding: 8px; gap: 2px`, row `padding: 6px 8px`, number column 16, `gap: 6px`.
    static let promptsListPadding: CGFloat = 8
    static let promptGap: CGFloat = 2
    static let promptPaddingV: CGFloat = 6
    static let promptPaddingH: CGFloat = 8
    static let promptNumber: CGFloat = 16
    static let promptColumnGap: CGFloat = 6
    /// Text 18 a line, two lines at most; meta 16 under it after 2.
    static let promptLine: CGFloat = 18
    static let promptLines = 2
    static let promptMetaGap: CGFloat = 2
    static let promptMeta: CGFloat = 16
    /// The match badge: `padding: 0 5px`, 4-point corners.
    static let badgePadding: CGFloat = 5
    /// Key legend: `padding: 10px 14px`, 18 a line, `column-gap: 10px`.
    static let legendPaddingV: CGFloat = 10
    static let legendPaddingH: CGFloat = 14
    static let legendLine: CGFloat = 18
    static let legendGap: CGFloat = 10
}

/// Fonts of the Sessions boards between the token sizes.
enum SessionFonts {
    /// Bold text of accent buttons (Continue, Rename): 12 points, semibold.
    static var accentButton: NSFont { DesignTokens.Text.title.resized(to: 12) }
    /// The match count of the find bar: mono 11.5.
    static var matchCount: NSFont { DesignTokens.Text.monoSmall.resized(to: 11.5) }
    /// The note after the find bar's arrows: 11.5.
    static var findHint: NSFont { DesignTokens.Text.caption.resized(to: 11.5) }
}

/// Divider lines and borders of the boards: one point.
enum SessionLine {
    static let width: CGFloat = 1
}

/// Sizes of the status bars of the Sessions mode, from the status bar of `AllSessions.dc.html` and
/// `Session.dc.html`: `gap: 18px; padding: 0 14px`, as the project's own bar (whose metrics are
/// private to `SidebarView`).
enum SessionStatusMetrics {
    static let gap: CGFloat = 18
    static let padding: CGFloat = 14
    /// Labels carry a little slack on the right; the gap takes it back.
    static let labelSlack: CGFloat = 4
}
