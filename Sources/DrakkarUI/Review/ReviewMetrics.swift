import AppKit
import DrakkarCore

/// Sizes of the Review mode and its dialogs.
enum ReviewMetrics {
    // MARK: - Header

    /// `min-height: 48px; padding: 8px 16px`, items 10 apart.
    static let headerHeight: CGFloat = 48
    static let headerGap: CGFloat = 10
    /// The PR chip: 22 points tall, 12-point icon.
    static let prChipHeight: CGFloat = 22
    static let prChipIcon: CGFloat = 12
    /// The view switch: 26-point segments in a 2-point padded track with 8-point corners.
    static let modeHeight: CGFloat = 26
    static let modePadding: CGFloat = 2
    static let modeSegmentPadding: CGFloat = 10
    /// The compare switch: 24-point segments in the same track, `padding: 0 8px 0 10px` and a 10-point
    /// chevron 6 after the base; its base list is 320 wide.
    static let compareHeight: CGFloat = 24
    static let compareBaseRight: CGFloat = 8
    static let compareChevron: CGFloat = 10
    static let compareMenuWidth: CGFloat = 320
    /// The dotted underline of the status link.
    static let linkDash: [CGFloat] = [1, 2]

    // MARK: - Files

    /// CHANGED FILES in the sidebar: `margin: 0 -4px; padding: 8px` inside the sidebar's 12 puts the
    /// rows 4 inside the sidebar's content.
    static let filesPadding: CGFloat = 4
    static let filesTop: CGFloat = 8
    static let fileRowHeight: CGFloat = 26
    static let fileRowGap: CGFloat = 1
    static let fileRowPadding: CGFloat = 8
    /// Each level of the tree steps in as far as a level of the Files tree; a file's icon sits where a
    /// folder's icon does, past the chevron's room.
    static let treeIndent = FilesMetrics.treeIndent
    static let chevron: CGFloat = 10
    /// A line icon such as the Rollback dialog's file outline; tree rows use the 16-point `FileIcon.slot`.
    static let folderIcon: CGFloat = 14
    static let filesHeaderBottom: CGFloat = 4
    /// The count right after CHANGED FILES, `margin-left: 8px`.
    static let filesCountGap: CGFloat = 8
    /// "No changed files" under the header: `padding: 4px 8px`, 18-point lines.
    static let noFilesHeight: CGFloat = 26
    /// SYNCED FILES under the changed files: `height: 14px` above its header.
    static let agentFilesGap: CGFloat = 14
    /// The red dot of the files not carried in a closed SYNCED FILES: `width: 6px`.
    static let conflictDot: CGFloat = 6
    /// The yellow strip over a conflicted agent file's diff: `min-height: 40px; padding: 4px 16px`.
    static let agentConflictBarHeight: CGFloat = 40
    static let agentConflictBarPadding: CGFloat = 16
    static let agentConflictBarGap: CGFloat = 10
    /// `synced file` in "Can't merge cleanly": `height: 18px`.
    static let agentFileTagHeight: CGFloat = 18
    /// The pencil of a file with a note draft, 11 points.
    static let draftIcon: CGFloat = 11

    // MARK: - Target

    /// The target chip on top of the sidebar: 28 tall, `padding: 0 6px; gap: 8px`, 4 above the tree.
    static let targetChipHeight: CGFloat = 28
    static let targetChipPadding: CGFloat = 6
    static let targetChipGap: CGFloat = 8
    static let targetChipBottom: CGFloat = 4
    static let targetDot: CGFloat = 8
    static let targetChevron: CGFloat = 10
    /// The target menu: 340 wide, `top: 32px` under the chip's top, `padding: 6px`.
    static let targetMenuWidth: CGFloat = 340
    static let targetMenuGap: CGFloat = 4
    static let targetMenuPadding: CGFloat = 6
    /// A row: at least 44 tall, `padding: 4px 8px 4px 10px`, columns `10px 1fr auto` 10 apart.
    static let targetRowHeight: CGFloat = 44
    static let targetRowLeft: CGFloat = 10
    static let targetRowRight: CGFloat = 8
    static let targetRowGap: CGFloat = 10
    static let targetNoteLine: CGFloat = 16
    /// A child workspace sits one step in, `padding-left: 28px` against 8.
    static let targetChildIndent: CGFloat = 20
    /// An agent's copy: the sidebar's row of a copy, as tall; the clean-copies line under them.
    static let targetCopyHeight: CGFloat = Metrics.subRowHeight
    /// The clean-copies line: `padding: 2px 8px 6px 52px`, 16-point line.
    static let targetCopyNoteHeight: CGFloat = 24
    static let targetCopyNoteTop: CGFloat = 2
    /// The `+N −M` chip of a row: 24 tall, `padding: 0 6px`.
    static let targetStatHeight: CGFloat = 24
    static let targetStatPadding: CGFloat = 6
    /// Group headers 26 tall, `padding: 0 10px`; the divider `margin: 4px 6px`.
    static let targetHeaderHeight: CGFloat = 26
    static let targetDividerMargin: CGFloat = 4
    static let targetDividerInset: CGFloat = 6

