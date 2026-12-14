import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the Backlog mode, as its reference board draws them: the bar over the list, the list, the card,
/// the task over the whole area.
enum BacklogMetrics {
    // MARK: Toolbar and list

    /// The bar over the list: as tall as the inner tab strip, its controls on the strip's line;
    /// `padding: 0 16px; gap: 8px`, the filter 280 × 28; a narrow bar takes the filter down to 200, then to 160.
    static let toolbarHeight = Metrics.tabStripHeight
    static let toolbarPadding: CGFloat = DesignTokens.Space.s16
    static let toolbarGap: CGFloat = DesignTokens.Space.s8
    static let filterWidth = Scale.length(280)
    static let filterShortWidth = Scale.length(200)
    static let filterNarrowWidth = Scale.length(160)
    static let filterHeight: CGFloat = DesignTokens.Space.s28
    static let filterInset: CGFloat = DesignTokens.Space.s8
    static let filterIcon: CGFloat = 13
    /// The list: `padding: 4px 20px 16px`.
    static let listTop: CGFloat = DesignTokens.Space.s4
    static let listSide: CGFloat = DesignTokens.Space.s20
    static let listBottom: CGFloat = DesignTokens.Space.s16
    /// A group heading: 30 tall, 10 above all but the first, chevron 10 with a 6 gap.
    static let headingHeight = Scale.length(30)
    static let headingGap: CGFloat = DesignTokens.Space.s10
    static let chevron: CGFloat = 10
    /// A row: 32 tall, `padding: 0 10px`, columns `36px 58px minmax(140px, 1fr) minmax(0, 170px) 96px 72px`
    /// with a 12 gap.
    static let rowHeight = Scale.length(32)
    static let rowPadding: CGFloat = DesignTokens.Space.s10
    static let columnGap: CGFloat = DesignTokens.Space.s12
    static let numberColumn = Scale.length(36)
    static let labelColumn = Scale.length(58)
    static let titleMinWidth = Scale.length(140)
    static let workspaceColumn = Scale.length(170)
    static let statusColumn = Scale.length(96)
    static let timeColumn = Scale.length(72)
    /// A chip: `padding: 0 5px`, 16-point lines and a border; 6 between chips.
    static let chipPadding = Scale.length(5)
    static let chipHeight = Scale.length(18)
    static let chipGap: CGFloat = DesignTokens.Space.s6
    /// A line of the card's project chips and its +: the + is 20 square.
    static let chipLine: CGFloat = DesignTokens.Space.s20
    /// The empty states: their block stands in the middle of the list's place, at least 24 below its top; 10
    /// between its parts.
    static let emptyMinTop = DesignTokens.Space.s24
    static let emptyGap: CGFloat = DesignTokens.Space.s10
    static let emptyIcon: CGFloat = 22
    static let emptyTextWidth = Scale.length(440)
    static let emptyButtonHeight: CGFloat = DesignTokens.Space.s28

    // MARK: Card

    /// The card beside the list: 360 by default, 300 to 640; `padding: 12px 16px 16px; gap: 12px`.
    static let cardWidth: CGFloat = 360
    static let cardWidthRange: ClosedRange<CGFloat> = 300...640
    /// The list keeps this much beside a wide card in a narrow window.
    static let listMinWidth: CGFloat = 320
    static let cardTop: CGFloat = DesignTokens.Space.s12
    static let cardSide: CGFloat = DesignTokens.Space.s16
    static let cardBottom: CGFloat = DesignTokens.Space.s16
    static let cardGap: CGFloat = DesignTokens.Space.s12
    /// The card's header controls: 26 tall; ✎ and × 24 square.
    static let headerControl = Scale.length(26)
    static let headerIcon: CGFloat = DesignTokens.Space.s24
    static let headerGap: CGFloat = DesignTokens.Space.s6
    /// The box of a task in progress: `padding: 10px 12px; gap: 6px`, radius 8; the branch 22 in.
    static let boxPadding = Scale.size(width: 12, height: 10)
    static let boxGap: CGFloat = DesignTokens.Space.s6
    static let boxIndent = Scale.length(22)
    static let boxLine = Scale.length(18)
    /// Cancel and Save in the card: 30 tall.
    static let editButtonHeight = Scale.length(30)
    /// The + of the projects: 20 square.
    static let plusButton: CGFloat = DesignTokens.Space.s20
    /// The lines of several tasks: a column of 32 and a 6 gap before the title, 6 between tasks.
    static let lineTitleIndent = Scale.length(38)
    static let lineGap: CGFloat = DesignTokens.Space.s6

