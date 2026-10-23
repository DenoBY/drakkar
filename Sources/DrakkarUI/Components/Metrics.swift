import AppKit
import DrakkarCore

/// Sizes and text styles of the interface that the design tokens do not name yet.
///
/// They live in one place so they can move into `Design/tokens.json` without touching the views.
package enum Metrics {
    // MARK: - Window

    /// Default width of the sidebar, the same in every mode so it does not jump when the mode changes.
    package static let sidebarWidth: CGFloat = 280
    /// Widths the sidebar can be dragged between.
    package static let sidebarWidthRange: ClosedRange<CGFloat> = 200...480
    /// Width a dragged sidebar always leaves the work area.
    package static let workAreaMinWidth: CGFloat = 400
    /// Thickness of the invisible strip that drags a panel's edge; the visible line stays 1 pt.
    package static let resizeHandleThickness: CGFloat = 5
    /// Padding inside the sidebar.
    package static let sidebarPadding: CGFloat = 12
    /// Height of the inner tab strip above the panes.
    package static let tabStripHeight: CGFloat = 36
    /// Height of a pane header (`✻ claude  path  ● status`).
    package static let paneHeaderHeight: CGFloat = 26
    /// Height of the status bar at the bottom of the window.
    package static let statusBarHeight: CGFloat = 26
    /// Distance of the traffic lights from the left edge of the window.
    package static let trafficLightInset: CGFloat = 16
    /// Gap between the traffic lights.
    package static let trafficLightSpacing: CGFloat = 20

    // MARK: - Rows

    /// Workspace rows and the YOUR BRANCH row.
    package static let workspaceRowHeight: CGFloat = 44
    /// Tab rows under YOUR BRANCH.
    package static let subRowHeight: CGFloat = 26
    /// Mode items at the top of the sidebar and the bottom panel buttons.
    package static let modeRowHeight: CGFloat = 32
    /// Rows of a menu.
    package static let menuRowHeight: CGFloat = 28
    /// Header row of a menu (`TAB  ✻ fix-reattach`).
    package static let menuHeaderHeight: CGFloat = 26
    /// Width of the menu of a sidebar row.
    package static let rowMenuWidth: CGFloat = 240
    /// Width of the tab context menu.
    package static let tabMenuWidth: CGFloat = 230
    /// Width of the "+" new tab menu.
    package static let newTabMenuWidth: CGFloat = 260
    /// Width of a pane header's menu.
    package static let paneMenuWidth: CGFloat = 260
    /// Width of the Move to tab list under a pane header.
    package static let moveMenuWidth: CGFloat = 280
    /// Width of the branch menu in the title bar.
    package static let branchMenuWidth: CGFloat = 400
    /// Width of the ▾ list of a scrolling strip of window or project tabs.
    package static let allTabsMenuWidth: CGFloat = 280
    /// Width of the ▾ list of the file tabs in Files.
    package static let allFilesMenuWidth: CGFloat = 320

    // MARK: - Dialogs and notices

    /// Height of a dialog's title row.
    package static let dialogTitleHeight: CGFloat = 44
    /// Height of buttons in dialog footers.
    package static let dialogButtonHeight: CGFloat = 30
    /// Width of every in-app notice, so the stack at the bottom right keeps one edge.
    package static let noticeWidth: CGFloat = 400
    /// Distance of a notice from the window's right edge and from the status bar above which it sits.
    package static let noticeInset: CGFloat = 16
    /// Space between stacked notices.
    package static let noticeGap: CGFloat = 8
    /// How long a notice stays before it fades.
    package static let noticeLifetime: Duration = .seconds(6)
    /// A notice that stays until it is closed, such as "Drakkar lost touch with claude"; a day stands in for that.
    package static let untilClosedLifetime: Duration = .seconds(24 * 60 * 60)

    // MARK: - Marks

    /// Status dot in sidebar rows and project tabs.
    package static let dotLarge: CGFloat = 8
    /// Status dot on inner tabs, sub-rows and mode items.
    package static let dotMedium: CGFloat = 7
    /// Status dot in pane headers.
    package static let dotSmall: CGFloat = 6
    /// Stroke of the ring around an idle dot.
    package static let idleRingWidth: CGFloat = 1.5
    /// Width of the halo around a live working dot.
    package static let haloWidth: CGFloat = 3
    /// A pulsing dot fades to this opacity and back once a second (`@keyframes pulse { 50% { opacity: .35 } }`).
    package static let pulseOpacity: Float = 0.35
    package static let pulseHalfPeriod: CFTimeInterval = 0.5
    /// The ring around a dot whose event the user has not seen: its stroke, and the gap inside it
    /// (`outline: 1.5px solid; outline-offset: 1.5px`).
    package static let unseenRingWidth: CGFloat = 1.5
    package static let unseenRingGap: CGFloat = 1.5
    /// Stroke width of interface icons, in units of their 24-point grid.
    package static let iconStroke: CGFloat = 1.8
    /// Thickness of the accent line on top of the active inner tab.
    package static let activeTabLine: CGFloat = 2
    /// Size of the checkbox square.
    package static let checkboxSize: CGFloat = 14
}

/// Fonts of the interface between the token sizes, derived from the token styles.
package enum Typography {
    /// Tab rows, field text and pane text in chrome (12.5 pt).
    package static var row: NSFont { DesignTokens.Text.body.resized(to: 12.5) }
    /// Workspace names in rows of 12.5 pt, medium.
    package static var rowStrong: NSFont { DesignTokens.Text.bodyStrong.resized(to: 12.5) }
    /// Branch names and other mono text in chrome (12.5 pt).
    package static var monoRow: NSFont { DesignTokens.Text.code.nsFont }
    /// Primary buttons (12.5 pt, semibold).
    package static var button: NSFont { DesignTokens.Text.title.resized(to: 12.5) }
    /// Agent glyphs (`✻`, `❯`) next to names.
    package static var glyph: NSFont { DesignTokens.Text.body.resized(to: 14) }
    /// The large agent glyph above an empty state.
    package static var bigGlyph: NSFont { DesignTokens.Text.body.resized(to: 26) }
    /// Mono text of the in-app terminal and code (13 pt).
    package static var mono: NSFont { DesignTokens.Text.terminal.nsFont }
}

extension TextStyle {
    /// The font of this style at another size, keeping family and weight.
    package func resized(to size: Double) -> NSFont {
        let base = nsFont
        return NSFont(descriptor: base.fontDescriptor, size: size) ?? base
    }
}
