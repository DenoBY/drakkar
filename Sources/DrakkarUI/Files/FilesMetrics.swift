import AppKit
import DrakkarCore

/// Sizes of the Files mode: tree, tabs, code, Open file, Find in files and the comparison.
enum FilesMetrics {
    // MARK: - Tree (sidebar)

    /// Copy picker and `All | Changes`: `height: 28px; margin-bottom: 4px`.
    static let treeHeaderHeight = Scale.length(28)
    static let treeHeaderGap = Scale.length(4)
    /// The copy picker's own row above `All | Changes`, only with workspaces:
    /// 28 high, `margin-bottom: 2px`.
    static let pickerRowGap = Scale.length(2)
    /// Tree rows: 26 high, 28 apart, `padding-left: 6px` plus 16 per level.
    static let treeRowHeight = Scale.length(26)
    static let treeRowSpacing = Scale.length(2)
    static let treeIndent = Scale.length(16)
    static let treeLeftPadding = Scale.length(6)
    static let treeChevron: CGFloat = 10
    /// A folder's outline, centred in the 16-point icon slot (`FileIcon.slot`) that type icons fill.
    static let treeIcon: CGFloat = 14
    static let treeGap = Scale.length(6)
    /// A link's arrow badge: 9 points over the folder icon's corner, 3 points out.
    static let treeLinkBadge: CGFloat = 9
    static let treeLinkBadgeOffset: CGFloat = 3
    /// The lock before "No permission to read this folder".
    static let treeNoteIcon: CGFloat = 13
    /// The `ignored` chip in Open file and Find in files: `padding: 0 5px`, a 15-point line in a 1-point border, radius 4.
    static let ignoredChipPadding = Scale.length(5)
    static let ignoredChipHeight = Scale.length(17)
    static let ignoredChipRadius: CGFloat = 4
    static let ignoredChipFont = CGFloat(Scale.font(10.5))
    /// The copy picker's branch icon and chevron.
    static let pickerIcon: CGFloat = 13
    static let pickerChevron: CGFloat = 10
    /// Width of the copy picker menu: the sidebar's content width.
    static let pickerMenuWidth: CGFloat = 256

    // MARK: - Tabs, banners and the find strip

    /// File tab: `padding: 0 8px 0 14px; gap: 6px`, close button 20.
    static let tabLeftPadding = Scale.length(14)
    static let tabRightPadding = Scale.length(8)
    static let tabGap = Scale.length(8)
    static let tabIcon: CGFloat = 13
    static let tabClose: CGFloat = 20
    static let tabCloseIcon: CGFloat = 12
    /// The ▾ after file tabs that scroll: 28×26.
    static let overflowButtonHeight = Scale.length(26)
    /// The find strip's (Find ⌘F) first row: `height: 38px`.
    static let findRowHeight = Scale.length(38)
    /// Bars under the tabs: `padding: 0 16px; gap: 10px`.
    static let barPadding = Scale.length(16)
    static let barGap = Scale.length(10)
    /// Banner while the agent's version waits or a save failed: `min-height: 40px`.
    static let bannerHeight = Scale.length(40)
    static let bannerButtonHeight = Scale.length(26)
    /// The failed-save banner's icon: 14 points.
    static let bannerIcon: CGFloat = 14
    /// The comparison toolbar's separator: 18 high.
    static let separatorHeight = Scale.length(18)
    /// Delete… confirmation: `width: 440px`.
    static let deleteDialogWidth = Scale.length(440)
    /// "No file open": the mark 56 x 40, 24 above two 30 high rows in a 220 column (10 padding),
    /// the block 36 above the middle.
    static let emptyMarkWidth: CGFloat = 56
    static let emptyMarkHeight: CGFloat = 40
    static let emptyMarkGap = Scale.length(24)
    static let emptyColumn = Scale.length(220)
    static let emptyRow = Scale.length(30)
    static let emptyRowPadding = Scale.length(10)
    static let emptyRise = Scale.length(36)
    /// The "can't be read" label in the middle of the work area.
    static let emptyTitleHeight = Scale.length(20)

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
    /// The gutter's whole width, and where the code starts; the comparison's columns use the same.
    static let gutterWidth: CGFloat = numberColumn + changeBarWidth + gutterDivider
    static let codeOrigin: CGFloat = gutterWidth + codePadding

    /// The editor's number column for a file of `lineCount` lines: wider than ``numberColumn``
    /// once the numbers have more than ``numberColumnDigits`` digits, so they keep their left space.
    static func numberColumn(lineCount: Int) -> CGFloat {
        let extra = max(0, String(max(1, lineCount)).count - numberColumnDigits)
        return numberColumn + (CGFloat(extra) * CodeTextView.columnWidth).rounded(.up)
    }
    /// Change map right of the code.
    static let changeMapWidth: CGFloat = 10
    static let changeMapInset: CGFloat = 2
    /// Corners of a change mark: `border-radius: 1px`.
    static let markRadius: CGFloat = 1
    /// The red tick where lines were removed: 2 high.
    static let removedTick: CGFloat = 2
    /// Wavy underline of a diagnostic.
    static let squiggleHeight: CGFloat = 3
    static let squiggleStep: CGFloat = 4
    /// Widest line the editor lays out without wrapping; TextKit 2 does not lay out in an
    /// infinitely wide container.
    static let maximumLineWidth: CGFloat = 1_000_000
    /// Space at the bottom of the text, so the last line can scroll up from the edge.
    static let bottomOverscroll: CGFloat = 200

    // MARK: - Popups

