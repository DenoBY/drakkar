import DrakkarModel
import DrakkarState

/// Which change a row belongs to, for its colour on the change map and the Final margin.
package nonisolated enum DiffChange: Sendable, Hashable {
    /// New code with nothing removed in its place.
    case added
    /// New code that replaced removed code.
    case modified
    /// Code removed with nothing in its place.
    case removed
}

/// A marker in the Final margin.
package nonisolated enum FinalMarker: Sendable, Hashable {
    case added
    case modified
    /// Code was removed right above this line.
    case cutAbove
    /// Code was removed right below this line, the last one of the file.
    case cutBelow

    var change: DiffChange {
        switch self {
        case .added: .added
        case .modified: .modified
        case .cutAbove, .cutBelow: .removed
        }
    }
}

/// A code line as ``DiffView`` draws it.
package nonisolated struct DiffRowLine: Sendable, Hashable {
    package var kind: DiffLine.Kind
    package var text: String
    package var oldNumber: Int?
    package var newNumber: Int?
    /// UTF-16 ranges of changed words; empty in Final.
    package var changedRanges: [Range<Int>]
    /// Set in Final only.
    package var finalMarker: FinalMarker?
    /// Colour on the change map; `nil` for unchanged lines.
    package var change: DiffChange?
    /// True for the last line of the side that lost or lacks the final line break the other side has:
    /// "no newline at end of file" follows its text.
    package var endsWithoutLineBreak: Bool

    package init(
        kind: DiffLine.Kind,
        text: String,
        oldNumber: Int?,
        newNumber: Int?,
        changedRanges: [Range<Int>] = [],
        finalMarker: FinalMarker? = nil,
        change: DiffChange? = nil,
        endsWithoutLineBreak: Bool = false
    ) {
        self.kind = kind
        self.text = text
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.changedRanges = changedRanges
        self.finalMarker = finalMarker
        self.change = change
        self.endsWithoutLineBreak = endsWithoutLineBreak
    }

    /// The line's identity across modes: old number for removed lines, new number otherwise.
    package var id: DiffLineID {
        if kind == .removed, let oldNumber {
            return .old(oldNumber)
        }
        return .new(newNumber ?? 0)
    }
}

/// Where the lines a fold opens appear, seen from its strip.
package nonisolated enum DiffFoldSide: Sendable, Hashable {
    case above
    case below

    /// The strip's text for one step: the arrow shows the way the strip moves.
    package var stepLabel: String {
        let arrow = self == .above ? "↓" : "↑"
        return "\(arrow) \(DiffRowBuilder.expansionStep)"
    }
}

/// What a press on a fold opens.
package nonisolated enum DiffFoldOpening: Sendable, Hashable {
    case step(DiffFoldSide)
    case whole
}

/// Lines opened in one gap, from each of its ends.
package nonisolated struct DiffGapReveal: Sendable, Hashable {
    /// Lines open from the top of the gap, above the strip.
    package var above: Int
    /// Lines open from the bottom of the gap, below the strip.
    package var below: Int

    package init(above: Int = 0, below: Int = 0) {
        self.above = above
        self.below = below
    }
}

/// Unchanged lines folded away between hunks.
package nonisolated struct DiffFold: Sendable, Hashable {
    /// Index of the gap: 0 is before the first hunk, `hunks.count` after the last.
    package var gap: Int
    package var hiddenCount: Int
    /// False when the lines are not known (no full text) and the fold cannot open.
    package var canExpand: Bool
    /// Sides lines can open on: the gaps at the ends of the file have code on one side only.
    package var sides: [DiffFoldSide]
    /// False where Return does not open the fold (Merge…): the label leaves out `↵ expands`.
    package var opensWithReturn: Bool

    package init(
        gap: Int,
        hiddenCount: Int,
        canExpand: Bool,
        sides: [DiffFoldSide] = [.above, .below],
        opensWithReturn: Bool = true
    ) {
        self.gap = gap
        self.hiddenCount = hiddenCount
        self.canExpand = canExpand
        self.sides = sides
        self.opensWithReturn = opensWithReturn
    }

    /// Sides a step can open on; none when one step would open the whole fold anyway.
    package var steps: [DiffFoldSide] {
        canExpand && hiddenCount > DiffRowBuilder.expansionStep ? sides : []
    }

    /// Returns `side` when lines can open there, otherwise the side they can.
    package func side(preferring side: DiffFoldSide) -> DiffFoldSide {
        sides.contains(side) ? side : sides.first ?? side
    }

    /// The fold's text.
    package var label: String {
        let hidden = hiddenCount == 1 ? "1 unchanged line" : "\(hiddenCount) unchanged lines"
        return canExpand && steps.isEmpty && opensWithReturn ? "\(hidden) · ↵ expands" : hidden
    }
}

