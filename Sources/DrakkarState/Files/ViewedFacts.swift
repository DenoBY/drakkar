import DrakkarCore
import Observation

@Observable
package final class ViewedFacts {
    /// What the viewer found in the picture it shows; `nil` when it shows none.
    package internal(set) var picture: ViewerFacts?
    /// What the table of a CSV or TSV file shows; `nil` until the table is read.
    package internal(set) var table: TableFacts?
    /// What the table of a workbook shows; `nil` until the viewer read it.
    package internal(set) var spreadsheet: SpreadsheetFacts?
    /// What the player found in the video; `nil` until it loaded it.
    package internal(set) var video: VideoFacts?
    /// The malformed row of the table the next click on the status bar's warning goes to, counting from the first.
    package internal(set) var nextMalformed = 0

    func forgetViewed() {
        picture = nil
        spreadsheet = nil
        video = nil
    }
}

/// What the table of a CSV or TSV file shows, for the status bar.
package struct TableFacts: Sendable, Hashable {
    /// Rows under the header.
    package var rows: Int
    package var columns: Int
    /// Rows the filter leaves; `nil` while nothing is typed in it.
    package var shownRows: Int?
    /// The malformed rows, one-based as the table numbers them, in file order.
    package var malformedRows: [Int]
    /// The file line each malformed row starts on.
    package var malformedLines: [Int]
    /// The delimiter the table was read with.
    package var delimiter: CSVDelimiter
    /// True when the delimiter was found in the text, false when it was picked in the status bar.
    package var isDetected: Bool

    package init(
        rows: Int,
        columns: Int,
        shownRows: Int? = nil,
        malformedRows: [Int] = [],
        malformedLines: [Int] = [],
        delimiter: CSVDelimiter,
        isDetected: Bool
    ) {
        self.rows = rows
        self.columns = columns
        self.shownRows = shownRows
        self.malformedRows = malformedRows
        self.malformedLines = malformedLines
        self.delimiter = delimiter
        self.isDetected = isDetected
    }
}

/// What the table of a workbook shows, for the status bar.
package struct SpreadsheetFacts: Sendable, Hashable {
    /// Rows of the sheet shown under its header row.
    package var rows: Int
    package var columns: Int
    /// Rows the filter leaves; `nil` while nothing is typed in it.
    package var shownRows: Int?

    package init(rows: Int, columns: Int, shownRows: Int? = nil) {
        self.rows = rows
        self.columns = columns
        self.shownRows = shownRows
    }
}

/// What the player found in a video, for the status bar.
package struct VideoFacts: Sendable, Hashable {
    /// The picture as shown, turned as the video asks, in pixels.
    package var width: Int
    package var height: Int
    package var duration: Duration

    package init(width: Int, height: Int, duration: Duration) {
        self.width = width
        self.height = height
        self.duration = duration
    }
}

/// What the viewer found in the picture it shows, for the status bar.
package enum ViewerFacts: Sendable, Hashable {
    /// An image in pixels, or an SVG in its own units.
    case size(width: Int, height: Int)
    /// A PDF: the page at the middle of the view, one-based, and the number of pages.
    case page(Int, of: Int)
}
