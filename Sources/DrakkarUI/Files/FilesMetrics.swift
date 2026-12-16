import AppKit
import DrakkarCore

/// Sizes of the files: the tree of the Files panel, file tabs, code, Open file and Find in files.
enum FilesMetrics {
    // MARK: - Tree (Files panel)

    /// The header row, `Project | Changes` and the tree buttons, is `size-panel-header` high; the tree starts 4 under
    /// it or under the copy's row.
    static let treeHeaderGap: CGFloat = DesignTokens.Space.s4
    /// The row of the copy the tree shows, under the header, only with workspaces: 28 high, 2 under the header.
    static let pickerRowHeight: CGFloat = DesignTokens.Size.s28
    static let pickerRowGap: CGFloat = DesignTokens.Space.s2
    /// Tree rows: 26 high, 28 apart, `padding-left: 6px` plus 16 per level.
    static let treeRowHeight: CGFloat = DesignTokens.Size.s26
    /// Room a tree row leaves after its name: `padding-right: 8px`.
    static let treeRowRightPadding: CGFloat = DesignTokens.Space.s8
    static let treeRowSpacing: CGFloat = DesignTokens.Space.s2
    static let treeIndent: CGFloat = DesignTokens.Space.s16
    static let treeLeftPadding: CGFloat = DesignTokens.Space.s6
    static let treeChevron: CGFloat = 10
    /// Line icons (folders, files of no known type) fill the whole 16-point slot (`FileIcon.slot`), as type
    /// icons do and as the Git log's branch tree draws its folders.
    static let treeIcon: CGFloat = 16
    /// From the chevron to the icon, so a child's chevron stands centred under its parent's icon.
    ///
    /// `treeIndent + treeChevron / 2 == treeChevron + treeChevronGap + treeIcon / 2`. A file keeps the chevron's
    /// room empty, so the icons of one level stand in one column.
    static let treeChevronGap: CGFloat = DesignTokens.Space.s3
    /// Between a note's lock and its text, and between a link's name and its target.
    static let treeGap: CGFloat = DesignTokens.Space.s6
    /// A link's arrow badge: 9 points over the folder icon's corner, 3 points out.
    static let treeLinkBadge: CGFloat = 9
    static let treeLinkBadgeOffset: CGFloat = 3
    /// The lock before "No permission to read this folder".
    static let treeNoteIcon: CGFloat = 13
    /// The `ignored` chip in Open file and Find in files: `padding: 0 5px`, a 15-point line in a 1-point border, radius 4.
    static let ignoredChipPadding = Scale.length(5)
    static let ignoredChipHeight = Scale.length(17)
    static let ignoredChipRadius = DesignTokens.Radius.xs
    static let ignoredChipFont = CGFloat(DesignTokens.Text.monoTiny.size)
    /// The branch icon of the copy above the tree.
    static let pickerIcon: CGFloat = 13

    // MARK: - Tabs, banners and the find strip

    /// The line icon of a file's tab, and of the terminal's find card.
    static let tabIcon: CGFloat = 13
    static let tabCloseIcon: CGFloat = 12
    /// The find strip's (Find ⌘F) first row: `height: 38px`.
    static let findRowHeight = Scale.length(38)
    /// Bars under the tabs: `padding: 0 16px; gap: 10px`.
    static let barPadding: CGFloat = DesignTokens.Space.s16
    static let barGap: CGFloat = DesignTokens.Space.s10
    /// Banner while the agent's version waits or a save failed: `min-height: 40px`.
    static let bannerHeight: CGFloat = DesignTokens.Size.s40
    static let bannerButtonHeight: CGFloat = DesignTokens.Size.s26
    /// The failed-save banner's icon: 14 points.
    static let bannerIcon: CGFloat = 14
    static let bannerIconStroke: CGFloat = 2
    /// Delete… confirmation: `width: 440px`.
    static let deleteDialogWidth = Scale.length(440)
    /// The question of Send to, Replace N files on <machine>: `width: 440px`.
    static let sendDialogWidth = Scale.length(440)
    /// Send to › with the project's machines: `width: 200px`.
    static let sendMenuWidth = Scale.length(200)
    /// Git › with Add to .gitignore, Add to .git/info/exclude and Rollback…: as wide as its longest row
    /// (`width: max-content`).
    static let gitMenuWidths = Scale.length(160)...Scale.length(360)
    /// The "can't be read" label in the middle of the work area.
    static let emptyTitleHeight: CGFloat = DesignTokens.Size.s20

