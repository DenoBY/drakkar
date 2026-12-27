import DrakkarModel
import Foundation

/// The transcript as blocks with fold state, laid out for one width; no drawing.
///
/// A block keeps its lines and layout between changes, so folding one block or appending to a live
/// session re-lays out only the blocks that changed; the offsets of the rest are a prefix sum.
/// Steps are blocks of their own after the line that folds them; folded away, they take no height.
final class TranscriptDocument {
    struct Block {
        var entry: TranscriptEntry
        /// The index of the block that folds this one with the other steps under it.
        var steps: Int?
        var content: TranscriptBlockContent
        var isExpanded = false
        var layout: TranscriptBlockLayout = .empty

        var isPrompt: Bool {
            if case .prompt = content.kind { true } else { false }
        }
    }

    /// A search hit: a range of a line's text.
    nonisolated struct Match: Equatable, Sendable {
        var block: Int
        var line: Int
        /// UTF-16 offsets in the line's text.
        var range: Range<Int>
    }

    private(set) var blocks: [Block] = []
    /// Top of every block from the top of the content (padding excluded).
    private(set) var tops: [CGFloat] = []
    private(set) var contentHeight: CGFloat = 0
    /// Indices of prompt blocks, in order.
    private(set) var prompts: [Int] = []
    private(set) var matches: [Match] = []
    private(set) var query = ""
    /// The text the reader selected, by position in the lines, so it outlives a new layout.
    var selection: TranscriptSelection?
    /// Sideways scroll of the strips wider than the view; a strip keeps it across layouts.
    private var stripOffsets: [StripKey: CGFloat] = [:]

    private struct StripKey: Hashable {
        var block: Int
        /// The first line of the strip.
        var line: Int
    }
    /// Counts changes of the lines, so matches found in older lines are not shown.
    private(set) var linesGeneration = 0
    private var searchableCache: [SearchLine]?
    /// Rows hidden by the fold of each block, counted when its label is first drawn.
    private var foldedRowsCache: [Int: Int] = [:]

    /// A line search looks at, with where it is.
    nonisolated struct SearchLine: Sendable {
        var block: Int
        var line: Int
        var text: String
    }

    var builder: TranscriptBlockBuilder {
        didSet { rebuildAll() }
    }

    var geometry: TranscriptGeometry? {
        didSet {
            if geometry != oldValue { relayout(from: 0) }
        }
    }

    init(builder: TranscriptBlockBuilder) {
        self.builder = builder
    }

    // MARK: - Items

    /// Replaces the items, keeping blocks and fold states up to the first item that changed.
    ///
    /// - Returns: The index of the first block that changed, `nil` when nothing did.
    @discardableResult
    func update(_ items: [TranscriptItem]) -> Int? {
        var first = 0
        let entries = TranscriptEntry.entries(of: items)
        while first < blocks.count, first < entries.count, blocks[first].entry == entries[first] {
            first += 1
        }
        guard first < blocks.count || first < entries.count else { return nil }
        // A live item that grew (a call got its result) keeps the fold the reader chose.
        let folds = blocks[first...].map(\.isExpanded)
        blocks.removeSubrange(first...)
        stripOffsets = stripOffsets.filter { $0.key.block < first }
        foldedRowsCache = foldedRowsCache.filter { $0.key < first }
        var steps = blocks.last.flatMap(\.steps)
        if case .steps = blocks.last?.entry { steps = first - 1 }
        for index in first..<entries.count {
            var block = Block(entry: entries[index], content: builder.content(of: entries[index]))
            switch entries[index] {
            case .steps: steps = index
            case .step: block.steps = steps
            case .item, .turnEnd: steps = nil
            }
            block.isExpanded = index - first < folds.count ? folds[index - first] : false
            blocks.append(block)
        }
        prompts = blocks.indices.filter { blocks[$0].isPrompt }
        clampSelection()
        relayout(from: first)
        // Matches in the blocks before the change stay valid until the search runs again.
        linesChanged(keepingMatchesBefore: first)
        return first
    }

    private func rebuildAll() {
        stripOffsets = [:]
        for index in blocks.indices {
            blocks[index].content = builder.content(of: blocks[index].entry)
        }
        clampSelection()
        relayout(from: 0)
        linesChanged(keepingMatchesBefore: 0)
    }

    private func linesChanged(keepingMatchesBefore block: Int) {
        linesGeneration += 1
        searchableCache = nil
        matches.removeAll { $0.block >= block }
    }

    // MARK: - Folding

    /// True when every foldable block is unfolded.
    var isAllExpanded: Bool {
        let foldable = blocks.filter(\.content.isFoldable)
        return !foldable.isEmpty && foldable.allSatisfy(\.isExpanded)
    }

