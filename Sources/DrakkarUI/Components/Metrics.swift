import AppKit
import DrakkarCore

/// Sizes and text styles of the interface, from the design tokens where they are shared.
///
/// A size that becomes shared moves into `Design/tokens.json` first; the views keep reading it here.
package enum Metrics {
    // MARK: - Window

    /// Default width of the sidebar, the same in every mode so it does not jump when the mode changes.
    package static let sidebarWidth: CGFloat = 280
    /// Widths the sidebar can be dragged between.
    package static let sidebarWidthRange: ClosedRange<CGFloat> = 200...480
    /// Default width of the right column while it holds the Ask panel.
    package static let askPanelWidth: CGFloat = 380
    /// Widths the Ask panel can be dragged between.
    package static let askPanelWidthRange: ClosedRange<CGFloat> = 300...560
    /// Default width of the right column while it holds the Changes panel alone.
    package static let changesPanelWidth: CGFloat = 320
    /// Widths it can be dragged between.
    package static let changesPanelWidthRange: ClosedRange<CGFloat> = 280...560
    package static let changesPanelShare: CGFloat = 0.45
    /// The least height of the Changes panel and of Ask, one over the other.
    package static let changesPanelMinHeight = Scale.length(220)
    package static let askPanelMinHeight = Scale.length(230)
    /// Width a dragged sidebar always leaves the work area.
    package static let workAreaMinWidth: CGFloat = 400
    /// Thickness of the invisible strip that drags a panel's edge; the visible line stays 1 pt.
    package static let resizeHandleThickness: CGFloat = 5
    /// Padding inside the sidebar.
    package static let sidebarPadding: CGFloat = DesignTokens.Space.s12
    /// Padding from the sidebar's divider, which takes a point of the panel's width.
    package static let sidebarTrailingPadding = sidebarPadding - 1
    /// Height of the inner tab strip above the panes.
    package static let tabStripHeight: CGFloat = DesignTokens.Size.tabStrip
    /// Top of a control `height` tall in the window's first row, centred on the inner tab strip's line (its bottom
    /// divider aside): the rail icons and the side panels' first rows stand level with the tabs.
    package static func tabStripLineTop(height: CGFloat) -> CGFloat {
        (tabStripHeight - 1 - height) / 2
    }
    /// Top of a side panel's content: its first row, `size-panel-header` tall, on the tab strip's line.
    package static var panelContentTop: CGFloat { tabStripLineTop(height: DesignTokens.Size.panelHeader) }
    /// Height of a pane header (`✻ claude  path  ● status`).
    package static let paneHeaderHeight: CGFloat = DesignTokens.Size.paneHeader
    /// Height of the status bar at the bottom of the window.
    package static let statusBarHeight: CGFloat = DesignTokens.Size.statusBar
    /// Side padding of the status bar: `padding: 0 14px`.
    package static let statusBarPadding: CGFloat = DesignTokens.Space.s14
    /// Between the groups of the status bar: `gap: 18px`.
    package static let statusBarGap: CGFloat = DesignTokens.Space.s18
    /// The bar of the main background activity in the corner of the status bar: `.pbar { width: 64px; height: 4px }`;
    /// only its width follows the interface's size.
    package static let activityBarWidth = Scale.length(64)
    package static let activityBarHeight: CGFloat = 4
    /// Distance of the traffic lights from the left edge of the window.
    package static let trafficLightInset: CGFloat = 16
    /// Gap between the traffic lights.
    package static let trafficLightSpacing: CGFloat = 20

    // MARK: - Rows

    /// Workspace rows and the YOUR BRANCH row.
    package static let workspaceRowHeight = CGFloat(DesignTokens.Size.row)
    /// Tab rows under YOUR BRANCH.
    package static let subRowHeight: CGFloat = DesignTokens.Size.subRow
    /// Rows of the Workspaces panel such as `+ New workspace`, and the bottom panel buttons.
    package static let modeRowHeight: CGFloat = DesignTokens.Size.modeRow
    /// Rows of a menu.
    package static let menuRowHeight: CGFloat = DesignTokens.Size.menuRow
    /// Header row of a menu (`TAB  ✻ fix-reattach`).
    package static let menuHeaderHeight: CGFloat = DesignTokens.Size.menuHeader
    /// Width of the menu of a sidebar row.
    package static let rowMenuWidth = Scale.length(240)
    /// Widest the menu of one branch in the title bar grows to fit `Merge '…' into 'main'` (board Main, branch menu).
    package static let branchMenuMaxWidth = Scale.length(360)
    /// Width of the tab context menu.
    package static let tabMenuWidth = Scale.length(230)
    /// Width of the "+" new tab menu.
    package static let newTabMenuWidth = Scale.length(260)
    /// Width of a pane header's menu.
    package static let paneMenuWidth = Scale.length(260)
    /// Width of the Move to tab list under a pane header.
    package static let moveMenuWidth = Scale.length(280)
    /// Width of the branch menu in the title bar.
    package static let branchMenuWidth = Scale.length(400)
    /// Width of the ▾ list of a scrolling strip of window or project tabs.
    package static let allTabsMenuWidth = Scale.length(280)

    // MARK: - Dialogs and notices

    /// Height of a dialog's title row.
    package static let dialogTitleHeight: CGFloat = DesignTokens.Size.dialogTitle
    /// Height of buttons in dialog footers.
    package static let dialogButtonHeight = CGFloat(DesignTokens.Size.button)
    /// Width of every in-app notice, so the stack at the bottom right keeps one edge.
    package static let noticeWidth: CGFloat = DesignTokens.Size.notice
    /// Distance of a notice from the window's right edge and from the status bar above which it sits.
    package static let noticeInset: CGFloat = DesignTokens.Space.s16
    /// Space between stacked notices.
    package static let noticeGap: CGFloat = DesignTokens.Space.s8

    // MARK: - Marks

    /// Status dot in sidebar rows and project tabs.
    package static let dotLarge: CGFloat = 8
    /// Status dot on inner tabs, sub-rows and the Workspaces button of the mode rail.
    package static let dotMedium: CGFloat = 7
    /// Status dot in pane headers.
    package static let dotSmall: CGFloat = 6
    /// Stroke of the ring around an idle dot.
    package static let idleRingWidth: CGFloat = 1.5
    /// Width of the halo around a live working dot.
    package static let haloWidth = CGFloat(DesignTokens.Shadow.workingHalo.spread)
    /// A pulsing dot fades to this opacity and back once a second (`@keyframes pulse { 50% { opacity: .35 } }`).
    package static let pulseOpacity = Float(DesignTokens.Opacity.pulse)
    package static let pulseHalfPeriod: CFTimeInterval = 0.5
    /// The ring around a dot whose event the user has not seen: its stroke, and the dark gap inside it.
    ///
    /// It draws past the dot's bounds, so rows keep their places (`outline: 2px solid; outline-offset: 2px`).
    package static let unseenRingWidth: CGFloat = 2
    package static let unseenRingGap: CGFloat = 2
    /// The ring of a waiting dot as a share of its diameter: 2 round an 8-point dot.
    package static let waitingRingShare: CGFloat = 0.25
    /// Width of every border, divider and outline.
    package static let borderWidth: CGFloat = 1
    /// Stroke width of interface icons, in units of their 24-point grid.
    package static let iconStroke: CGFloat = 1.8
    /// Thickness of the accent line on top of the active inner tab.
    package static let activeTabLine = CGFloat(-DesignTokens.Shadow.tabActive.offsetY)
    /// Size of the checkbox square.
    package static let checkboxSize: CGFloat = 14
}