    // MARK: - Code

    /// Code: 13 pt mono on 22 pt lines.
    static let codeFontSize: CGFloat = 13
    static let codeLineHeight: CGFloat = 22
    /// Gutter: numbers in 50 (10 of it padding), a 3 wide change bar against the gutter's right
    /// edge, a 1-point divider; the code starts 10 past the divider.
    static let numberColumn: CGFloat = 50
    /// Digits the 50-point number column fits; each digit past them widens it by one column.
    static let numberColumnDigits = 4
    static let numberPadding: CGFloat = 10
    static let changeBarWidth: CGFloat = 3
    static let gutterDivider: CGFloat = 1
    static let codePadding: CGFloat = DesignTokens.Space.Base.s10
    /// Columns between tab stops.
    static let tabColumns = 4
    /// The gutter's whole width, and where the code starts.
    static let gutterWidth: CGFloat = numberColumn + changeBarWidth + gutterDivider
    static let codeOrigin: CGFloat = gutterWidth + codePadding

    /// The editor's number column for a file of `lineCount` lines: wider than ``numberColumn``
    /// once the numbers have more than ``numberColumnDigits`` digits, so they keep their left space.
    static func numberColumn(lineCount: Int) -> CGFloat {
        let extra = max(0, String(max(1, lineCount)).count - numberColumnDigits)
        return numberColumn + (CGFloat(extra) * CodeTextView.columnWidth).rounded(.up)
    }
    /// Change map, left of the scroller over the code.
    static let changeMapWidth: CGFloat = 6
    static let changeMapInset: CGFloat = 1
    /// Corners of a change mark: `border-radius: 1px`.
    static let markRadius = DesignTokens.Radius.s4xs
    /// The red tick where lines were removed: 2 high.
    static let removedTick: CGFloat = 2
    /// Wavy underline of a diagnostic.
    static let squiggleHeight: CGFloat = 3
    static let squiggleStep: CGFloat = 4
    /// Widest line the editor lays out without wrapping; TextKit 2 does not lay out in an
    /// infinitely wide container.
    static let maximumLineWidth: CGFloat = 1_000_000

    // MARK: - Popups

    /// Completion: `width: 380px; padding: 4px`, rows 26.
    static let completionWidth = Scale.length(380)
    static let completionRow: CGFloat = DesignTokens.Size.s26
    static let completionKindColumn: CGFloat = DesignTokens.Size.s18
    static let completionFooter: CGFloat = DesignTokens.Size.s26
    static let completionVisibleRows = 8
    /// Open file: 640 wide, 84 below the window top; header 44, footer 32, rows 28.
    static let quickWidth = Scale.length(640)
    static let panelTop = Scale.length(84)
    static let panelHeader: CGFloat = DesignTokens.Size.s44
    static let panelFooter: CGFloat = DesignTokens.Size.s32
    static let panelRow: CGFloat = DesignTokens.Size.s28
    static let quickVisibleRows = 12
    /// Find in files: 780 wide; scope row 38, matches 293 high, preview header 30, empty state 508.
    static let findWidth = Scale.length(780)
    static let findScopeRow = Scale.length(38)
    static let findList = Scale.length(293)
    static let findPreviewHeader: CGFloat = DesignTokens.Size.s30
    static let findPreviewLines = 8
    static let findEmpty = Scale.length(508)
    static let findOption: CGFloat = DesignTokens.Size.s28
    static let findOptionHeight: CGFloat = DesignTokens.Size.s26
    /// The mask button and folder field: 24 high; the mask menu 200 wide.
    static let maskHeight: CGFloat = DesignTokens.Size.s24
    static let maskMenuWidth = Scale.length(200)
    /// The folder field of Directory: wide enough for a few levels.
    static let findFolderWidth = Scale.length(180)
    /// The note under "No matches": `max-width: 560px`.
    static let findEmptyTextWidth = Scale.length(560)
    /// Searching in the middle of the empty results: a spinner 12 across with a 1.5 line, 8 before its words.
    static let findLoadingSpinner: CGFloat = DesignTokens.Space.s12
    static let findLoadingGap = DesignTokens.Space.s8
    /// Searching in a panel's footer: a spinner 11 across with a 1.5 line, 6 before its words.
    static let footerSpinner = Scale.length(11)
    static let footerSpinnerGap = DesignTokens.Space.s6
    static let spinnerLine = Scale.length(1.5)
    /// Icons of the panels: search 15, folder and branch 12.
    static let panelIcon: CGFloat = 15
    static let smallIcon: CGFloat = 12
    static let previewNumberColumn: CGFloat = 44
    static let previewNumberPadding: CGFloat = 16
    /// Find bar: field 320 × 28, options 24 × 22, the match label at least 64 wide.
    static let findFieldWidth = Scale.length(320)
    static let findBarOption: CGFloat = DesignTokens.Size.s24
    static let findBarOptionHeight = Scale.length(22)
    static let findReplaceIndent = Scale.length(40)
    /// The Replace row: `min-height: 36px`.
    static let findReplaceRow: CGFloat = DesignTokens.Size.s36
    /// Option toggles: 11.5 pt in the find bar, 12 pt in Find in files.
    static let findBarOptionFont = CGFloat(DesignTokens.Text.hint.size)
    static let findPanelOptionFont = CGFloat(DesignTokens.Text.small.size)
    /// The chevron before the field: 22 wide.
    static let findChevronWidth: CGFloat = 22
    /// Room the find bar keeps right of the field for its buttons when the window is narrow.
    static let findBarReserve = Scale.length(300)

