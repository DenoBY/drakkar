import DrakkarCore
import DrakkarModel
import DrakkarState

/// What the line cursor stands on, kept across modes, folds and files.
enum DiffCursorPlace: Equatable {
    case line(DiffLineID)
    /// A fold, by its gap, and the first new-file line it hides.
    case fold(gap: Int, line: Int)
}

/// The rows of a diff on screen and the way to each: by line, by cursor place, by change.
struct DiffRowTable {
    /// The rows, top to bottom.
    let rows: [DiffRow]
    /// How the line cursor sees each row.
    let stops: [DiffStop]
    let blockStarts: [Int]
    /// The columns of the longest line, the note after it included.
    let longestLine: Int
    /// The largest line number.
    let maxNumber: Int
    private let indexByID: [DiffLineID: Int]
    /// For each row, the new-file line whose scope the sticky header shows; for a removed row and a
    /// fold, the line after the cut or the first hidden line.
    private let anchors: [(number: Int, text: String)?]
    /// For each removed line of the document, by old number, the new-file line it was cut before.
    private let cutAnchors: [Int: Int]

    /// Reads `rows`; `lineBreakNoteColumns` is the room of the note after a line without a line break: it scrolls
    /// with the code, so it counts towards the longest line.
    init(_ rows: [DiffRow] = [], cutAnchors: [Int: Int] = [:], lineBreakNoteColumns: Int = 0) {
        self.rows = rows
        self.cutAnchors = cutAnchors
        stops = rows.map { row in
            switch row {
            case .line: .line
            case .fold: .fold
            case .hunkHeader: .pass
            }
        }
        blockStarts = DiffRowBuilder.blockStarts(rows)
        var indexByID: [DiffLineID: Int] = [:]
        var anchors: [(number: Int, text: String)?] = []
        anchors.reserveCapacity(rows.count)
        var longestLine = 0
        var maxNumber = 1
        var lastNew = 0
        for (index, row) in rows.enumerated() {
            switch row {
            case .line(let line):
                indexByID[line.id] = index
                maxNumber = max(maxNumber, line.oldNumber ?? 0, line.newNumber ?? 0)
                let note = line.endsWithoutLineBreak ? lineBreakNoteColumns : 0
                longestLine = max(longestLine, DiffColumns.columns(of: line.text) + note)
                if let number = line.newNumber {
                    lastNew = number
                    anchors.append((number, line.text))
                } else {
                    anchors.append((line.oldNumber.flatMap { cutAnchors[$0] } ?? lastNew + 1, line.text))
                }
            case .fold, .hunkHeader:
                anchors.append(lastNew > 0 ? (lastNew + 1, "") : nil)
            }
        }
        self.indexByID = indexByID
        self.anchors = anchors
        self.longestLine = longestLine
        self.maxNumber = maxNumber
    }

    /// The row of `id`; `nil` when the line is not among the rows, for example folded away.
    func index(of id: DiffLineID) -> Int? { indexByID[id] }

    /// The new-file line row `index` belongs to, for the scope the sticky header names.
    func anchor(at index: Int) -> (number: Int, text: String)? { anchors[index] }

    /// The new-file line row `index` stands for: its own number, the line after a cut, the first line of a fold.
    func newLine(at index: Int) -> Int {
        rows[index].line?.newNumber ?? anchors[index]?.number ?? 1
    }

    /// The row of `id`, or where it would be: in Final a removed line is the line it was cut before;
    /// a folded line is the fold.
    func nearestIndex(of id: DiffLineID) -> Int? {
        if let index = indexByID[id] { return index }
        let number =
            switch id {
            case .new(let value): value
            case .old(let value): cutAnchors[value] ?? value
            }
        if let index = indexByID[.new(number)] { return index }
        return stops.indices.first { stops[$0] != .pass && newLine(at: $0) >= number }
            ?? DiffNavigation.stop(from: stops.count - 1, in: stops, forward: false)
    }

    func index(of place: DiffCursorPlace) -> Int? {
        switch place {
        case .line(let id):
            return nearestIndex(of: id)
        case .fold(let gap, let line):
            let fold = rows.firstIndex { row in
                if case .fold(let fold) = row { return fold.gap == gap }
                return false
            }
            return fold ?? nearestIndex(of: .new(line))
        }
    }

    /// What the cursor on row `index` stands on; `nil` on a hunk header and outside the rows.
    func place(at index: Int) -> DiffCursorPlace? {
        guard rows.indices.contains(index) else { return nil }
        switch rows[index] {
        case .line(let line): return .line(line.id)
        case .fold(let fold): return .fold(gap: fold.gap, line: anchors[index]?.number ?? 1)
        case .hunkHeader: return nil
        }
    }

    /// The first change, where the cursor starts in a file; the first row it can stand on when nothing changed.
    var firstChange: DiffCursorPlace? {
        let index = blockStarts.first ?? DiffNavigation.stop(from: 0, in: stops, forward: true)
        return index.flatMap(place(at:))
    }

    /// The rows of the changed block row `index` is in, `nil` over unchanged code, a fold or a header.
    func block(around index: Int) -> ClosedRange<Int>? {
        guard rows[index].line?.change != nil else { return nil }
        var lower = index
        while lower > 0, rows[lower - 1].line?.change != nil { lower -= 1 }
        var upper = index
        while upper + 1 < rows.count, rows[upper + 1].line?.change != nil { upper += 1 }
        return lower...upper
    }
}
