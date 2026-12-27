import Foundation

/// A place in the transcript's text: a UTF-16 offset in a line of a block.
///
/// Positions order as the text reads, so a selection stays on the same text through a new width or
/// a fold.
nonisolated struct TranscriptPosition: Comparable, Hashable {
    var block: Int
    var line: Int
    var offset: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.block, lhs.line, lhs.offset) < (rhs.block, rhs.line, rhs.offset)
    }
}

/// Text the reader selected, from where the drag started to where it is now.
nonisolated struct TranscriptSelection: Equatable {
    var anchor: TranscriptPosition
    var head: TranscriptPosition

    var lower: TranscriptPosition { min(anchor, head) }
    var upper: TranscriptPosition { max(anchor, head) }

    /// True when `position` is in the selection or at one of its ends.
    func contains(_ position: TranscriptPosition) -> Bool {
        lower <= position && position <= upper
    }

    /// The UTF-16 range selected in line `line` of block `block`, whose text is `length` units long;
    /// `nil` when the selection misses the line.
    func range(block: Int, line: Int, length: Int) -> Range<Int>? {
        let lower = lower
        let upper = upper
        guard (lower.block, lower.line) <= (block, line), (block, line) <= (upper.block, upper.line) else {
            return nil
        }
        let start = (lower.block, lower.line) == (block, line) ? min(lower.offset, length) : 0
        let end = (upper.block, upper.line) == (block, line) ? min(upper.offset, length) : length
        return start..<max(start, end)
    }

    /// True when line `line` of block `block` lies between the lines the selection starts and ends on.
    func spans(block: Int, line: Int) -> Bool {
        (lower.block, lower.line) < (block, line) && (block, line) < (upper.block, upper.line)
    }
}

/// Selecting text by position and turning the selection into the text a copy puts out.
extension TranscriptDocument {
    // MARK: - Positions

    /// The position under `point` of the view, padding included: the nearest place between two
    /// characters of the row there; above the text the start, below it the end.
    func position(at point: CGPoint) -> TranscriptPosition? {
        guard let geometry, !blocks.isEmpty else { return nil }
        let y = point.y - geometry.paddingTop
        guard y >= 0 else { return start(of: 0) }
        guard let index = block(at: y) else { return nil }
        let layout = blocks[index].layout
        let rowIndex = layout.firstRow(below: y - tops[index], lineHeight: geometry.lineHeight)
        guard rowIndex < layout.rows.count else { return end(of: index) }
        let row = layout.rows[rowIndex]
        // In the gap above a row: the start of the row.
        guard row.y <= y - tops[index] else { return start(ofRow: rowIndex, in: index) }
        return position(in: rowIndex, of: index, x: point.x, geometry: geometry)
    }

    private func position(in rowIndex: Int, of index: Int, x: CGFloat, geometry: TranscriptGeometry)
        -> TranscriptPosition
    {
        let layout = blocks[index].layout
        let row = layout.rows[rowIndex]
        let line = blocks[index].content.lines[row.line]
        var textX = geometry.textX(of: line, row: row, inCard: layout.card != nil)
        var x = x
        if let strip = layout.strip(holding: rowIndex) {
            // Code scrolled under a diff's numbers is out of reach: a press on them is the first code shown.
            if geometry.codeInset(of: line) > 0 {
                x = max(x, textX)
            }
            textX -= offset(of: strip, block: index)
        }
        let column = (x - textX) / geometry.charWidth
        let offset: Int
        switch row.kind {
        case .text:
            offset = TranscriptWrap.offset(ofColumn: Int(column.rounded()), in: line.text, range: row.range)
        case .tableCells(let cells, let widths):
            let starts = TranscriptTable.cellColumns(widths: widths)
            // A border and the space after it belong to the cell on their right.
            let cell = starts.lastIndex { CGFloat($0 - 2) <= column } ?? 0
            let inCell = Int((column - CGFloat(starts[cell])).rounded())
            offset = TranscriptWrap.offset(ofColumn: inCell, in: line.text, range: cells[cell])
        case .tableRule, .foldLabel:
            return start(ofRow: rowIndex, in: index)
        }
        return TranscriptPosition(block: index, line: row.line, offset: offset)
    }

