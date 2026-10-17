import AppKit

/// Geometry and fonts of diff rows, taken from the review diff on the approved board
/// `.claude/boards/Git.dc.html` (the same rows appear on CommitDiff.dc.html).
package struct DiffMetrics {
    /// Which line numbers the gutter shows.
    package enum NumberColumns: Sendable {
        /// Old and new numbers side by side, as in Review and the commit diff tab.
        case oldAndNew
        /// The new number only, as in the Commit dialog.
        case newOnly
    }

    package let codeFont: NSFont
    /// Font of the text on a fold row.
    package let foldFont: NSFont
    /// Width of one character of `codeFont`.
    package let advance: CGFloat
    /// Distance from a row's top to the code baseline.
    package let baseline: CGFloat

    package let rowHeight: CGFloat
    package let foldHeight: CGFloat = 24
    /// Space above the first row: none, so the first row starts right under whatever sits above the
    /// diff (the board's `padding: 8px 0` left an empty band there).
    package let topPadding: CGFloat = 0
    /// Space below the last row.
    package let bottomPadding: CGFloat = Theme.Space.s8

    /// Column for note dots; clicking a line number adds a note there.
    package let noteColumn: CGFloat = Theme.Space.s16
    /// Space left of the note column: Review's 4 points keep the background of ↶ off the diff's edge
    /// (`.claude/boards/ReviewHunkRollback.dc.html`).
    package let noteInset: CGFloat
    /// Fewest digits a number column is sized for.
    package let minimumNumberDigits = 2
    /// Space between a line number and the column's right edge.
    package let numberPadding: CGFloat = Theme.Space.s8
    package let signColumn: CGFloat = Theme.Space.s20
    /// Left inset of the text on hunk header and fold rows.
    package let bannerInset: CGFloat = 32
    /// Space after the longest line before the document's right edge, when that line is cut off.
    package let trailingPadding: CGFloat = Theme.Space.s16

    /// Final: space between the number and its column edge.
    package let finalNumberPadding: CGFloat = Theme.Space.s10
    /// Final: width of the change bar in the margin.
    package let finalBarWidth: CGFloat = 3
    /// Final: height of the red tick where code was cut.
    package let finalCutHeight: CGFloat = 2
    /// Final: space between the bar and the code.
    package let finalBarGap: CGFloat = 15

    /// Width of the change map beside the scroll view, its left border included.
    package let changeMapWidth: CGFloat = 10
    /// Inset of change marks from the sides of the map.
    package let changeMapInset: CGFloat = Theme.Space.s2
    /// Smallest change mark, so a one-line change in a long file is still visible.
    package let changeMapMinimumMark: CGFloat = Theme.Space.s2

    package let numberColumns: NumberColumns

    /// Width of the menu of picked lines, from `.claude/boards/ReviewNavigation.dc.html`.
    package static let lineMenuWidth: CGFloat = 330
    /// How far into the code the menu opens when a key, not a click, opens it.
    package static let lineMenuIndent: CGFloat = 160
    /// The "Copied …" notice fades sooner than other notices: 3 s on the ReviewNavigation board.
    package static let copyNoticeLifetime: Duration = .seconds(3)

    /// The ↶ button of a hovered block of changes in the note column, from `ReviewHunkRollback.dc.html`.
    static let rollbackButton: CGFloat = 16
    static let rollbackIcon: CGFloat = 12
    /// Opacity of the primary text colour behind ↶ under the mouse: the board's `rgba(255,255,255,.08)`.
    static let rollbackHoverAlpha: CGFloat = 0.08

    /// Creates metrics for the code text style.
    ///
    /// - Parameters:
    ///   - numberColumns: Which line numbers the gutter shows.
    ///   - noteInset: Space left of the note column.
    package init(numberColumns: NumberColumns = .oldAndNew, noteInset: CGFloat = 0) {
        let style = Theme.Text.code
        let font = style.nsFont
        codeFont = font
        foldFont = Theme.Text.small.nsFont
        advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        rowHeight = style.lineHeight
        baseline = ((style.lineHeight - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
        self.numberColumns = numberColumns
        self.noteInset = noteInset
    }

    /// Width of a number column's text that fits `digits` digits (at least ``minimumNumberDigits``),
    /// padding not included.
    package func numberColumnWidth(digits: Int) -> CGFloat {
        (CGFloat(max(digits, minimumNumberDigits)) * advance).rounded(.up)
    }
}

/// Horizontal positions of the columns of one laid-out diff.
package struct DiffColumns: Sendable, Equatable {
    package var noteX: CGFloat
    /// Right edge of the old number, `nil` when the old column is hidden.
    package var oldNumberRight: CGFloat?
    package var newNumberRight: CGFloat
    package var signX: CGFloat
    package var signWidth: CGFloat
    package var codeX: CGFloat
    /// The area that reacts to clicks as "line number".
    package var gutterEnd: CGFloat

    /// Lays out the columns for a mode and the widest line number.
    ///
    /// A number column is as wide as the digits of `maxNumber` plus padding on the right.
    ///
    /// - Parameters:
    ///   - metrics: Fonts and sizes of the rows.
    ///   - mode: How the file is shown.
    ///   - maxNumber: The largest line number in the file.
    ///   - hasOldNumbers: False for an added file: the old number column is left out.
    ///   - hasNewNumbers: False for a deleted file: the new number column is left out.
    package init(
        metrics: DiffMetrics,
        mode: DiffMode,
        maxNumber: Int,
        hasOldNumbers: Bool = true,
        hasNewNumbers: Bool = true
    ) {
        let digits = String(max(maxNumber, 1)).count
        let width = metrics.numberColumnWidth(digits: digits)
        noteX = metrics.noteInset
        let numbersX = noteX + metrics.noteColumn
        if mode == .final {
            oldNumberRight = nil
            newNumberRight = numbersX + width
            signX = newNumberRight + metrics.finalNumberPadding
            signWidth = metrics.finalBarWidth
            codeX = signX + metrics.finalBarWidth + metrics.finalBarGap
            gutterEnd = signX
            return
        }
        let slot = width + metrics.numberPadding
        switch metrics.numberColumns {
        case .oldAndNew where hasOldNumbers && hasNewNumbers:
            oldNumberRight = numbersX + width
            newNumberRight = numbersX + slot + width
        case .oldAndNew where !hasNewNumbers && hasOldNumbers:
            oldNumberRight = numbersX + width
            newNumberRight = numbersX + width
        case .oldAndNew, .newOnly:
            oldNumberRight = nil
            newNumberRight = numbersX + width
        }
        signX = newNumberRight + metrics.numberPadding
        signWidth = metrics.signColumn
        codeX = signX + metrics.signColumn
        gutterEnd = signX
    }

    /// Columns `text` takes as ``DiffLineRenderer`` draws it: a tab goes on to the next multiple of four,
    /// a wide character (CJK, an emoji) takes two, a combining mark none.
    ///
    /// Wide characters come from a fallback font about twice as wide as a column; counted as one, the
    /// end of such a line would be out of reach of the scroll.
    package static func columns(of text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars {
            count += scalar == "\t" ? 4 - count % 4 : TranscriptWrap.columns(of: scalar)
        }
        return count
    }

    /// Width of the scrolled document whose longest line takes `columns` columns.
    ///
    /// - Parameters:
    ///   - columns: Columns of the longest line, from ``columns(of:)``.
    ///   - metrics: The metrics these columns were laid out with.
    ///   - visibleWidth: Width the scroll view shows, without the room a scroller takes.
    /// - Returns: `visibleWidth` while the longest line ends within it, so nothing scrolls sideways;
    ///   otherwise the end of that line and `trailingPadding` after it.
    package func documentWidth(longestLine columns: Int, metrics: DiffMetrics, visibleWidth: CGFloat) -> CGFloat {
        let codeEnd = codeX + CGFloat(columns) * metrics.advance
        return codeEnd <= visibleWidth ? visibleWidth : codeEnd + metrics.trailingPadding
    }
}
