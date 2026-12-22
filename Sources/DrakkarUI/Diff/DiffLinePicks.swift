import DrakkarCore
import DrakkarModel
import DrakkarState

/// Rows picked with Shift, a drag or ⌘A: from where the pick started to where it is now.
struct DiffSelection: Equatable {
    var anchor: DiffLineID
    var head: DiffLineID
}

/// Text picked inside one row: a drag within the row or a double-clicked word.
struct DiffTextPick: Equatable {
    var line: DiffLineID
    /// UTF-16 offsets in the line.
    var range: Range<Int>
}

/// The line cursor of a diff, and the rows or the text in a row picked with it.
struct DiffLinePicks {
    private(set) var cursor: DiffCursorPlace?
    private(set) var selection: DiffSelection?
    private(set) var text: DiffTextPick?
    /// Where the cursor was in files shown before, by path and revision, so it comes back to its place.
    private var cursorByFile: [String: DiffCursorPlace] = [:]

    /// Whether rows or text are picked, not the cursor's line alone.
    var isPicking: Bool { selection != nil || text != nil }

    /// Keeps the cursor of the file `left`, and brings back the one of the file `shown`.
    mutating func switchFile(from left: String?, to shown: String?) {
        guard left != shown else { return }
        if let left { cursorByFile[left] = cursor }
        cursor = shown.flatMap { cursorByFile[$0] }
        clear()
    }

    /// Puts the cursor on `place` while it is nowhere; what is picked stays.
    mutating func startCursor(at place: DiffCursorPlace?) {
        if cursor == nil { cursor = place }
    }

    /// Drops the selection and the picked text; the cursor stays.
    mutating func clear() {
        selection = nil
        text = nil
    }

    /// Puts the cursor on `place`; `extend` grows the selection from where it started instead of
    /// dropping it.
    mutating func moveCursor(to place: DiffCursorPlace, extend: Bool = false) {
        if !extend {
            selection = nil
        } else if case .line(let id) = place {
            let start: DiffLineID? = if case .line(let current) = cursor { current } else { nil }
            selection = DiffSelection(anchor: selection?.anchor ?? start ?? id, head: id)
        }
        text = nil
        cursor = place
    }

    /// Picks the rows from `anchor` to `head`; the cursor goes to `head` unless `keepsCursor`.
    mutating func select(from anchor: DiffLineID, to head: DiffLineID, keepsCursor: Bool = false) {
        selection = DiffSelection(anchor: anchor, head: head)
        text = nil
        if !keepsCursor { cursor = .line(head) }
    }

    mutating func pickText(_ range: Range<Int>, of line: DiffLineID) {
        text = range.isEmpty ? nil : DiffTextPick(line: line, range: range)
    }

    func cursorRow(in table: DiffRowTable) -> Int? { cursor.flatMap(table.index(of:)) }

    /// The rows between the ends of the selection.
    func selectedRows(in table: DiffRowTable) -> ClosedRange<Int>? {
        guard let selection, let anchor = table.nearestIndex(of: selection.anchor),
            let head = table.nearestIndex(of: selection.head)
        else { return nil }
        return min(anchor, head)...max(anchor, head)
    }

    /// The rows an action on the pick takes: the selected ones, else the row of the picked text or the cursor.
    func pickedRows(in table: DiffRowTable) -> [Int] {
        if let range = selectedRows(in: table) {
            return DiffNavigation.picked(from: range.lowerBound, to: range.upperBound, in: table.stops)
        }
        return (text.flatMap { table.index(of: $0.line) } ?? cursorRow(in: table)).map { [$0] } ?? []
    }
}