    // MARK: - Comparison

    /// The branch icon of the bars over a conflicted file and its comparison of HEAD and incoming:
    /// 13 points.
    static let conflictBarIcon: CGFloat = 13
    /// Chevrons are stroked 2.4 on the 24 grid.
    static let chevronStroke: CGFloat = 2.4
    /// Left inset of the panels' rows: `padding: 0 9px 0 14px`.
    static let panelInset: CGFloat = DesignTokens.Space.s14
    /// Status bar: `gap: 18px`.
    static let statusGap: CGFloat = DesignTokens.Space.s18

    // MARK: - Markdown preview

    /// Editor | Split | Preview: `top: 8px`, and this gap left of the code's scroller in every mode, so it stays
    /// under the mouse when clicked and the mouse coming off the scroller crosses the text first.
    static let markdownSwitchTop: CGFloat = 8
    static let markdownSwitchScrollerGap: CGFloat = 6
    /// The zoom group of a picture without the switch: 14 from the right.
    static let pictureControlRight: CGFloat = 14
    /// Segments 26×22 with a 14-point icon, 2 apart in a 2-point inset track.
    static let markdownSegmentWidth: CGFloat = 26
    static let markdownSegmentHeight: CGFloat = 22
    static let markdownSegmentIcon: CGFloat = 14
    static let markdownSwitchInset: CGFloat = 2
    /// The narrowest a side of Split gets while the divider is dragged.
    static let markdownMinimumSide: CGFloat = 160
    /// The pause in typing after which Split renders the text again.
    static let markdownRenderDelay = Duration.milliseconds(150)

    // MARK: - CSV table

    /// A column is as wide as its content, from 48 to 280; dragged, no narrower than 32.
    static let csvColumnMinWidth: CGFloat = 48
    static let csvColumnMaxWidth: CGFloat = 280
    static let csvColumnDraggedMinWidth: CGFloat = 32
    /// Room in a cell beside its text: `padding: 0 8px`.
    static let csvCellPadding: CGFloat = 8
    /// The header: 28 high (`size-control`), in the code font as the cells are.
    static let csvHeaderHeight: CGFloat = 28
    /// The sort arrow: 12 points, 4 from the label.
    static let csvSortArrow: CGFloat = 12
    static let csvSortArrowGap: CGFloat = 4
    /// The zone either side of a column's right edge in the header that drags its width.
    static let csvResizeZone: CGFloat = 6
    /// The filter strip over the table: the field 28 high, 8 from the top as Editor | Split | Preview is, and 8
    /// from the strip's bottom; 12 from the left, and room on the right for the switch.
    static let csvFilterBarHeight: CGFloat = 44
    static let csvFilterFieldWidth = Scale.length(280)
    static let csvFilterFieldHeight: CGFloat = 28
    static let csvFilterLeft: CGFloat = 12
    static let csvFilterRightRoom: CGFloat = 126
    /// Corners of a filter match's pill in a cell: `border-radius: 2px`.
    static let csvMatchRadius = DesignTokens.Radius.s3xs
    /// The empty table's words stand this much above the middle: `padding-bottom: 72px`.
    static let csvEmptyLift: CGFloat = 72
    /// Room past the widest of a column's characters: the cell's padding and 4 more.
    static let csvColumnSlack: CGFloat = 20