    func setExpanded(_ expanded: Bool, block index: Int) {
        guard blocks.indices.contains(index), blocks[index].content.isFoldable,
            blocks[index].isExpanded != expanded
        else { return }
        blocks[index].isExpanded = expanded
        let steps = steps(under: index)
        // Opening a line over one step to find one more line would be a click for nothing.
        if steps.count == 1, blocks[steps.lowerBound].content.isFoldable {
            blocks[steps.lowerBound].isExpanded = expanded
        }
        for index in index..<steps.upperBound { layoutBlock(index) }
        updateTops(from: index)
    }

    private func steps(under index: Int) -> Range<Int> {
        let start = index + 1
        return start..<(blocks[start...].firstIndex { $0.steps != index } ?? blocks.count)
    }

    private func isShown(_ index: Int) -> Bool {
        blocks[index].steps.map { blocks[$0].isExpanded } ?? true
    }

    func setAllExpanded(_ expanded: Bool) {
        var first: Int?
        for index in blocks.indices where blocks[index].content.isFoldable && blocks[index].isExpanded != expanded {
            blocks[index].isExpanded = expanded
            first = first ?? index
        }
        if let first { relayout(from: first) }
    }

    // MARK: - Layout

    private func relayout(from first: Int) {
        for index in first..<blocks.count {
            layoutBlock(index)
        }
        updateTops(from: first)
    }

    private func layoutBlock(_ index: Int) {
        foldedRowsCache[index] = nil
        guard let geometry, isShown(index) else {
            blocks[index].layout = .empty
            return
        }
        let block = blocks[index]
        blocks[index].layout = TranscriptBlockLayout.make(
            block.content,
            expanded: block.isExpanded,
            isFirst: index == 0,
            afterPrompt: index > 0 && blocks[index - 1].isPrompt,
            joinsPrevious: index > 0 && block.entry.isWork && blocks[index - 1].entry.isWork,
            geometry: geometry
        )
    }

    /// Rows the fold of block `index` hides at the current width, which its label counts.
    ///
    /// Counting wraps the whole folded output, so it waits until a label is drawn.
    func foldedRows(of index: Int) -> Int {
        if let cached = foldedRowsCache[index] { return cached }
        guard let geometry else { return 0 }
        let block = blocks[index]
        let count = TranscriptBlockLayout.foldedRows(block.content, expanded: block.isExpanded, geometry: geometry)
        foldedRowsCache[index] = count
        return count
    }

    private func updateTops(from first: Int) {
        tops.removeSubrange(min(first, tops.count)...)
        var y = first > 0 ? tops[first - 1] + blocks[first - 1].layout.height : 0
        for index in first..<blocks.count {
            tops.append(y)
            y += blocks[index].layout.height
        }
        contentHeight = y
    }

