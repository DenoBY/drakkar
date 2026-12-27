import Foundation

/// Sizes the transcript is laid out with; the view fills them from the theme and the font.
nonisolated struct TranscriptGeometry: Equatable {
    var width: CGFloat
    /// Advance of one cell of the monospaced font.
    var charWidth: CGFloat
    var lineHeight: CGFloat
    /// Width of the column a `⏺` or `⎿` sits in; text levels step by it.
    var gutterWidth: CGFloat
    var paddingTop: CGFloat
    var paddingLeft: CGFloat
    var paddingRight: CGFloat
    var paddingBottom: CGFloat
    var itemGap: CGFloat
    var promptGap: CGFloat
    /// Space between the text and the edge of a prompt card, vertically and horizontally.
    var cardPadding: CGSize
    var cardMarginBottom: CGFloat
    /// `>` and the space after it.
    var cardMarkerWidth: CGFloat
    /// The time at the right edge of a card and the space before it.
    var cardTimeWidth: CGFloat
    /// Space under a strip that scrolls sideways, with its scroll bar in the middle.
    var stripBarSpace: CGFloat
    /// Sizes of the number and sign columns of a diff's rows, as Review lays them out for this font.
    var diffGutter: DiffGutter
    /// Height of the strip over the unchanged lines between a diff's hunks.
    var diffFoldHeight: CGFloat

    var contentWidth: CGFloat { max(0, width - paddingLeft - paddingRight) }

    /// X of the text column at `level`, from the left edge of the view.
    func textX(level: Int) -> CGFloat {
        paddingLeft + CGFloat(level) * gutterWidth
    }

    /// X of the text of `row` of `line`, from the left edge of the view: after the `>` in a prompt
    /// card, under the hanging indent on the rows after a line's first.
    func textX(of line: TranscriptLine, row: TranscriptRow, inCard: Bool) -> CGFloat {
        let hanging = row.isFirst ? 0 : CGFloat(line.hanging) * charWidth
        if inCard { return cardTextX + hanging }
        return textX(level: line.level) + hanging + codeInset(of: line)
    }

    /// Columns of the numbers and sign of a diff line, from the line's text column.
    func diffColumns(_ numbers: TranscriptDiffNumbers) -> DiffColumns {
        DiffColumns(
            gutter: diffGutter,
            mode: .changes,
            maxNumber: numbers.maxNumber,
            hasOldNumbers: numbers.hasOldNumbers
        )
    }

    /// Space between the text column of `line` and its text: a diff line's numbers and sign.
    func codeInset(of line: TranscriptLine) -> CGFloat {
        guard case .line(_, let numbers) = line.diff else { return 0 }
        return diffColumns(numbers).codeX
    }

    /// Height of a row of `line` that does not wrap.
    func rowHeight(of line: TranscriptLine) -> CGFloat {
        if case .fold = line.diff { diffFoldHeight } else { lineHeight }
    }

    /// Columns that fit in a row of text at `level`.
    func columns(level: Int) -> Int {
        Int((contentWidth - CGFloat(level) * gutterWidth) / charWidth)
    }

    /// Columns between a row's text and what stands at its right edge, the first of them for the `…` of a cut row.
    static let trailingGap = 3

    func columns(of line: TranscriptLine, inCard: Bool) -> Int {
        if inCard { return cardColumns }
        let trailing = line.trailing.map { TranscriptWrap.width($0.text) + Self.trailingGap } ?? 0
        return columns(level: line.level) - trailing
    }

    var cardTextX: CGFloat { paddingLeft + cardPadding.width + cardMarkerWidth }

    var cardColumns: Int {
        Int((contentWidth - 2 * cardPadding.width - cardMarkerWidth - cardTimeWidth) / charWidth)
    }

    func gap(_ gap: TranscriptGap) -> CGFloat {
        switch gap {
        case .none: 0
        case .item: itemGap
        case .prompt: promptGap
        }
    }
}