/// One row of a laid-out diff.
package nonisolated enum DiffRow: Sendable, Hashable {
    case line(DiffRowLine)
    /// `@@ -a,b +c,d @@ header` at the start of a hunk.
    case hunkHeader(String)
    case fold(DiffFold)

    /// The code line of a `.line` row, `nil` for headers and folds.
    package var line: DiffRowLine? {
        if case .line(let line) = self { line } else { nil }
    }
}

/// Builds the rows of a ``DiffDocument`` for a mode and the folds the user opened.
package nonisolated enum DiffRowBuilder {
    /// Lines one Enter or click on a fold reveals.
    package static let expansionStep = UnchangedFold.step

    /// Returns the rows to draw.
    ///
    /// - Parameters:
    ///   - document: The diff and the full new text.
    ///   - mode: Whole file, Changes or Final.
    ///   - revealed: Lines revealed per gap index.
    /// - Returns: Rows from the top of the file down.
    package static func rows(for document: DiffDocument, mode: DiffMode, revealed: [Int: DiffGapReveal] = [:])
        -> [DiffRow]
    {
        let gaps = DiffGaps(document: document)
        var rows: [DiffRow] = []
        let hunks = document.diff.hunks
        let isFinal = mode == .final
        // Whole file and Final read as the file itself, so known gaps are always open.
        let openAll = mode != .changes && document.newFileLines != nil
        for gapIndex in 0...hunks.count {
            let reveal = openAll ? DiffGapReveal(above: .max) : revealed[gapIndex] ?? DiffGapReveal()
            let sides: [DiffFoldSide] =
                gapIndex == hunks.count ? [.above] : gapIndex == 0 ? [.below] : [.above, .below]
            rows.append(contentsOf: gapRows(gapIndex, gaps: gaps, reveal: reveal, sides: sides))
            guard gapIndex < hunks.count else { break }
            let hunk = hunks[gapIndex]
            rows.append(contentsOf: lines(of: hunk, final: isFinal))
        }
        if let bare = document.diff.lineWithoutFinalBreak {
            rows = rows.map { row in
                guard var line = row.line, line.kind != .context, line.id == bare else { return row }
                line.endsWithoutLineBreak = true
                return .line(line)
            }
        }
        return isFinal ? resolveCutMarkers(rows) : rows
    }

    /// Indices of rows where a block of changes starts, for `[` and `]`.
    package static func blockStarts(_ rows: [DiffRow]) -> [Int] {
        var starts: [Int] = []
        var previousChanged = false
        for (index, row) in rows.enumerated() {
            let changed = row.line?.change != nil
            if changed, !previousChanged {
                starts.append(index)
            }
            previousChanged = changed
        }
        return starts
    }

    private static func gapRows(
        _ index: Int,
        gaps: DiffGaps,
        reveal: DiffGapReveal,
        sides: [DiffFoldSide]
    ) -> [DiffRow] {
        let gap = gaps.gap(index)
        let above = gap.isKnown ? min(gap.length, reveal.above) : 0
        let below = gap.isKnown ? min(gap.length - above, reveal.below) : 0
        var rows = (0..<above).map { DiffRow.line(gaps.contextLine(gap, offset: $0)) }
        let hidden = gap.length - above - below
        if hidden > 0 {
            rows.append(.fold(DiffFold(gap: index, hiddenCount: hidden, canExpand: gap.isKnown, sides: sides)))
        }
        rows += (gap.length - below..<gap.length).map { DiffRow.line(gaps.contextLine(gap, offset: $0)) }
        return rows
    }

    private static func lines(of hunk: Hunk, final: Bool) -> [DiffRow] {
        var rows: [DiffRow] = []
        var index = 0
        let lines = hunk.lines
        while index < lines.count {
            guard lines[index].kind != .context else {
                rows.append(.line(rowLine(lines[index], change: nil)))
                index += 1
                continue
            }
            let removedStart = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let addedStart = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            let removed = lines[removedStart..<addedStart]
            let added = lines[addedStart..<index]
            let change: DiffChange =
                if added.isEmpty { .removed } else if removed.isEmpty { .added } else { .modified }
            if final {
                let marker: FinalMarker = change == .modified ? .modified : .added
                rows.append(
                    contentsOf: added.map { line in
                        var row = rowLine(line, change: change)
                        row.changedRanges = []
                        row.finalMarker = marker
                        return .line(row)
                    }
                )
                if added.isEmpty {
                    rows.append(.line(cutMarker()))
                }
            } else {
                rows.append(contentsOf: (removed + added).map { .line(rowLine($0, change: change)) })
            }
        }
        return rows
    }

    private static func rowLine(_ line: DiffLine, change: DiffChange?) -> DiffRowLine {
        DiffRowLine(
            kind: line.kind,
            text: line.text,
            oldNumber: line.oldNumber,
            newNumber: line.newNumber,
            changedRanges: line.changedRanges,
            change: change
        )
    }

    /// A placeholder for removed code in Final, resolved by `resolveCutMarkers`.
    private static func cutMarker() -> DiffRowLine {
        DiffRowLine(kind: .removed, text: "", oldNumber: nil, newNumber: nil, changedRanges: [], change: .removed)
    }

    private static func isCutMarker(_ row: DiffRow) -> Bool {
        guard let line = row.line else { return false }
        return line.kind == .removed && line.oldNumber == nil
    }

    /// Moves each removal placeholder onto the line after it, or below the line before it
    /// when no line follows.
    ///
    /// A new or changed line keeps its own marker: the removal is part of that change.
    private static func resolveCutMarkers(_ rows: [DiffRow]) -> [DiffRow] {
        var result: [DiffRow] = []
        result.reserveCapacity(rows.count)
        var pendingCut = false
        for row in rows {
            if isCutMarker(row) {
                pendingCut = true
                continue
            }
            if pendingCut {
                pendingCut = false
                if case .line(let line) = row {
                    result.append(.line(marked(line, .cutAbove)))
                    continue
                }
                markLast(&result, .cutBelow)
            }
            result.append(row)
        }
        if pendingCut {
            markLast(&result, .cutBelow)
        }
        return result
    }

    private static func marked(_ line: DiffRowLine, _ marker: FinalMarker) -> DiffRowLine {
        var line = line
        line.finalMarker = line.finalMarker ?? marker
        line.change = line.finalMarker?.change
        return line
    }

    private static func markLast(_ rows: inout [DiffRow], _ marker: FinalMarker) {
        if case .line(let line) = rows.last {
            rows[rows.count - 1] = .line(marked(line, marker))
        }
    }
}

