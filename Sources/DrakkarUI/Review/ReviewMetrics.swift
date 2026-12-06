import AppKit
import DrakkarCore

/// Sizes of the Review mode and its dialogs.
enum ReviewMetrics {
    // MARK: - Header

    /// As tall as the inner tab strip, its parts on the strip's line; `padding: 0 16px`, items 10 apart.
    static let headerHeight = Metrics.tabStripHeight
    static let headerGap = Scale.length(10)
    /// The view switch: segments as tall as the compare switch's, in a 2-point padded track with 8-point corners.
    static let modePadding = Scale.length(2)
    static let modeSegmentPadding = Scale.length(10)
    /// The compare switch: 24-point segments in the same track, `padding: 0 8px 0 10px` and a 10-point
    /// chevron 6 after the base; its base list is 320 wide.
    static let compareHeight = Scale.length(24)
    static let compareBaseRight = Scale.length(8)
    static let compareChevron: CGFloat = 10
    static let compareMenuWidth = Scale.length(320)
    /// The project picker before it: a 13-point folder 6 before the name in a segment as the switch's; its list
    /// of projects is 240 wide.
    static let projectPickerIcon: CGFloat = 13
    static let projectMenuWidth = Scale.length(240)
    /// The commit chip in the compare switch's track: `padding: 0 4px 0 8px`, parts 6 apart; a 12-point commit
    /// icon and a 16-point × with a 10-point icon.
    static let commitChipLeft = Scale.length(8)
    static let commitChipRight = Scale.length(4)
    static let commitChipIcon: CGFloat = 12
    static let commitChipClose = Scale.length(16)
    static let commitChipCloseIcon: CGFloat = 10
    /// The tab of a file of a commit the repository no longer has: `gap: 14px` between its sentence and Close tab.
    static let missingCommitGap = Scale.length(14)
    /// The dotted underline of the status link.
    static let linkDash: [CGFloat] = [1, 2]

    // MARK: - Files

    /// CHANGED FILES in the sidebar: `margin: 0 -4px; padding: 8px` inside the sidebar's 12 puts the
    /// rows 4 inside the sidebar's content.
    static let filesPadding = Scale.length(4)
    static let filesTop = Scale.length(8)
    static let fileRowHeight = Scale.length(26)
    static let fileRowGap = Scale.length(1)
    static let fileRowPadding = Scale.length(8)
    /// Room right of a row's counts: less than on the left, as the scroller beside the rows has its own.
    static let fileRowTrailing = Scale.length(4)
    /// Line icons (folders, files of no known type) fill the whole 16-point slot (`FileIcon.slot`), as in
    /// the Files tree and the Git log's tree.
    static let treeIcon: CGFloat = 16
    /// Each level of the tree steps in as far as a level of the Files tree; a file's icon sits where a
    /// folder's icon does, past the chevron's room.
    static let treeIndent = FilesMetrics.treeIndent
    static let chevron: CGFloat = 10
    /// From the chevron to the icon, as in the Files tree: a child's chevron stands centred under its parent's icon.
    static let chevronGap = FilesMetrics.treeChevronGap
    /// A line icon such as the Rollback dialog's file outline; tree rows use the 16-point `FileIcon.slot`.
    static let folderIcon: CGFloat = 14
    static let filesHeaderBottom = Scale.length(4)
    /// The count right after CHANGED FILES, `margin-left: 8px`.
    static let filesCountGap = Scale.length(8)
    /// UNVERSIONED of a copy of several repositories under rows of CHANGED FILES: `margin-top: 8px`.
    static let unversionedTop = Scale.length(8)
    /// "No changed files" under the header: `padding: 4px 8px`, 18-point lines.
    static let noFilesHeight = Scale.length(26)
    /// SYNCED FILES under the changed files: `height: 14px` above its header.
    static let agentFilesGap = Scale.length(14)
    /// The red dot of the files not carried in a closed SYNCED FILES: `width: 6px`.
    static let conflictDot: CGFloat = 6
    /// The yellow strip over a conflicted agent file's diff: `min-height: 40px; padding: 4px 16px`.
    static let agentConflictBarHeight = Scale.length(40)
    static let agentConflictBarPadding = Scale.length(16)
    static let agentConflictBarGap = Scale.length(10)
    /// `synced file` in "Can't merge cleanly": `height: 18px`.
    static let agentFileTagHeight = Scale.length(18)
    /// The pencil of a file with a note draft, 11 points.
    static let draftIcon: CGFloat = 11