/// Fonts of the interface between the token sizes, derived from the token styles.
package enum Typography {
    /// Tab rows, field text and pane text in chrome (12.5 pt).
    package static var row: NSFont { DesignTokens.Text.row.nsFont }
    /// ``row`` with digits of one width, so dates and times stack in an even column.
    package static var rowDigits: NSFont {
        let font = row
        // swiftlint:disable:next font_mixed_by_hand - a style's size with digits of one width
        return .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
    }
    /// The caption (11 pt) with digits of one width, so a number that changes in place does not jump.
    package static var captionDigits: NSFont {
        // swiftlint:disable:next font_mixed_by_hand - a style's size with digits of one width
        .monospacedDigitSystemFont(ofSize: DesignTokens.Text.caption.nsFont.pointSize, weight: .regular)
    }
    /// Branch names and other mono text in chrome (12.5 pt); code itself keeps ``DesignTokens/Text/code``.
    package static var monoRow: NSFont { DesignTokens.Text.monoRow.nsFont }
    /// Primary buttons (12.5 pt, semibold).
    package static var button: NSFont { DesignTokens.Text.button.nsFont }
    /// Agent glyphs (`✻`, `❯`) next to names.
    package static var glyph: NSFont { DesignTokens.Text.bodyLarge.nsFont }
    /// The large agent glyph above an empty state.
    package static var bigGlyph: NSFont { DesignTokens.Text.glyphLarge.nsFont }
    /// Mono text of the in-app terminal and code (13 pt), at its own size.
    package static var mono: NSFont { DesignTokens.Text.terminal.nsFont }
}