    // MARK: - Diff

    /// Space left of the diff's note column, room for the background of a hunk's ↶.
    static let diffNoteInset: CGFloat = Theme.Space.s4

    // MARK: - Notes

    /// A note below a line: `padding: 6px 16px 8px`, text at most 620 points wide.
    static let noteTop: CGFloat = 6
    static let noteBottom: CGFloat = 8
    static let noteRight: CGFloat = 16
    static let noteTextWidth: CGFloat = 620
    static let noteLineHeight: CGFloat = 18
    static let noteButton: CGFloat = 24
    static let noteEditIcon: CGFloat = 13
    static let noteCloseIcon: CGFloat = 12
    /// The code an outdated note was written on: a 2-point bar, `padding: 1px 0 1px 10px`, numbers at
    /// least 2 digits wide and 10 points before the code.
    static let quoteBar: CGFloat = 2
    static let quotePadding: CGFloat = 1
    static let quoteIndent: CGFloat = 10
    static let quoteNumberDigits = 2
    /// Room past the widest number of a quoted line, so its last digit is not clipped.
    static let quoteNumberSlack: CGFloat = 4
    static let quoteNumberGap: CGFloat = 10
    /// Final view puts the dot 10 points left of the code.
    static let finalNoteShift: CGFloat = 10
    /// The editor box: `padding: 4px 6px 6px 10px`, text 13/20, footer buttons 24 tall.
    static let editorInsets = NSEdgeInsets(top: 4, left: 10, bottom: 6, right: 6)
    static let editorLineHeight: CGFloat = 20
    static let editorTextTop: CGFloat = 4
    static let editorFooterGap: CGFloat = 4
    static let editorButtonHeight: CGFloat = 24
    static let editorCaption: Double = 11.5

    // MARK: - Footer

    /// `min-height: 52px; padding: 8px 16px`, buttons 32 tall, 8 apart.
    static let footerHeight: CGFloat = 52
    static let footerButtonHeight: CGFloat = 32
    static let footerGap: CGFloat = 8
    /// The `▾` part of the split button.
    static let splitChevronWidth: CGFloat = 28
    static let splitChevronIcon: CGFloat = 10
    static let endMenuWidth: CGFloat = 320
    /// The ⋯ menu of the notes in a narrow footer.
    static let noteMenuWidth: CGFloat = 220
    /// Space between the split button and the menu that opens above it.
    static let endMenuGap: CGFloat = 6
    /// The menu's padding and its divider (`margin: 5px 4px`).
    static let menuPadding: CGFloat = 6
    static let menuDivider: CGFloat = 11

    // MARK: - Notices

    /// "Deleted ws-4 · teardown failed" stays until it is closed; a day stands in for that.
    static let teardownNoticeLifetime: Duration = .seconds(24 * 60 * 60)
    /// "ws-3 deleted · Undo" lasts as long as Undo does (`TrashKeeper.undoWindow`).
    static let undoNoticeLifetime: Duration = .seconds(120)

    // MARK: - Dialogs

    static let dialogWidth: CGFloat = 540
    /// Can't merge cleanly: 620 wide, so Cancel, Resolve myself, Ask claude and the key hint fit its footer.
    static let conflictWidth: CGFloat = 620
    /// Conflicts: 720 wide; its questions before starting 440.
    static let conflictsWidth: CGFloat = 720
    static let conflictsQuestionWidth: CGFloat = 440
    static let pullRequestWidth: CGFloat = 720
    /// Grey boxes inside dialogs: 8-point corners, `padding: 8px 10px`.
    static let boxPadding: CGFloat = 10
    static let boxPaddingTop: CGFloat = 8
    static let boxRow: CGFloat = 28
    static let commitRow: CGFloat = 24
    /// Merge lists this many commits until Show all.
    static let foldedCommits = 5
    static let summaryRow: CGFloat = 24
    static let conflictRow: CGFloat = 32
    static let lostRow: CGFloat = 26
    static let wayHeight: CGFloat = 28
    static let wayGap: CGFloat = 6
    /// Hints under a checkbox start after the box: `padding-left: 22px`.
    static let checkboxHint: CGFloat = 22
    static let iconColumn: CGFloat = 16
    static let dialogIcon: CGFloat = 14
    /// The pull request form: a 112-point label column, fields 30 tall, description at least 140.
    static let formLabelWidth: CGFloat = 112
    static let formRowGap: CGFloat = 10
    static let formFieldHeight: CGFloat = 30
    static let remoteFieldHeight: CGFloat = 28
    static let descriptionHeight: CGFloat = 140
    static let basePickerWidth: CGFloat = 300
    /// The form's padding: `padding: 14px 16px 4px`.
    static let formInsets = NSEdgeInsets(top: 14, left: 16, bottom: 4, right: 16)
    /// A checkbox row in a dialog: `height: 26px`.
    static let checkboxRow: CGFloat = 26
    /// The branch icon next to a name in a dialog title.
    static let branchIcon: CGFloat = 13
    /// Padding of the conflict list and the REMOVED box: `4px 10px`.
    static let conflictBoxInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
    static let removedBoxInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
    /// The tick and the dash of the Rollback check boxes, as fractions of the box.
    static let tick: [CGPoint] = [CGPoint(x: 0.25, y: 0.52), CGPoint(x: 0.43, y: 0.70), CGPoint(x: 0.76, y: 0.32)]
    static let dash: [CGPoint] = [CGPoint(x: 0.28, y: 0.5), CGPoint(x: 0.72, y: 0.5)]