    // MARK: - Target

    /// The target chip, the sidebar's header row.
    ///
    /// `size-panel-header` tall, `padding: 0 6px; gap: 8px`, 4 above the tree. Without a target the row stays,
    /// empty, so CHANGED FILES keeps its place.
    static var targetChipHeight: CGFloat { DesignTokens.Size.panelHeader }
    static let targetChipPadding = Scale.length(6)
    static let targetChipGap = Scale.length(8)
    static let targetChipBottom = Scale.length(4)
    static let targetDot: CGFloat = 8
    static let targetChevron: CGFloat = 10
    /// The target menu: 340 wide, `top: 32px` under the chip's top, `padding: 6px`.
    static let targetMenuWidth = Scale.length(340)
    static let targetMenuGap = Scale.length(4)
    static let targetMenuPadding = Scale.length(6)
    /// A row: at least 44 tall, `padding: 4px 8px`, its dot and text where the sidebar's rows have them.
    static let targetRowHeight = Scale.length(44)
    static let targetRowRight = Scale.length(8)
    /// Left edge of a caps group label.
    static let targetLabelLeft = Scale.length(10)
    /// Between a row's text and its chip.
    static let targetRowGap = Scale.length(10)
    static let targetNoteLine = Scale.length(16)
    /// An agent's copy: the sidebar's row of a copy, as tall; the clean-copies line under them.
    static let targetCopyHeight: CGFloat = Metrics.subRowHeight
    /// The clean-copies line: `padding: 2px 8px 6px`, under the copies' names, 16-point line.
    static let targetCopyNoteHeight = Scale.length(24)
    static let targetCopyNoteTop = Scale.length(2)
    /// The `+N −M` chip of a row: 24 tall, `padding: 0 6px`.
    static let targetStatHeight = Scale.length(24)
    static let targetStatPadding = Scale.length(6)
    /// Group headers 26 tall, `padding: 0 10px`; the divider `margin: 4px 6px`.
    static let targetHeaderHeight = Scale.length(26)
    static let targetDividerMargin = Scale.length(4)
    static let targetDividerInset = Scale.length(6)

    // MARK: - Diff

    /// Space left of the diff's note column, room for the background of a hunk's ↶; the diff keeps its
    /// base sizes, as code does.
    static let diffNoteInset: CGFloat = Theme.Space.Base.s4
    /// A changed picture in place of the diff: a 28-point row with the caption of the version over it and one with
    /// its size under it, halves 1 apart.
    static let pictureCaptionHeight = Scale.length(28)
    static let pictureInfoHeight = Scale.length(28)
    static let pictureDivider: CGFloat = 1

    // MARK: - Notes

    /// A note below a line: `padding: 6px 16px 8px`, text at most 620 points wide.
    static let noteTop = Scale.length(6)
    static let noteBottom = Scale.length(8)
    static let noteRight = Scale.length(16)
    static let noteTextWidth = Scale.length(620)
    static let noteLineHeight = Scale.length(18)
    static let noteButton: CGFloat = 24
    static let noteEditIcon: CGFloat = 13
    static let noteCloseIcon: CGFloat = 12
    /// The code an outdated note was written on: a 2-point bar, `padding: 1px 0 1px 10px`, numbers at
    /// least 2 digits wide and 10 points before the code.
    static let quoteBar: CGFloat = 2
    static let quotePadding: CGFloat = 1
    static let quoteIndent = Scale.length(10)
    static let quoteNumberDigits = 2
    /// Room past the widest number of a quoted line, so its last digit is not clipped.
    static let quoteNumberSlack = Scale.length(4)
    static let quoteNumberGap = Scale.length(10)
    /// Final view puts the dot 10 points left of the code, at the diff's base size.
    static let finalNoteShift: CGFloat = 10
    /// The editor box: `padding: 4px 6px 6px 10px`, text 13/20, footer buttons 24 tall.
    static let editorInsets = NSEdgeInsets(
        top: Scale.length(4),
        left: Scale.length(10),
        bottom: Scale.length(6),
        right: Scale.length(6)
    )
    static let editorLineHeight = Scale.length(20)
    static let editorTextTop = Scale.length(4)
    static let editorFooterGap = Scale.length(4)
    static let editorButtonHeight = Scale.length(24)
    static let editorCaption = Scale.font(11.5)