/// Unchanged stretches of the new file before, between and after the hunks.
nonisolated struct DiffGaps {
    struct Gap {
        /// First line of the gap in the new file.
        var newStart: Int
        /// Old line number minus new line number inside the gap.
        var oldOffset: Int
        /// Number of lines.
        var length: Int
        /// True when the lines can be read from the full text.
        var isKnown: Bool
    }

    private let hunks: [Hunk]
    private let newLines: [String]?

    init(document: DiffDocument) {
        hunks = document.diff.hunks
        newLines = document.newFileLines
    }

    /// Returns gap `index`: 0 before the first hunk, `hunks.count` after the last.
    func gap(_ index: Int) -> Gap {
        let start = index == 0 ? (new: 1, old: 1) : Self.firstAfter(hunks[index - 1])
        let isKnown = newLines != nil
        guard index < hunks.count else {
            let length = max(0, (newLines?.count ?? 0) - start.new + 1)
            return Gap(newStart: start.new, oldOffset: start.old - start.new, length: length, isKnown: isKnown)
        }
        let end = Self.firstInside(hunks[index])
        let length = max(0, end.new - start.new)
        return Gap(newStart: start.new, oldOffset: start.old - start.new, length: length, isKnown: isKnown)
    }

    func contextLine(_ gap: Gap, offset: Int) -> DiffRowLine {
        let number = gap.newStart + offset
        let text = newLines.flatMap { number - 1 < $0.count ? $0[number - 1] : nil } ?? ""
        return DiffRowLine(
            kind: .context,
            text: text,
            oldNumber: number + gap.oldOffset,
            newNumber: number,
            changedRanges: [],
            change: nil
        )
    }

    /// First old and new line inside a hunk; for an empty side, the line after the position git names.
    private static func firstInside(_ hunk: Hunk) -> (new: Int, old: Int) {
        (
            new: hunk.newCount > 0 ? hunk.newStart : hunk.newStart + 1,
            old: hunk.oldCount > 0 ? hunk.oldStart : hunk.oldStart + 1
        )
    }

    private static func firstAfter(_ hunk: Hunk) -> (new: Int, old: Int) {
        let inside = firstInside(hunk)
        return (new: inside.new + hunk.newCount, old: inside.old + hunk.oldCount)
    }
}