    /// Completion: `width: 380px; padding: 4px`, rows 26.
    static let completionWidth = Scale.length(380)
    static let completionRow = Scale.length(26)
    static let completionKindColumn = Scale.length(18)
    static let completionFooter = Scale.length(26)
    static let completionVisibleRows = 8
    /// Open file: 640 wide, 84 below the window top; header 44, footer 32, rows 28.
    static let quickWidth = Scale.length(640)
    static let panelTop = Scale.length(84)
    static let panelHeader = Scale.length(44)
    static let panelFooter = Scale.length(32)
    static let panelRow = Scale.length(28)
    static let quickVisibleRows = 12
    /// Find in files: 780 wide; scope row 38, matches 293 high, preview header 30, empty state 508.
    static let findWidth = Scale.length(780)
    static let findScopeRow = Scale.length(38)
    static let findList = Scale.length(293)
    static let findPreviewHeader = Scale.length(30)
    static let findPreviewLines = 8
    static let findEmpty = Scale.length(508)
    static let findOption = Scale.length(28)
    static let findOptionHeight = Scale.length(26)
    /// The mask button and folder field: 24 high; the mask menu 200 wide.
    static let maskHeight = Scale.length(24)
    static let maskMenuWidth = Scale.length(200)
    /// The folder field of Directory: wide enough for a few levels.
    static let findFolderWidth = Scale.length(180)
    /// The note under "No matches": `max-width: 560px`.
    static let findEmptyTextWidth = Scale.length(560)
    /// Icons of the panels: search 15, folder and branch 12.
    static let panelIcon: CGFloat = 15
    static let smallIcon: CGFloat = 12
    static let previewNumberColumn: CGFloat = 44
    static let previewNumberPadding: CGFloat = 16
    /// Find bar: field 320 × 28, options 24 × 22, the match label at least 64 wide.
    static let findFieldWidth = Scale.length(320)
    static let findBarOption = Scale.length(24)
    static let findBarOptionHeight = Scale.length(22)
    static let findLabelWidth = Scale.length(64)
    static let findReplaceIndent = Scale.length(40)
    /// The Replace row: `min-height: 36px`.
    static let findReplaceRow = Scale.length(36)
    /// Option toggles: 11.5 pt in the find bar, 12 pt in Find in files.
    static let findBarOptionFont = CGFloat(Scale.font(11.5))
    static let findPanelOptionFont = CGFloat(Scale.font(12))
    /// The chevron before the field: 22 wide.
    static let findChevronWidth: CGFloat = 22
    /// Room the find bar keeps right of the field for its buttons when the window is narrow.
    static let findBarReserve = Scale.length(300)

    // MARK: - Comparison

    static let mergeHeader = Scale.length(30)
    static let mergeStrip = Scale.length(30)
    static let mergeChipHeight = Scale.length(24)
    static let mergeStripButton = Scale.length(22)
    /// The ✓ in a chosen strip button: 11 points, stroke 2.6 on the 24 grid.
    static let mergeTick: CGFloat = 11
    static let tickStroke: CGFloat = 2.6
    /// The branch icon of the bars over a conflicted file and its comparison of HEAD and incoming:
    /// 13 points.
    static let conflictBarIcon: CGFloat = 13
    /// Chevrons are stroked 2.4 on the 24 grid.
    static let chevronStroke: CGFloat = 2.4
    /// Left inset of the panels' rows: `padding: 0 9px 0 14px`.
    static let panelInset = Scale.length(14)
    /// Status bar: `gap: 18px`.
    static let statusGap = Scale.length(18)

    // MARK: - Markdown preview

    /// Editor | Split | Preview: `top: 8px`, 14 from the right over the preview; over the code it stands
    /// this gap left of the scroller, so the mouse coming off the scroller crosses the text first.
    static let markdownSwitchTop: CGFloat = 8
    static let markdownSwitchScrollerGap: CGFloat = 6
    static let markdownSwitchRight: CGFloat = 14
    /// Segments 26×22 with a 14-point icon, 2 apart in a 2-point inset track.
    static let markdownSegmentWidth: CGFloat = 26
    static let markdownSegmentHeight: CGFloat = 22
    static let markdownSegmentIcon: CGFloat = 14
    static let markdownSwitchInset: CGFloat = 2
    /// The narrowest a side of Split gets while the divider is dragged.
    static let markdownMinimumSide: CGFloat = 160
    /// The pause in typing after which Split renders the text again.
    static let markdownRenderDelay = Duration.milliseconds(150)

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
    static let zoomTextFont: Double = 11.5
    static let zoomSwitchGap: CGFloat = 8
    /// The line under a picture's words, such as where an SVG breaks: 16 high, 4 below them.
    static let viewerDetailHeight = Scale.length(16)
    static let viewerDetailGap = Scale.length(4)
    /// Pause in typing after which Split says an SVG is broken; until then the last picture stays.
    static let svgErrorDelay = Duration.milliseconds(500)
}

/// Fonts of the Files mode built from the type tokens.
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
    /// Folder rows: semibold.
    static var folder: NSFont { DesignTokens.Text.title.resized(to: Scale.font(12.5)) }
    /// Mono 12 in the code: the Merge… editor's small glyphs.
    static var codeCaption: NSFont { DesignTokens.Text.code.resized(to: 12) }
    /// Mono 12 for paths in the chrome: Find in files' folder field and preview header.
    static var pathCaption: NSFont { DesignTokens.Text.code.resized(to: Scale.font(12)) }
    /// `Yours` and `claude's` over the comparison: medium 12.
    static var sideTitle: NSFont { DesignTokens.Text.bodyStrong.resized(to: Scale.font(12)) }
    /// Matched letters in Open file: semibold 13.
    static var matchedLetters: NSFont { DesignTokens.Text.title.resized(to: Scale.font(13)) }
}