    /// Where row `rowIndex` of block `index` starts: a rule of a table at the next row of cells, a
    /// fold label where the text it hides begins.
    private func start(ofRow rowIndex: Int, in index: Int) -> TranscriptPosition {
        let layout = blocks[index].layout
        let row = layout.rows[rowIndex]
        let line = blocks[index].content.lines[row.line]
        switch row.kind {
        case .text:
            return TranscriptPosition(
                block: index,
                line: row.line,
                offset: row.range.lowerBound
            )
        case .tableRule:
            let next = layout.rows[(rowIndex + 1)...].first { next in
                if case .tableCells = next.kind { next.line == row.line } else { false }
            }
            return TranscriptPosition(
                block: index,
                line: row.line,
                offset: next?.range.lowerBound ?? line.text.utf16.count
            )
        case .tableCells, .foldLabel:
            return TranscriptPosition(block: index, line: row.line, offset: row.range.lowerBound)
        }
    }

    private func start(of index: Int) -> TranscriptPosition {
        TranscriptPosition(block: index, line: 0, offset: 0)
    }

    /// The end of the last row block `index` shows.
    private func end(of index: Int) -> TranscriptPosition {
        guard let row = blocks[index].layout.rows.last else { return start(of: index) }
        let length = blocks[index].content.lines[row.line].text.utf16.count
        switch row.kind {
        case .text: return TranscriptPosition(block: index, line: row.line, offset: row.range.upperBound)
        case .tableRule, .tableCells: return TranscriptPosition(block: index, line: row.line, offset: length)
        case .foldLabel: return TranscriptPosition(block: index, line: row.line, offset: row.range.lowerBound)
        }
    }

    /// The word at `position`, as a double-click picks it; the character there when it is no word.
    func word(at position: TranscriptPosition) -> ClosedRange<TranscriptPosition> {
        let line = blocks[position.block].content.lines[position.line]
        let units = Array(line.text.utf16)
        let range = TextWord.range(in: units, at: position.offset) ?? character(in: units, at: position.offset)
        return at(position, range.lowerBound)...at(position, range.upperBound)
    }

    /// The line at `position`, as a triple-click picks it: the text after its marker, or one row of a table.
    func line(at position: TranscriptPosition) -> ClosedRange<TranscriptPosition> {
        let line = blocks[position.block].content.lines[position.line]
        if let table = line.table,
            let cells = table.cells.first(where: { position.offset <= ($0.last?.upperBound ?? 0) }),
            let first = cells.first, let last = cells.last
        {
            return at(position, first.lowerBound)...at(position, last.upperBound)
        }
        let length = line.text.utf16.count
        return at(position, 0)...at(position, length)
    }

    private func character(in units: [UInt16], at offset: Int) -> Range<Int> {
        guard offset < units.count else { return offset..<offset }
        let isPair = UTF16.isLeadSurrogate(units[offset]) && offset + 1 < units.count
        return offset..<(offset + (isPair ? 2 : 1))
    }

    private func at(_ position: TranscriptPosition, _ offset: Int) -> TranscriptPosition {
        TranscriptPosition(block: position.block, line: position.line, offset: offset)
    }

    // MARK: - Selection

    /// A selection of every line of the transcript; `nil` when there is no text.
    var wholeSelection: TranscriptSelection? {
        guard let last = blocks.lastIndex(where: { !$0.content.lines.isEmpty }) else { return nil }
        let lines = blocks[last].content.lines
        let end = TranscriptPosition(
            block: last,
            line: lines.count - 1,
            offset: lines[lines.count - 1].text.utf16.count
        )
        return TranscriptSelection(anchor: start(of: 0), head: end)
    }

    /// The part of line `line` of block `block` the selection holds and a copy takes, after the line's
    /// marker; `nil` for a fold label or a line the selection misses.
    func selectedRange(block: Int, line: Int) -> Range<Int>? {
        guard let selection else { return nil }
        let text = blocks[block].content.lines[line]
        guard text.isSearchable,
            let range = selection.range(block: block, line: line, length: text.text.utf16.count)
        else { return nil }
        return range
    }

    /// Keeps the selection on lines that still exist after the blocks changed; drops it with no blocks left.
    func clampSelection() {
        guard let selection else { return }
        guard let anchor = clamped(selection.anchor), let head = clamped(selection.head), anchor != head else {
            self.selection = nil
            return
        }
        self.selection = TranscriptSelection(anchor: anchor, head: head)
    }

    private func clamped(_ position: TranscriptPosition) -> TranscriptPosition? {
        guard !blocks.isEmpty else { return nil }
        guard position.block < blocks.count else {
            let last = blocks.count - 1
            let lines = blocks[last].content.lines
            guard let line = lines.last else { return start(of: last) }
            return TranscriptPosition(block: last, line: lines.count - 1, offset: line.text.utf16.count)
        }
        let lines = blocks[position.block].content.lines
        guard !lines.isEmpty else { return start(of: position.block) }
        let line = min(position.line, lines.count - 1)
        let length = lines[line].text.utf16.count
        let offset = line < position.line ? length : min(position.offset, length)
        return TranscriptPosition(block: position.block, line: line, offset: offset)
    }