    // MARK: - Footer

    /// `min-height: 52px; padding: 8px 16px`, buttons 32 tall, 8 apart.
    static let footerHeight = Scale.length(52)
    static let footerButtonHeight = Scale.length(32)
    static let footerGap = Scale.length(8)
    /// Notes waiting for the place's server: a 12-point spinner with a 1.5-point ring, its parts 10 apart.
    static let queuedSpinner = Scale.length(12)
    static let queuedSpinnerLine = Scale.length(1.5)
    static let queuedGap = Scale.length(10)
    /// The `▾` part of the split button.
    static let splitChevronWidth = Scale.length(28)
    static let splitChevronIcon: CGFloat = 10
    static let endMenuWidth = Scale.length(320)
    /// The ⋯ menu of the notes in a narrow footer.
    static let noteMenuWidth = Scale.length(220)
    /// Space between the split button and the menu that opens above it.
    static let endMenuGap = Scale.length(6)
    /// The menu's padding and its divider (`margin: 5px 4px`).
    static let menuPadding = Scale.length(6)
    static let menuDivider = Scale.length(11)

    // MARK: - Dialogs

    static let dialogWidth = Scale.length(540)
    /// Can't merge cleanly: 620 wide, so Cancel, Resolve myself, Ask the agent and the key hint fit its footer.
    static let conflictWidth = Scale.length(620)
    /// Conflicts: 720 wide; its questions before starting 440.
    static let conflictsWidth = Scale.length(720)
    static let conflictsQuestionWidth = Scale.length(440)
    /// Grey boxes inside dialogs: 8-point corners, `padding: 8px 10px`.
    static let boxPadding = Scale.length(10)
    static let boxPaddingTop = Scale.length(8)
    static let boxRow = Scale.length(28)
    static let commitRow = Scale.length(24)
    /// A project's row in the Merge dialog of a workspace of several repositories.
    static let groupProjectRow = Scale.length(36)
    /// Merge lists this many commits until Show all.
    static let foldedCommits = 5
    static let summaryRow = Scale.length(24)
    static let conflictRow = Scale.length(32)
    static let lostRow = Scale.length(26)
    static let wayHeight = Scale.length(28)
    static let wayGap = Scale.length(6)
    /// Hints under a checkbox start after the box: `padding-left: 22px`.
    static let checkboxHint = Scale.length(22)
    static let iconColumn: CGFloat = 16
    static let dialogIcon: CGFloat = 14
    /// A checkbox row in a dialog: `height: 26px`.
    static let checkboxRow = Scale.length(26)
    /// The branch icon next to a name in a dialog title.
    static let branchIcon: CGFloat = 13
    /// Padding of the conflict list and the REMOVED box: `4px 10px`.
    static let conflictBoxInsets = NSEdgeInsets(
        top: Scale.length(4),
        left: Scale.length(10),
        bottom: Scale.length(4),
        right: Scale.length(10)
    )
    static let removedBoxInsets = NSEdgeInsets(
        top: Scale.length(4),
        left: Scale.length(10),
        bottom: Scale.length(4),
        right: Scale.length(10)
    )
    /// The tick and the dash of the Rollback check boxes, as fractions of the box.
    static let tick: [CGPoint] = [CGPoint(x: 0.25, y: 0.52), CGPoint(x: 0.43, y: 0.70), CGPoint(x: 0.76, y: 0.32)]
    static let dash: [CGPoint] = [CGPoint(x: 0.28, y: 0.5), CGPoint(x: 0.72, y: 0.5)]

    // MARK: - Conflicts

