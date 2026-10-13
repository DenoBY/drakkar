import AppKit
import DrakkarCore

/// Sizes of Welcome and the first run, read off `Welcome.dc.html`, `WelcomeMore.dc.html` and
/// `FirstRun.dc.html` (1200×760 window).
enum WelcomeMetrics {
    static let windowSize = NSSize(width: 1200, height: 760)
    static let minimumSize = NSSize(width: 820, height: 520)

    // MARK: - Sidebar

    /// `flex: 1 1 240px`; the main area takes the rest.
    static let sidebarWidth: CGFloat = 240
    /// `padding: 20px 12px 12px`.
    static let sidebarTop: CGFloat = 20
    /// Brand row: `padding: 0 8px 20px`, a 44×36 mark, `gap: 12px`.
    static let brandInset: CGFloat = 8
    static let brandBottom: CGFloat = 20
    static let brandMark = NSSize(width: 44, height: 36)
    static let brandGap: CGFloat = 12
    /// Sidebar items: 32 tall, `padding: 0 10px`, `gap: 10px`, 15-point icons.
    static let navHeight: CGFloat = 32
    static let navPadding: CGFloat = 10
    static let navIcon: CGFloat = 15
    static let settingsIcon: CGFloat = 16
    /// The Settings row sits under a divider: `padding-top: 8px`.
    static let footerTop: CGFloat = 8

    // MARK: - First run

    /// The column: `max-width: 600px; padding: 32px 24px`.
    static let firstRunWidth: CGFloat = 600
    static let firstRunPadding = NSSize(width: 24, height: 32)
    /// The big mark, 90×64.
    static let firstRunMark = NSSize(width: 90, height: 64)
    /// `margin-top` of the warning, the button and the found list.
    static let warningGap: CGFloat = 20
    static let buttonGap: CGFloat = 24
    static let foundGap: CGFloat = 40
    /// The claude warning: 36 tall, `padding: 4px 12px`, `gap: 10px`, an 8-point spacer before the links.
    static let warningHeight: CGFloat = 36
    static let warningPadding: CGFloat = 12
    static let warningGap2: CGFloat = 10
    static let warningSpacer: CGFloat = 8
    /// Found rows: 48 tall; their heading row `padding: 0 12px 8px`, 20 tall.
    static let foundRowHeight: CGFloat = 48
    static let foundHeadingHeight: CGFloat = 28
    static let rowPadding: CGFloat = 12
    static let whenWidth: CGFloat = 28

    // MARK: - Buttons and fields

    /// Open folder: 34 tall, `padding: 0 14px`, 14-point icon, `gap: 8px`.
    static let primaryHeight: CGFloat = 34
    static let primaryPadding: CGFloat = 14
    static let primaryIcon: CGFloat = 14
    /// Row buttons (Open, …): 28 tall, `padding: 0 12px`.
    static let rowButtonHeight: CGFloat = 28

    // MARK: - List

    /// The bar over the list: `padding: 16px 24px`.
    static let barPadding = NSSize(width: 24, height: 16)
    /// The list: `padding: 16px 24px 24px`; groups `gap: 20px`.
    static let listInsets = NSEdgeInsets(top: 16, left: 24, bottom: 24, right: 24)
    static let sectionGap: CGFloat = 20
    /// Group header: 36 tall, `padding: 0 12px`, `gap: 10px`.
    static let groupHeight: CGFloat = 36
    /// A project row: 56 tall header, 8-point corners, 22 points in when inside a group.
    static let projectHeight: CGFloat = 56
    static let projectRadius: CGFloat = 8
    static let groupIndent: CGFloat = 22
    static let chevron: CGFloat = 12
    /// The coloured tile with initials.
    static let tile: CGFloat = 32
    /// The tab list under an unfolded project: `padding: 0 8px 8px 60px`, note 24 tall, rows 36.
    static let tabsLeft: CGFloat = 60
    static let tabsNoteHeight: CGFloat = 24
    static let tabRowHeight: CGFloat = 36
    static let tabDot: CGFloat = 9
    /// Columns of a tab row: `16px 1.1fr 64px 2.4fr 36px`, `column-gap: 12px`.
    static let tabDotColumn: CGFloat = 16
    static let tabPanesColumn: CGFloat = 64
    static let tabWhenColumn: CGFloat = 36
    static let tabNameShare: CGFloat = 1.1
    static let tabActivityShare: CGFloat = 2.4
    /// The rename field: 220×24; the new group field: 200×26.
    static let renameField = NSSize(width: 220, height: 24)
    static let groupField = NSSize(width: 200, height: 26)
    /// Menus: project and group 210 wide, Move to group 190.
    static let menuWidth: CGFloat = 210
    static let submenuWidth: CGFloat = 190
    /// The width of the delete-group confirmation.
    static let dialogWidth: CGFloat = 440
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

/// Icons of the Welcome screens that the shared ``Icon`` set does not have.
enum WelcomeIcon {
    /// The gear of the Settings row.
    static let gear =
        "M15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0z"
        + "M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21"
        + "a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1"
        + "a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8"
        + "l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1"
        + "a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9"
        + "a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"
}