    // MARK: Text and edit

    /// The title's field 34 tall; the description's field at least 160, its Markdown note 8 in and 6 up.
    static let titleField = Scale.length(34)
    static let fieldGap: CGFloat = DesignTokens.Space.s6
    static let descriptionMinHeight = Scale.length(160)
    static let descriptionInsets = Scale.size(width: 10, height: 8)
    static let descriptionBottom: CGFloat = DesignTokens.Space.s28
    static let descriptionLine: CGFloat = DesignTokens.Space.s20
    static let noteInset = Scale.size(width: 8, height: 6)

    // MARK: Over the whole area

    /// The bar: as tall as the inner tab strip, its controls on the strip's line; `padding: 0 16px 0 10px;
    /// gap: 10px`, its buttons 28 tall.
    static let barHeight = Metrics.tabStripHeight
    static let barLeft: CGFloat = DesignTokens.Space.s10
    static let barRight: CGFloat = DesignTokens.Space.s16
    static let barGap: CGFloat = DesignTokens.Space.s10
    static let barButton: CGFloat = DesignTokens.Space.s28
    /// The divider after ← Backlog: 16 tall.
    static let barSeparator: CGFloat = DesignTokens.Space.s16
    /// The text: `padding: 20px 28px`, a column at most 860 wide.
    static let fullInsets = Scale.size(width: 28, height: 20)
    static let fullColumn = Scale.length(860)

    // MARK: Dialog

    /// Add to Backlog: 520 wide, the labels' column 76, `gap: 10px 12px`, the description 88 tall.
    static let dialogWidth = Scale.length(520)
    static let dialogLabelColumn = Scale.length(76)
    static let dialogRowGap: CGFloat = DesignTokens.Space.s10
    static let dialogColumnGap: CGFloat = DesignTokens.Space.s12
    static let dialogDescription = Scale.length(88)
    static let dialogBodyInsets = NSEdgeInsets(
        top: DesignTokens.Space.s16,
        left: DesignTokens.Space.s16,
        bottom: DesignTokens.Space.s4,
        right: DesignTokens.Space.s16
    )
    /// The label choice: segments 24 tall, `padding: 0 10px` from the track's edge, radius 5, 2 apart and 2 in
    /// from a 1-point track.
    static let segmentHeight: CGFloat = DesignTokens.Space.s24
    static let segmentPadding: CGFloat = DesignTokens.Space.s10
    static let segmentRadius: CGFloat = 5
    static let segmentInset: CGFloat = DesignTokens.Space.s2

    // MARK: Menus

    static let rowMenuWidth = Scale.length(290)
    static let pickMenuWidth = Scale.length(230)
}

/// The fonts of the Backlog.
enum BacklogType {
    /// A row's title: 13.
    static var rowTitle: NSFont { DesignTokens.Text.body.nsFont }
    /// The workspace of a row: mono 11.5.
    static var workspace: NSFont { DesignTokens.Text.monoHint.nsFont }
    /// The title read in the card: 15 semibold; over the whole area: 18 semibold.
    static var cardTitle: NSFont { DesignTokens.Text.title.nsFont }
    static var fullTitle: NSFont { DesignTokens.Text.title.resized(to: DesignTokens.Text.mdH2.size) }
    /// The title's field: 12.5; in Add to Backlog: 13.
    static var titleField: NSFont { Typography.row }
    static var dialogField: NSFont { DesignTokens.Text.body.nsFont }
    /// The description's source: mono 12.5.
    static var source: NSFont { DesignTokens.Text.code.nsFont }
    /// The number in the card and the bar: mono 12.
    static var number: NSFont { DesignTokens.Text.monoLabel.nsFont }
    /// The label of the dialog's label choice: mono 11.5.
    static var segment: NSFont { DesignTokens.Text.monoHint.nsFont }
}

extension BacklogLabel {
    /// The colour of the label's mono text: its chip, filter, menu row and choice.
    var color: RGBA {
        switch self {
        case .bug: Theme.Color.labelBug
        case .feature: Theme.Color.labelFeature
        case .idea: Theme.Color.labelIdea
        case .chore: Theme.Color.labelChore
        }
    }
}

extension BacklogStatus {
    /// The name of the status: `In progress`.
    var name: String {
        switch self {
        case .todo: "Todo"
        case .inProgress: "In progress"
        case .done: "Done"
        }
    }
}