    // MARK: - Workbook sheets

    /// The strip of a workbook's sheets under its table: 32 high, `padding: 0 8px`; a sheet's tab 22 high, 2 from the
    /// next, `padding: 0 10px` around its name in 12.5 pt, and no wider than 200.
    static let sheetStripHeight: CGFloat = 32
    static let sheetStripPadding: CGFloat = 8
    static let sheetTabHeight: CGFloat = 22
    static let sheetTabGap: CGFloat = 2
    static let sheetTabPadding: CGFloat = 10
    static let sheetTabMaxWidth: CGFloat = 200

    // MARK: - Picture viewer

    /// Space around a picture and a PDF's pages: `padding: 24px`; pages 12 apart.
    static let viewerMargin: CGFloat = 24
    static let pdfPageGap: CGFloat = 12
    /// Cells of the checkerboard under a picture: 8 points at any zoom.
    static let checkerCell: CGFloat = 8
    /// The zoom group: −, the percent 46 wide, +, a 1 × 14 divider 2 off its neighbours, then Fit and
    /// 1:1 as words in segments padded 7 at 11.5 pt; it stands 8 left of SVG's Editor | Split | Preview.
    static let zoomPercentWidth: CGFloat = 46
    static let zoomTextPadding: CGFloat = 7
    static let zoomDividerHeight: CGFloat = 14
    static let zoomDividerMargin: CGFloat = 2
    static let zoomSwitchGap: CGFloat = 8
    /// The line under a picture's words, such as where an SVG breaks: 16 high, 4 below them.
    static let viewerDetailHeight: CGFloat = DesignTokens.Size.s16
    static let viewerDetailGap: CGFloat = DesignTokens.Space.s4
    /// Pause in typing after which Split says an SVG is broken; until then the last picture stays.
    static let svgErrorDelay = Duration.milliseconds(500)
}

/// Fonts of the tree and the editor built from the type tokens.
enum FilesFonts {
    /// The editor's code font: the code style at 13 pt.
    static var code: NSFont { DesignTokens.Text.code.resized(to: FilesMetrics.codeFontSize) }
    /// Code in popups and previews: the code style as it is (12.5 pt).
    static var codeSmall: NSFont { DesignTokens.Text.code.nsFont }
    /// The text of a find field, which is chrome: the code style (12.5 pt) at Interface font size.
    static var findField: NSFont { DesignTokens.Text.code.scaled(by: InterfaceScale.factor).nsFont }
    /// The query in Find in files, in its field and its empty state: mono 13 at Interface font size.
    static var findPanelField: NSFont { DesignTokens.Text.code.resized(to: Scale.font(FilesMetrics.codeFontSize)) }
    /// Mono 11 for hints and counts.
    static var monoSmall: NSFont { DesignTokens.Text.monoSmall.nsFont }
    /// Tree rows and tab names.
    static var row: NSFont { Typography.row }
    /// Mono 12 for paths in the chrome: Find in files' folder field and preview header.
    static var pathCaption: NSFont { DesignTokens.Text.monoLabel.nsFont }
    /// A table's header: the code font at 13 pt, medium.
    static var csvHeader: NSFont {
        let code = DesignTokens.Text.code
        return TextStyle(
            family: code.family,
            size: FilesMetrics.codeFontSize,
            lineHeight: code.lineHeight,
            weight: 500,
            tracking: 0
        )
        .nsFont
    }
    /// Matched letters in Open file: semibold 13.
    static var matchedLetters: NSFont { DesignTokens.Text.title.resized(to: DesignTokens.Text.body.size) }
}