/// One visual row: a slice of a logical line that fits the width.
nonisolated struct TranscriptRow: Equatable {
    /// What a row shows of its line.
    enum Kind: Equatable {
        /// The slice of the line's text in ``TranscriptRow/range``.
        case text
        /// A rule of a table with columns of `widths`.
        case tableRule(TranscriptTableRule, widths: [Int])
        /// A row of a table: one slice of the line's text per column, empty below a cell's last row.
        case tableCells([Range<Int>], widths: [Int])
        /// The label of a fold by rows, `… +N lines` or `▾ N more lines`; it shows none of the text.
        case foldLabel(isOpen: Bool)
    }

    /// Index in ``TranscriptBlockContent/lines``.
    var line: Int
    /// UTF-16 offsets of the slice in the line's text; for table rows, from the first slice to the last.
    var range: Range<Int>
    /// Top of the row from the top of its block.
    var y: CGFloat
    /// The first row of its line; it carries the gutter glyph.
    var isFirst: Bool
    var kind: Kind = .text
    /// Set when the row is not one line of text high: the strip between a diff's hunks.
    var height: CGFloat?

    /// True when the row shows some of `range` of its line's text.
    func overlaps(_ other: Range<Int>) -> Bool {
        switch kind {
        case .text: range.overlaps(other)
        case .tableRule, .foldLabel: false
        case .tableCells(let cells, _): cells.contains { $0.overlaps(other) }
        }
    }
}

/// Rows of a block that are wider than the view and scroll sideways together: a table, a code block or a
/// diff, whose numbers and sign stay put.
nonisolated struct TranscriptStrip: Equatable {
    /// Index of the first line; keeps the scroll offset of the strip across layouts.
    var line: Int
    /// Indices in ``TranscriptBlockLayout/rows``.
    var rows: Range<Int>
    /// Left edge of the visible part, from the left edge of the view.
    var x: CGFloat
    var visibleWidth: CGFloat
    /// Width of the widest row.
    var contentWidth: CGFloat
    /// Top of the space under the rows that holds the scroll bar, from the top of the block.
    var barY: CGFloat
    /// The background of the rows, continued under the scroll bar.
    var fill: TranscriptFill?

    var maxOffset: CGFloat { max(0, contentWidth - visibleWidth) }
}