    /// The table: columns `minmax(0, 1fr) 108px 108px` 8 apart, a 28-tall header with `padding: 0 14px 0 12px`
    /// and 4 under it, rows 28 tall `margin: 0 4px; padding: 0 10px 0 8px` with 6-point corners, 4 under the
    /// last; the buttons beside it 168 wide, 12 from it and 8 apart.
    static let conflictsSide = Scale.length(108)
    static let conflictsColumnGap = Scale.length(8)
    static let conflictsHeader = Scale.length(28)
    static let conflictsHeaderLeft = Scale.length(12)
    static let conflictsHeaderRight = Scale.length(14)
    static let conflictsRow = Scale.length(28)
    static let conflictsRowMargin = Scale.length(4)
    static let conflictsRowLeft = Scale.length(8)
    static let conflictsRowRight = Scale.length(10)
    /// The arrow after a link's name, as in the Files panel.
    static let conflictsLinkArrow: CGFloat = 10
    static let conflictsButtons = Scale.length(168)
    static let conflictsButtonsGap = Scale.length(12)
    /// The summary once all is resolved: rows 28 tall, `padding: 0 10px`, in a box with `padding: 4px 0`.
    static let resolvedInsets = NSEdgeInsets(
        top: Scale.length(4),
        left: Scale.length(10),
        bottom: Scale.length(4),
        right: Scale.length(10)
    )
    /// The rebase strip on top of the body: `min-height: 40px; padding: 4px 16px`, 14 before the lead.
    static let rebaseBarHeight = Scale.length(40)
    static let rebaseBarPadding = Scale.length(16)
    /// The green dot before `All 4 files resolved.`, 8 before the text.
    static let resolvedDot: CGFloat = 8

    // MARK: - Rollback and Delete

    /// The tree of Rollback Changes: `padding: 4px`, rows as in CHANGED FILES; taller trees scroll.
    static let rollbackTreePadding = Scale.length(4)
    static let rollbackTreeMaxHeight = Scale.length(320)
    /// "Delete local copies of added files": `height: 22px`.
    static let rollbackCheckRow = Scale.length(22)
    /// Delete… of CHANGED FILES: a 440-wide card, rows 24 tall in a box with `padding: 4px 10px`.
    static let trashDialogWidth = Scale.length(440)
    static let trashRow = Scale.length(24)
    static let trashBoxInsets = NSEdgeInsets(
        top: Scale.length(4),
        left: Scale.length(10),
        bottom: Scale.length(4),
        right: Scale.length(10)
    )
    /// The tree menus: `width: 240px`.
    static let treeMenuWidth = Scale.length(240)

    // MARK: - Worktrees: Delete and Push branch

    /// The busy banner of Delete: `padding: 10px 12px`, `#FFC66D14` fill, `#FFC66D55` border, radius 8.
    static let bannerInsets = NSEdgeInsets(
        top: Scale.length(10),
        left: Scale.length(12),
        bottom: Scale.length(10),
        right: Scale.length(12)
    )
    static let bannerFillAlpha: CGFloat = 0x14 / 255
    static let bannerBorderAlpha: CGFloat = 0x55 / 255
    static let bannerIconGap = Scale.length(10)
    /// Caps titles of the Delete sections and the box under each: `gap: 12px; margin-top: -6px`.
    static let sectionTitleHeight = Scale.length(16)
    /// The agent's copy icon in Delete rows: 13 points.
    static let forkIcon: CGFloat = 13
    /// The Name row of Push branch: type select 112 wide, `/`, then the name, 28 tall.
    static let typeSelectWidth = Scale.length(112)
    static let nameRowHeight = Scale.length(28)
    static let nameSlashWidth = Scale.length(20)
    /// Push branch: a 480-wide card.
    static let pushDialogWidth = Scale.length(480)
}

/// Fonts of the Review mode between the token sizes.
enum ReviewType {
    /// 13-point semibold words.
    static var strong: NSFont { DesignTokens.Text.heading.resized(to: Scale.font(13)) }
    /// "Cannot be undone." in the Rollback dialog: `font-weight: 600` at 12 points.
    static var strong12: NSFont { DesignTokens.Text.heading.resized(to: Scale.font(12)) }
    /// Mono 12 of chips and counts.
    static var mono12: NSFont { DesignTokens.Text.monoSmall.resized(to: Scale.font(12)) }
    /// Semibold 12.5 of folder names.
    static var folder: NSFont { DesignTokens.Text.heading.resized(to: Scale.font(12.5)) }
    /// Semibold mono 13 of a folder name in a dialog title: `Delete 3 files in daemon?`.
    static var monoTitle: NSFont {
        NSFontManager.shared.convert(Typography.monoRow, toHaveTrait: .boldFontMask)
    }
    /// Mono 11.5 of the lines before a range note: `L47–49`.
    static var noteLines: NSFont { DesignTokens.Text.monoSmall.resized(to: Scale.font(11.5)) }
}
