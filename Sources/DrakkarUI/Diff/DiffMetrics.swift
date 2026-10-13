import AppKit

/// Geometry and fonts of diff rows, taken from the review diff on the Git board.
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
    /// Space above the first row and below the last.
    package let verticalPadding: CGFloat = Theme.Space.s8

    /// Column for note dots; clicking a line number adds a note there.
    package let noteColumn: CGFloat = Theme.Space.s16
    package let numberColumn: CGFloat
    /// Space between a line number and the column's right edge.
    package let numberPadding: CGFloat = Theme.Space.s8
    package let signColumn: CGFloat = Theme.Space.s20
    /// Left inset of the text on hunk header and fold rows.
    package let bannerInset: CGFloat = 32
    /// Space after the code before the document's right edge.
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

    /// Creates metrics for the code text style.
    ///
    /// - Parameter numberColumns: Which line numbers the gutter shows.
    package init(numberColumns: NumberColumns = .oldAndNew) {
        let style = Theme.Text.code
        // `TextStyle.nsFont` resolves the family through the system font's descriptor, which
        // never finds an installed family; the font manager does. A proportional fallback
        // would break the columns, so the last resort is the system monospaced font.
        let font =
            NSFontManager.shared.font(withFamily: style.family, traits: [], weight: 5, size: style.size)
            ?? NSFont.monospacedSystemFont(ofSize: style.size, weight: .regular)
        codeFont = font
        foldFont = Theme.Text.small.nsFont
        advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        rowHeight = style.lineHeight
        baseline = ((style.lineHeight - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
        // The board's 44 pt fits five digits; longer files grow the column instead of clipping.
        numberColumn = 44
        self.numberColumns = numberColumns
    }

    /// Width of a number column's text that fits `digits` digits, padding not included.
    package func numberColumnWidth(digits: Int) -> CGFloat {
        max(numberColumn, (CGFloat(digits) * advance).rounded(.up))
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
    /// A number column is its text width plus padding on the right, as the board's
    /// `width: 44px; padding-right: 8px` boxes.
    package init(metrics: DiffMetrics, mode: DiffMode, maxNumber: Int) {
        let digits = String(max(maxNumber, 1)).count
        let width = metrics.numberColumnWidth(digits: digits)
        noteX = 0
        if mode == .final {
            oldNumberRight = nil
            newNumberRight = metrics.noteColumn + width
            signX = newNumberRight + metrics.finalNumberPadding
            signWidth = metrics.finalBarWidth
            codeX = signX + metrics.finalBarWidth + metrics.finalBarGap
            gutterEnd = signX
            return
        }
        let slot = width + metrics.numberPadding
        switch metrics.numberColumns {
        case .oldAndNew:
            oldNumberRight = metrics.noteColumn + width
            newNumberRight = metrics.noteColumn + slot + width
        case .newOnly:
            oldNumberRight = nil
            newNumberRight = metrics.noteColumn + width
        }
        signX = newNumberRight + metrics.numberPadding
        signWidth = metrics.signColumn
        codeX = signX + metrics.signColumn
        gutterEnd = signX
    }
}