/// A block laid out for one width and fold state.
nonisolated struct TranscriptBlockLayout: Equatable {
    var rows: [TranscriptRow]
    var height: CGFloat
    /// The prompt card, from the top of the block; `nil` for other blocks.
    var card: ClosedRange<CGFloat>?
    /// Tables and code blocks wider than the view, in order.
    var strips: [TranscriptStrip] = []

    static let empty = TranscriptBlockLayout(rows: [], height: 0, card: nil)

    /// Lays out `content` for `geometry`.
    ///
    /// The first block of the transcript gets no gap above it. Below a prompt card the card's bottom
    /// margin merges with the gap above the block, as CSS margins collapse. A block that `joinsPrevious` goes on
    /// the list of the one above, without a gap.
    static func make(
        _ content: TranscriptBlockContent,
        expanded: Bool,
        isFirst: Bool,
        afterPrompt: Bool,
        joinsPrevious: Bool = false,
        geometry: TranscriptGeometry
    ) -> TranscriptBlockLayout {
        switch content.kind {
        case .prompt:
            var rows: [TranscriptRow] = []
            let top = isFirst ? 0 : geometry.promptGap
            var y = top + geometry.cardPadding.height
            let folded = foldsRows(content, expanded: expanded, geometry: geometry) ? content.rowFoldLines : nil
            for (index, line) in content.lines.enumerated() where line.visibility.isShown(expanded: expanded) {
                let isCut = !expanded && folded?.contains(index) == true
                let left = isCut ? TranscriptBlockBuilder.promptLines - rows.count : .max
                if left > 0 {
                    let columns = geometry.cardColumns
                    let ranges = TranscriptWrap.rows(
                        line.text,
                        first: columns,
                        rest: columns - line.hanging,
                        maxRows: left
                    )
                    for (number, range) in ranges.enumerated() {
                        rows.append(TranscriptRow(line: index, range: range, y: y, isFirst: number == 0))
                        y += geometry.lineHeight
                    }
                }
                if let folded, index == folded.upperBound - 1 {
                    let end = rows.last(where: { $0.line == index })?.range.upperBound ?? 0
                    var label = TranscriptRow(line: index, range: end..<end, y: y, isFirst: false)
                    label.kind = .foldLabel(isOpen: expanded)
                    rows.append(label)
                    y += geometry.lineHeight
                }
            }
            let bottom = y + geometry.cardPadding.height
            return TranscriptBlockLayout(rows: rows, height: bottom, card: top...bottom)
        case .plain:
            var builder = PlainBuilder(geometry: geometry, expanded: expanded, joinsPrevious: joinsPrevious)
            let fold = content.rowFold
            for (index, line) in content.lines.enumerated() where line.visibility.isShown(expanded: expanded) {
                if let fold, index == fold.line, foldsRows(content, expanded: expanded, geometry: geometry) {
                    builder.beginFold(keep: fold.keep, isOpen: expanded)
                }
                guard builder.add(line, index: index, isFirstInTranscript: isFirst, afterPrompt: afterPrompt) else {
                    break
                }
            }
            builder.closeStrip()
            return TranscriptBlockLayout(rows: builder.rows, height: builder.y, card: nil, strips: builder.strips)
        }
    }

    private static func foldsRows(_ content: TranscriptBlockContent, expanded: Bool, geometry: TranscriptGeometry)
        -> Bool
    {
        guard let fold = content.rowFold else { return false }
        // Folding one row would hide nothing: the label takes its place.
        let limit = fold.keep + 2
        return rowCount(content, expanded: expanded, geometry: geometry, limit: limit) == limit
    }

    /// Rows the lines of the fold by rows take, counted up to `limit`.
    private static func rowCount(
        _ content: TranscriptBlockContent,
        expanded: Bool,
        geometry: TranscriptGeometry,
        limit: Int = .max
    ) -> Int {
        guard let lines = content.rowFoldLines else { return 0 }
        let inCard = if case .prompt = content.kind { true } else { false }
        var count = 0
        for line in content.lines[lines] where line.visibility.isShown(expanded: expanded) {
            if line.wraps, line.table == nil {
                let columns = geometry.columns(of: line, inCard: inCard)
                let left = limit - count
                count +=
                    TranscriptWrap.rows(line.text, first: columns, rest: columns - line.hanging, maxRows: left).count
            } else {
                count += 1
            }
            if count >= limit { return limit }
        }
        return count
    }

    /// Rows the fold by rows of `content` hides while folded, which its label counts.
    ///
    /// Counting wraps every hidden line, so the view asks only for the labels it draws.
    static func foldedRows(_ content: TranscriptBlockContent, expanded: Bool, geometry: TranscriptGeometry) -> Int {
        guard let fold = content.rowFold else { return 0 }
        return rowCount(content, expanded: expanded, geometry: geometry) - fold.keep
    }

    /// Lays out the lines of a plain block one by one.
    private struct PlainBuilder {
        let geometry: TranscriptGeometry
        let expanded: Bool
        let joinsPrevious: Bool
        var rows: [TranscriptRow] = []
        var strips: [TranscriptStrip] = []
        var y: CGFloat = 0
        private var isFirstShown = true
        /// The code lines laid out so far that may scroll together.
        private var open: OpenCode?
        private var fold: RowFold?

        /// A fold by rows under way.
        private struct RowFold {
            /// Rows still shown before the label.
            var left: Int
            /// True when the rows after the label show too.
            var isOpen: Bool
            var isLabelled = false
        }

        private struct OpenCode {
            var line: Int
            var row: Int
            var level: Int
            /// Columns of the widest line.
            var columns: Int
            /// Space left of the text: a diff's numbers and sign, which stay put while the code scrolls.
            var inset: CGFloat
            var fill: TranscriptFill?
        }

        init(geometry: TranscriptGeometry, expanded: Bool, joinsPrevious: Bool) {
            self.geometry = geometry
            self.expanded = expanded
            self.joinsPrevious = joinsPrevious
        }

        /// Shows only `keep` more rows, then the fold label; the rows after it show when `isOpen`.
        mutating func beginFold(keep: Int, isOpen: Bool) {
            fold = RowFold(left: keep, isOpen: isOpen)
        }

        /// Takes the next row, at UTF-16 offset `offset` of line `index`, into the fold under way;
        /// places the label before the first row past the fold.
        ///
        /// - Returns: False when the fold is closed and the row is hidden.
        private mutating func admitRow(line index: Int, offset: Int) -> Bool {
            guard var fold else { return true }
            defer { self.fold = fold }
            if fold.left > 0 {
                fold.left -= 1
                return true
            }
            if !fold.isLabelled {
                fold.isLabelled = true
                closeStrip()
                var label = TranscriptRow(line: index, range: offset..<offset, y: y, isFirst: false)
                label.kind = .foldLabel(isOpen: fold.isOpen)
                rows.append(label)
                y += geometry.lineHeight
            }
            return fold.isOpen
        }

        /// Lays out `line`.
        ///
        /// - Returns: False once a closed fold hides the rest of the block.
        mutating func add(_ line: TranscriptLine, index: Int, isFirstInTranscript: Bool, afterPrompt: Bool) -> Bool {
            if let fold, fold.isLabelled, !fold.isOpen { return false }
            // A code block ends at a line that wraps, at a table and at the gap of the next block.
            if line.wraps || line.table != nil || line.gap != .none || open?.level != line.level {
                closeStrip()
            }
            if isFirstShown, afterPrompt {
                y += max(geometry.gap(line.gap), geometry.cardMarginBottom)
            } else if !isFirstShown || !(isFirstInTranscript || joinsPrevious) {
                y += geometry.gap(line.gap)
            }
            isFirstShown = false
            let columns = geometry.columns(of: line, inCard: false)
            if let table = line.table {
                addTable(table, of: line, index: index, columns: columns)
            } else if line.wraps {
                // A closed fold needs the rows it shows and one more, which turns into its label.
                let limit = line.cut.cuts(expanded: expanded) ? 1 : fold.map { $0.isOpen ? .max : $0.left + 1 } ?? .max
                let ranges = TranscriptWrap.rows(
                    line.text,
                    first: columns,
                    rest: columns - line.hanging,
                    maxRows: limit
                )
                for (number, range) in ranges.enumerated() {
                    guard admitRow(line: index, offset: range.lowerBound) else { return false }
                    rows.append(TranscriptRow(line: index, range: range, y: y, isFirst: number == 0))
                    y += geometry.lineHeight
                }
            } else {
                guard admitRow(line: index, offset: 0) else { return false }
                let inset = geometry.codeInset(of: line)
                let room = columns - Int((inset / geometry.charWidth).rounded(.up))
                // Every column takes at least one UTF-8 byte, so a short line needs no scan.
                let width = line.text.utf8.count <= room ? 0 : TranscriptWrap.width(line.text)
                // A diff's rows have their own fills, which the space under its scroll bar does not continue.
                var code =
                    open
                    ?? OpenCode(
                        line: index,
                        row: rows.count,
                        level: line.level,
                        columns: 0,
                        inset: 0,
                        fill: line.diff == nil ? line.fill : nil
                    )
                code.columns = max(code.columns, width)
                code.inset = max(code.inset, inset)
                open = code
                var row = TranscriptRow(line: index, range: 0..<line.text.utf16.count, y: y, isFirst: true)
                let height = geometry.rowHeight(of: line)
                if height != geometry.lineHeight { row.height = height }
                rows.append(row)
                y += height
            }
            return true
        }

        /// Ends the open code block; one wider than the view becomes a strip with a scroll bar under it.
        mutating func closeStrip() {
            guard let open else { return }
            self.open = nil
            addStrip(
                line: open.line,
                rows: open.row..<rows.count,
                level: open.level,
                columns: open.columns,
                inset: open.inset,
                fill: open.fill
            )
        }

        private mutating func addStrip(
            line: Int,
            rows range: Range<Int>,
            level: Int,
            columns: Int,
            inset: CGFloat = 0,
            fill: TranscriptFill?
        ) {
            let x = geometry.textX(level: level)
            let visibleWidth = geometry.paddingLeft + geometry.contentWidth - x
            let contentWidth = inset + CGFloat(columns) * geometry.charWidth
            guard contentWidth > visibleWidth else { return }
            strips.append(
                TranscriptStrip(
                    line: line,
                    rows: range,
                    x: x,
                    visibleWidth: visibleWidth,
                    contentWidth: contentWidth,
                    barY: y,
                    fill: fill
                )
            )
            y += geometry.stripBarSpace
        }

        /// Rules and rows of cells, with columns fitted to `columns` of text and cells wrapped by words.
        private mutating func addTable(_ table: TranscriptTable, of line: TranscriptLine, index: Int, columns: Int) {
            let widths = TranscriptTable.columnWidths(
                natural: table.natural,
                minimum: table.longestWord.map { max(1, min($0, TranscriptTable.wordLimit)) },
                available: columns - table.chrome
            )
            let first = rows.count
            func rule(_ kind: TranscriptTableRule) {
                var row = TranscriptRow(line: index, range: 0..<0, y: y, isFirst: rows.count == first)
                row.kind = .tableRule(kind, widths: widths)
                rows.append(row)
                y += geometry.lineHeight
            }
            rule(.top)
            for (number, cells) in table.cells.enumerated() {
                if number > 0 { rule(.middle) }
                let wrapped = zip(cells, widths).map { cell, width in
                    Self.wrap(String(line.text.slice(utf16: cell)), width: width).map {
                        ($0.lowerBound + cell.lowerBound)..<($0.upperBound + cell.lowerBound)
                    }
                }
                let height = wrapped.map(\.count).max() ?? 1
                for rowNumber in 0..<height {
                    let slices = zip(cells, wrapped).map { cell, slices in
                        rowNumber < slices.count ? slices[rowNumber] : cell.upperBound..<cell.upperBound
                    }
                    let hull = (slices.first?.lowerBound ?? 0)..<(slices.last?.upperBound ?? 0)
                    var row = TranscriptRow(line: index, range: hull, y: y, isFirst: false)
                    row.kind = .tableCells(slices, widths: widths)
                    rows.append(row)
                    y += geometry.lineHeight
                }
            }
            rule(.bottom)
            addStrip(
                line: index,
                rows: first..<rows.count,
                level: line.level,
                columns: widths.reduce(table.chrome, +),
                fill: nil
            )
        }

        /// Rows of a cell's text; a row that starts at a space starts after it, so the text stays
        /// aligned to the left border.
        private static func wrap(_ text: String, width: Int) -> [Range<Int>] {
            let rows = TranscriptWrap.rows(text, first: width, rest: width)
            guard rows.count > 1 else { return rows }
            let units = Array(text.utf16)
            return rows.enumerated().map { number, row in
                var start = row.lowerBound
                while number > 0, start < row.upperBound, units[start] == UInt16(UInt8(ascii: " ")) {
                    start += 1
                }
                return start..<row.upperBound
            }
        }
    }

    /// Index of the first row whose bottom is below `y`.
    func firstRow(below y: CGFloat, lineHeight: CGFloat) -> Int {
        var low = 0
        var high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if rows[mid].y + (rows[mid].height ?? lineHeight) <= y {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    /// Index of the row that shows UTF-16 offset `offset` of line `line`.
    func rowIndex(line: Int, offset: Int) -> Int? {
        var found: Int?
        for (index, row) in rows.enumerated() where row.line == line {
            switch row.kind {
            case .text:
                if row.range.lowerBound <= offset { found = index }
            case .tableRule, .foldLabel:
                continue
            case .tableCells(let cells, _):
                if cells.contains(where: { $0.contains(offset) }) { return index }
            }
        }
        return found
    }

    /// True when a row shows UTF-16 offset `offset` of line `line`; a folded block may show only
    /// the first rows of a line.
    func shows(line: Int, offset: Int) -> Bool {
        guard let index = rowIndex(line: line, offset: offset) else { return false }
        let row = rows[index]
        guard case .text = row.kind else { return true }
        return offset < row.range.upperBound
    }

    /// The strip that holds row `index`.
    func strip(holding index: Int) -> TranscriptStrip? {
        strips.first { $0.rows.contains(index) }
    }
}

/// Word wrapping by columns of a monospaced font.
nonisolated enum TranscriptWrap {
    /// UTF-16 ranges of the rows `text` wraps into.
    ///
    /// Breaks after a space when there is one in the row, inside a word otherwise. A row never
    /// stays empty, so a column count below one still makes progress. Stops after `maxRows` rows, so
    /// the start of a long line costs no more than its first rows.
    static func rows(_ text: String, first: Int, rest: Int, maxRows: Int = .max) -> [Range<Int>] {
        let first = max(1, first)
        let maxRows = max(1, maxRows)
        // Every column takes at least one UTF-8 byte, so a short string needs no scan.
        if text.utf8.count <= first {
            return [0..<text.utf16.count]
        }
        var ranges: [Range<Int>] = []
        var limit = first
        var rowStart = 0
        var column = 0
        var position = 0
        var breakAt: Int?
        var columnAtBreak = 0
        for scalar in text.unicodeScalars {
            let width = columns(of: scalar)
            if column + width > limit, column > 0 {
                if let soft = breakAt, soft > rowStart {
                    ranges.append(rowStart..<soft)
                    rowStart = soft
                    column -= columnAtBreak
                } else {
                    ranges.append(rowStart..<position)
                    rowStart = position
                    column = 0
                }
                if ranges.count == maxRows { return ranges }
                breakAt = nil
                limit = max(1, rest)
            }
            position += scalar.utf16.count
            column += width
            if scalar == " " {
                breakAt = position
                columnAtBreak = column
            }
        }
        ranges.append(rowStart..<position)
        return ranges
    }

    /// Columns `text` takes on one row.
    static func width(_ text: some StringProtocol) -> Int {
        text.unicodeScalars.reduce(0) { $0 + columns(of: $1) }
    }

    /// Cells a scalar takes in a terminal: two for wide East Asian characters and emoji, none for marks.
    static func columns(of scalar: Unicode.Scalar) -> Int {
        let value = scalar.value
        if value < 0x300 { return 1 }
        switch value {
        case 0x300...0x36F, 0x200B...0x200F, 0xFE00...0xFE0F:
            return 0
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F,
            0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }
}

nonisolated extension String {
    /// The part of the string between UTF-16 offsets `range`.
    func slice(utf16 range: Range<Int>) -> Substring {
        let start = utf16.index(startIndex, offsetBy: range.lowerBound)
        let end = utf16.index(start, offsetBy: range.count)
        return self[start..<end]
    }
}