    /// The block at `y` from the top of the content; the last one below the end.
    func block(at y: CGFloat) -> Int? {
        guard !blocks.isEmpty else { return nil }
        var low = 0
        var high = blocks.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if tops[mid] <= y {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    // MARK: - Prompts

    /// The prompt at or before `block`, as an index into ``prompts``.
    func prompt(containing block: Int) -> Int? {
        var low = 0
        var high = prompts.count
        while low < high {
            let mid = (low + high) / 2
            if prompts[mid] <= block {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low > 0 ? low - 1 : nil
    }

    // MARK: - Search

    /// Finds every case-insensitive occurrence of `query` in prompts, answers and tool output,
    /// folded parts included, now.
    ///
    /// ``TranscriptView`` finds off the main actor instead: ``searchLines``, ``find(_:in:)``,
    /// ``setMatches(_:for:generation:)``.
    func search(_ query: String) {
        setMatches(Self.matches(of: query, in: searchLines), for: query, generation: linesGeneration)
    }

    /// The lines search looks at; fold labels are controls, not content.
    var searchLines: [SearchLine] {
        if let searchableCache { return searchableCache }
        var lines: [SearchLine] = []
        for (blockIndex, block) in blocks.enumerated() {
            for (lineIndex, line) in block.content.lines.enumerated() where line.isSearchable {
                lines.append(SearchLine(block: blockIndex, line: lineIndex, text: line.text))
            }
        }
        searchableCache = lines
        return lines
    }

    /// Finds `query` in `lines` off the main actor; a long session holds tens of thousands of lines.
    ///
    /// - Returns: The matches; partial when the task is cancelled, as a newer query does.
    @concurrent
    nonisolated static func find(_ query: String, in lines: [SearchLine]) async -> [Match] {
        matches(of: query, in: lines)
    }

    /// Shows the matches of `query` found in the lines of `generation`; matches found in older
    /// lines are dropped.
    func setMatches(_ found: [Match], for query: String, generation: Int) {
        guard generation == linesGeneration else { return }
        self.query = query
        matches = query.isEmpty ? [] : found
    }

    private nonisolated static func matches(of query: String, in lines: [SearchLine]) -> [Match] {
        guard !query.isEmpty else { return [] }
        var matches: [Match] = []
        for (index, line) in lines.enumerated() {
            if index % 1024 == 0, Task.isCancelled { break }
            let text = line.text as NSString
            var searchRange = NSRange(location: 0, length: text.length)
            while searchRange.length > 0 {
                let found = text.range(of: query, options: .caseInsensitive, range: searchRange)
                guard found.location != NSNotFound, found.length > 0 else { break }
                matches.append(Match(block: line.block, line: line.line, range: found.location..<NSMaxRange(found)))
                searchRange = NSRange(location: NSMaxRange(found), length: text.length - NSMaxRange(found))
            }
        }
        return matches
    }

    /// Matches of the search in each prompt; matches before the first prompt are not counted.
    var matchesPerPrompt: [Int] {
        var counts = Array(repeating: 0, count: prompts.count)
        for match in matches {
            if let prompt = prompt(containing: match.block) {
                counts[prompt] += 1
            }
        }
        return counts
    }

    /// Unfolds what hides `match`: the line over its step, then its block.
    ///
    /// - Returns: The index of the first block that changed, `nil` when the match was in sight.
    @discardableResult
    func reveal(_ match: Match) -> Int? {
        let steps = isShown(match.block) ? nil : blocks[match.block].steps
        if let steps { setExpanded(true, block: steps) }
        let block = blocks[match.block]
        let line = block.content.lines[match.line]
        let isFoldedAway =
            !block.isExpanded && geometry != nil
            && !block.layout.shows(line: match.line, offset: match.range.lowerBound)
        if !line.visibility.isShown(expanded: block.isExpanded) || isFoldedAway {
            setExpanded(!block.isExpanded, block: match.block)
            return steps ?? match.block
        }
        return steps
    }

    /// Top of the row that shows the start of `match`, from the top of the content.
    func y(of match: Match) -> CGFloat? {
        let layout = blocks[match.block].layout
        let row = layout.rowIndex(line: match.line, offset: match.range.lowerBound)
        return row.map { tops[match.block] + layout.rows[$0].y }
    }

    /// The strip that shows `match` and where the match is in it, from the strip's left edge
    /// scrolled to the start; `nil` when the match is not in a strip.
    func span(of match: Match) -> (strip: TranscriptStrip, span: ClosedRange<CGFloat>)? {
        guard let geometry else { return nil }
        let block = blocks[match.block]
        guard let index = block.layout.rowIndex(line: match.line, offset: match.range.lowerBound),
            let strip = block.layout.strip(holding: index)
        else { return nil }
        let line = block.content.lines[match.line]
        let text = line.text
        let shown: Range<Int>
        var column = 0
        switch block.layout.rows[index].kind {
        case .text, .tableRule, .foldLabel:
            shown = 0..<text.utf16.count
        case .tableCells(let cells, let widths):
            guard let cell = cells.firstIndex(where: { $0.contains(match.range.lowerBound) }) else { return nil }
            shown = cells[cell]
            column = TranscriptTable.cellColumns(widths: widths)[cell]
        }
        let start = column + TranscriptWrap.width(text.slice(utf16: shown.lowerBound..<match.range.lowerBound))
        let end = start + TranscriptWrap.width(text.slice(utf16: match.range.clamped(to: shown)))
        let inset = geometry.codeInset(of: line)
        return (strip, inset + CGFloat(start) * geometry.charWidth...inset + CGFloat(end) * geometry.charWidth)
    }

    /// The sideways scroll that brings `match` into view in its strip, right of a diff's numbers and sign,
    /// which stay put; `nil` when the match is not in a strip or is in view already.
    func offset(revealing match: Match) -> (strip: TranscriptStrip, offset: CGFloat)? {
        guard let geometry, let (strip, span) = span(of: match) else { return nil }
        let pinned = geometry.codeInset(of: blocks[match.block].content.lines[match.line])
        let offset = offset(of: strip, block: match.block)
        guard span.lowerBound < offset + pinned || span.upperBound > offset + strip.visibleWidth else { return nil }
        // A third into the code shown leaves the text before the match in view, as scrolling down does.
        return (strip, span.lowerBound - pinned - (strip.visibleWidth - pinned) / 3)
    }

    // MARK: - Sideways scrolling

    /// How far strip `strip` of block `block` is scrolled sideways.
    func offset(of strip: TranscriptStrip, block: Int) -> CGFloat {
        min(stripOffsets[StripKey(block: block, line: strip.line)] ?? 0, strip.maxOffset)
    }

    /// Scrolls strip `strip` of block `block` sideways to `offset`, kept within the strip.
    func setOffset(_ offset: CGFloat, of strip: TranscriptStrip, block: Int) {
        stripOffsets[StripKey(block: block, line: strip.line)] = min(max(0, offset), strip.maxOffset)
    }

    /// Scrolls every strip sideways to `offset`, each kept within itself.
    func setAllOffsets(_ offset: CGFloat) {
        for (index, block) in blocks.enumerated() {
            for strip in block.layout.strips {
                setOffset(offset, of: strip, block: index)
            }
        }
    }
}