    /// Top and bottom of the rows from `lower` to `upper` in the view, padding included.
    func verticalSpan(from lower: TranscriptPosition, to upper: TranscriptPosition) -> ClosedRange<CGFloat>? {
        guard let geometry, blocks.indices.contains(lower.block), blocks.indices.contains(upper.block) else {
            return nil
        }
        let top = rowTop(of: lower) ?? tops[lower.block]
        let bottom =
            (rowTop(of: upper) ?? tops[upper.block] + blocks[upper.block].layout.height) + geometry.lineHeight
        return (geometry.paddingTop + top)...(geometry.paddingTop + max(top, bottom))
    }

    private func rowTop(of position: TranscriptPosition) -> CGFloat? {
        let layout = blocks[position.block].layout
        return layout.rowIndex(line: position.line, offset: position.offset).map {
            tops[position.block] + layout.rows[$0].y
        }
    }

    // MARK: - Copying

    /// The selected text as the reader sees it: rows a fold hides, fold labels, gutters, a diff's
    /// numbers and signs left out; wrapped rows joined back into their line, a table's rows one per
    /// line with cells between tabs; a blank line between blocks and between paragraphs, none between rows of work.
    var selectedText: String {
        guard let selection, selection.anchor != selection.head, geometry != nil else { return "" }
        var whole = ""
        var last: Int?
        for index in selection.lower.block...min(selection.upper.block, blocks.count - 1) {
            let lines = selectedLines(of: index, selection: selection)
            guard !lines.isEmpty else { continue }
            if let last {
                whole += blocks[last].entry.isWork && blocks[index].entry.isWork ? "\n" : "\n\n"
            }
            last = index
            for (number, line) in lines.enumerated() {
                if number > 0 { whole += line.startsParagraph ? "\n\n" : "\n" }
                whole += line.text
            }
        }
        return whole
    }

    /// The selected part of a line that a copy takes.
    private struct CopiedLine {
        var line: Int
        var text: String
        var startsParagraph: Bool
    }

    /// The selected parts of the lines block `index` shows, in order; a line the selection only
    /// touches at an end with nothing selected is left out.
    private func selectedLines(of index: Int, selection: TranscriptSelection) -> [CopiedLine] {
        let lines = blocks[index].content.lines
        var copied: [CopiedLine] = []
        for row in blocks[index].layout.rows {
            guard let range = selectedRange(block: index, line: row.line) else { continue }
            let line = lines[row.line]
            let part: String
            switch row.kind {
            case .text:
                part = String(line.text.slice(utf16: row.range.clamped(to: range)))
            case .tableRule, .tableCells:
                guard copied.last?.line != row.line, let table = line.table else { continue }
                part = Self.tableText(table, of: line.text, range: range)
            case .foldLabel:
                continue
            }
            if copied.last?.line == row.line {
                copied[copied.count - 1].text += part
            } else {
                copied.append(CopiedLine(line: row.line, text: part, startsParagraph: line.gap != .none))
            }
        }
        return copied.filter { !$0.text.isEmpty || selection.spans(block: index, line: $0.line) }
    }

    /// The rows of `table` that `range` of its line's `text` reaches, one per line, the cells of a row
    /// between tabs.
    static func tableText(_ table: TranscriptTable, of text: String, range: Range<Int>) -> String {
        var rows: [String] = []
        for cells in table.cells {
            let parts = cells.map { $0.clamped(to: range) }
            guard let first = parts.firstIndex(where: { !$0.isEmpty }),
                let last = parts.lastIndex(where: { !$0.isEmpty })
            else { continue }
            rows.append(parts[first...last].map { String(text.slice(utf16: $0)) }.joined(separator: "\t"))
        }
        return rows.joined(separator: "\n")
    }
}

nonisolated extension TranscriptWrap {
    /// UTF-16 offset in `text` of the place `column` columns into its slice `range`: the nearest
    /// boundary between characters, a wide character's when the column falls in its middle.
    static func offset(ofColumn column: Int, in text: String, range: Range<Int>) -> Int {
        var offset = range.lowerBound
        var used = 0
        for scalar in text.slice(utf16: range).unicodeScalars {
            let width = columns(of: scalar)
            // Marks stay with the character before them.
            if used >= column, width > 0 { break }
            if used + width > column, 2 * (column - used) < width { break }
            offset += scalar.utf16.count
            used += width
        }
        return offset
    }
}