    // MARK: - Conflicts

    /// The table: columns `minmax(0, 1fr) 108px 108px` 8 apart, a 28-tall header with `padding: 0 14px 0 12px`
    /// and 4 under it, rows 28 tall `margin: 0 4px; padding: 0 10px 0 8px` with 6-point corners, 4 under the
    /// last; the buttons beside it 168 wide, 12 from it and 8 apart.
    static let conflictsSide: CGFloat = 108
    static let conflictsColumnGap: CGFloat = 8
    static let conflictsHeader: CGFloat = 28
    static let conflictsHeaderLeft: CGFloat = 12
    static let conflictsHeaderRight: CGFloat = 14
    static let conflictsRow: CGFloat = 28
    static let conflictsRowMargin: CGFloat = 4
    static let conflictsRowLeft: CGFloat = 8
    static let conflictsRowRight: CGFloat = 10
    static let conflictsButtons: CGFloat = 168
    static let conflictsButtonsGap: CGFloat = 12
    /// The summary once all is resolved: rows 28 tall, `padding: 0 10px`, in a box with `padding: 4px 0`.
    static let resolvedInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
    /// The rebase strip on top of the body: `min-height: 40px; padding: 4px 16px`, 14 before the lead.
    static let rebaseBarHeight: CGFloat = 40
    static let rebaseBarPadding: CGFloat = 16
    /// The green dot before `All 4 files resolved.`, 8 before the text.
    static let resolvedDot: CGFloat = 8

    // MARK: - Rollback and Delete

    /// The tree of Rollback Changes: `padding: 4px`, rows as in CHANGED FILES; taller trees scroll.
    static let rollbackTreePadding: CGFloat = 4
    static let rollbackTreeMaxHeight: CGFloat = 320
    /// "Delete local copies of added files": `height: 22px`.
    static let rollbackCheckRow: CGFloat = 22
    /// Delete… of CHANGED FILES: a 440-wide card, rows 24 tall in a box with `padding: 4px 10px`.
    static let trashDialogWidth: CGFloat = 440
    static let trashRow: CGFloat = 24
    static let trashBoxInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
    /// The tree menus: `width: 240px`.
    static let treeMenuWidth: CGFloat = 240

    // MARK: - Worktrees: Delete, Create PR and Push branch

    /// The busy banner of Delete: `padding: 10px 12px`, `#FFC66D14` fill, `#FFC66D55` border, radius 8.
    static let bannerInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    static let bannerFillAlpha: CGFloat = 0x14 / 255
    static let bannerBorderAlpha: CGFloat = 0x55 / 255
    static let bannerIconGap: CGFloat = 10
    /// Caps titles of the Delete sections and the box under each: `gap: 12px; margin-top: -6px`.
    static let sectionTitleHeight: CGFloat = 16
    /// The agent's copy icon in Delete rows: 13 points.
    static let forkIcon: CGFloat = 13
    /// The Name row of Create PR and Push branch: type select 112 wide, `/`, then the name.
    static let typeSelectWidth: CGFloat = 112
    static let nameSlashWidth: CGFloat = 20
    /// Push branch: a 480-wide card.
    static let pushDialogWidth: CGFloat = 480
}

/// Fonts of the Review mode between the token sizes.
enum ReviewType {
    /// 13-point semibold words.
    static var strong: NSFont { DesignTokens.Text.heading.resized(to: 13) }
    /// "Cannot be undone." in the Rollback dialog: `font-weight: 600` at 12 points.
    static var strong12: NSFont { DesignTokens.Text.heading.resized(to: 12) }
    /// Mono 12 of chips and counts.
    static var mono12: NSFont { DesignTokens.Text.monoSmall.resized(to: 12) }
    /// Semibold 12.5 of folder names.
    static var folder: NSFont { DesignTokens.Text.heading.resized(to: 12.5) }
    /// Semibold mono 13 of a folder name in a dialog title: `Delete 3 files in daemon?`.
    static var monoTitle: NSFont {
        NSFontManager.shared.convert(Typography.monoRow, toHaveTrait: .boldFontMask)
    }
    /// Mono 11.5 of the lines before a range note: `L47–49`.
    static var noteLines: NSFont { DesignTokens.Text.monoSmall.resized(to: 11.5) }
}
