import AppKit
import DrakkarCore

/// Sizes of Welcome and the first run (1200×760 window).
enum WelcomeMetrics {
    /// The chevron of Open folder ▾.
    static let openChevron: CGFloat = 10
    static let windowSize = NSSize(width: 1200, height: 760)
    static let minimumSize = NSSize(width: 820, height: 520)

    // MARK: - Sidebar

    /// `flex: 1 1 240px`; the main area takes the rest.
    static let sidebarWidth = Scale.length(240)
    /// `padding: 20px 12px 12px`.
    static let sidebarTop: CGFloat = DesignTokens.Space.s20
    /// Brand row: `padding: 0 8px 20px`, a 44×36 mark, `gap: 12px`.
    static let brandInset: CGFloat = DesignTokens.Space.s8
    static let brandBottom: CGFloat = DesignTokens.Space.s20
    static let brandMark = NSSize(width: 44, height: 36)
    static let brandGap: CGFloat = DesignTokens.Space.s12
    /// Sidebar items: 32 tall, `padding: 0 10px`, `gap: 10px`, 15-point icons.
    static let navHeight: CGFloat = DesignTokens.Size.s32
    static let navPadding: CGFloat = DesignTokens.Space.s10
    static let navIcon: CGFloat = 15
    /// Between Projects and the MACHINES group.
    static let machinesTop: CGFloat = DesignTokens.Space.s8
    static let settingsIcon: CGFloat = 16
    /// The Settings row sits under a divider: `padding-top: 8px`.
    static let footerTop: CGFloat = DesignTokens.Space.s8

    // MARK: - First run

    /// The column: `max-width: 600px; padding: 32px 24px`.
    static let firstRunWidth = Scale.length(600)
    static let firstRunPadding = Scale.size(width: 24, height: 32)
    /// The big mark, 90×64.
    static let firstRunMark = NSSize(width: 90, height: 64)
    /// `margin-top` of the warning, the button and the found list.
    static let warningGap: CGFloat = DesignTokens.Space.s20
    static let buttonGap: CGFloat = DesignTokens.Space.s24
    static let foundGap = Scale.length(40)
    /// The warning that the agent's program is missing: 36 tall, `padding: 4px 12px`, `gap: 10px`, an 8-point spacer before the links.
    static let warningHeight: CGFloat = DesignTokens.Size.s36
    static let warningPadding: CGFloat = DesignTokens.Space.s12
    static let warningGap2: CGFloat = DesignTokens.Space.s10
    static let warningSpacer: CGFloat = DesignTokens.Space.s8
    /// Found rows: 48 tall; their heading row `padding: 0 12px 8px`, 20 tall.
    static let foundRowHeight = Scale.length(48)
    static let foundHeadingHeight: CGFloat = DesignTokens.Size.s28
    static let rowPadding: CGFloat = DesignTokens.Space.s12
    static let whenWidth: CGFloat = DesignTokens.Size.s28

    // MARK: - Buttons and fields

    /// Open folder: 34 tall, `padding: 0 14px`, 14-point icon, `gap: 8px`.
    static let primaryHeight = Scale.length(34)
    static let primaryPadding: CGFloat = DesignTokens.Space.s14
    static let primaryIcon: CGFloat = 14
    static let primaryStroke: CGFloat = 2
    /// Row buttons (Open, …): 28 tall, `padding: 0 12px`.
    static let rowButtonHeight: CGFloat = DesignTokens.Size.s28

    // MARK: - List

    /// The bar over the list: `padding: 16px 24px`.
    static let barPadding = Scale.size(width: 24, height: 16)
    /// The list: `padding: 16px 24px 24px`.
    static let listInsets = NSEdgeInsets(
        top: DesignTokens.Space.s16,
        left: DesignTokens.Space.s24,
        bottom: DesignTokens.Space.s24,
        right: DesignTokens.Space.s24
    )
    /// Group header: 36 tall, `padding: 0 12px`, `gap: 10px`.
    static let groupHeight: CGFloat = DesignTokens.Size.s36
    /// A project row: 56 tall header, 8-point corners, 22 points in when inside a group.
    static let projectHeight = Scale.length(56)
    static let projectRadius = DesignTokens.Radius.md
    static let groupIndent: CGFloat = DesignTokens.Space.s22
    static let chevron: CGFloat = 12
    /// The coloured tile with initials.
    static let tile: CGFloat = DesignTokens.Size.s32
    /// The tab list under an unfolded project: `padding: 0 8px 8px 60px`, note 24 tall, rows 36.
    static let tabsLeft = Scale.length(60)
    static let tabsNoteHeight: CGFloat = DesignTokens.Size.s24
    static let tabRowHeight: CGFloat = DesignTokens.Size.s36
    static let tabDot: CGFloat = 9
    /// Columns of a tab row: `16px 1.1fr 64px 2.4fr 36px`, `column-gap: 12px`.
    static let tabDotColumn: CGFloat = 16
    static let tabPanesColumn = Scale.length(64)
    static let tabWhenColumn: CGFloat = DesignTokens.Size.s36
    static let tabNameShare: CGFloat = 1.1
    static let tabActivityShare: CGFloat = 2.4
    /// The rename field: 220×24; the new group field: 200×26.
    static let renameField = Scale.size(width: 220, height: 24)
    static let groupField = Scale.size(width: 200, height: 26)
    /// Menus: project and group 210 wide, Move to group 190.
    static let menuWidth = Scale.length(210)
    static let submenuWidth = Scale.length(190)
    /// The width of the delete-group confirmation.
    static let dialogWidth = Scale.length(440)
}

/// Tile colours of projects on Welcome, picked by ``WelcomeStore/tint(of:)``.
enum WelcomeTiles {
    static let colors: [RGBA] = [
        Theme.Color.accent, Theme.Color.statusRemote, Theme.Color.ansi6, Theme.Color.ansi4,
        Theme.Color.statusError, Theme.Color.statusDone, Theme.Color.statusWorking, Theme.Color.statusWaiting,
    ]

    static func color(_ tint: Int) -> RGBA {
        colors[((tint % colors.count) + colors.count) % colors.count]
    }
}
