/// A row of a diff as its line cursor sees it.
package nonisolated enum DiffStop: Sendable, Hashable {
    /// A code line.
    case line
    /// Folded lines: the cursor stops here, Return opens them.
    case fold
    /// A row the cursor passes over, such as a hunk header.
    case pass
}

/// A key that moves the line cursor of a diff.
package nonisolated enum DiffCursorKey: Sendable, Hashable {
    case up
    case down
    /// Home, ⌘↑.
    case first
    /// End, ⌘↓.
    case last
}

/// Moves of the line cursor in the Review diff, as in familiar's review (`modules/vcs/view.py`).
///
/// Rows are indices into the rows on screen; the caller maps them back to its lines.
package nonisolated enum DiffNavigation {
    /// Rows kept above a change or a note the cursor jumps to.
    package static let jumpMargin = 3

    /// Returns the row `key` puts the cursor on, or `nil` when it stays.
    ///
    /// Without a cursor ↑ and End land on the last stop and ↓ and Home on the first.
    package static func step(_ key: DiffCursorKey, from cursor: Int?, in stops: [DiffStop]) -> Int? {
        guard let cursor, stops.indices.contains(cursor) else {
            let fromEnd = key == .up || key == .last
            return stop(from: fromEnd ? stops.count - 1 : 0, in: stops, forward: !fromEnd)
        }
        let target: Int? =
            switch key {
            case .up: stop(from: cursor - 1, in: stops, forward: false)
            case .down: stop(from: cursor + 1, in: stops, forward: true)
            case .first: stop(from: 0, in: stops, forward: true)
            case .last: stop(from: stops.count - 1, in: stops, forward: false)
            }
        return target == cursor ? nil : target
    }

    /// Returns the first row the cursor can stand on at `index` or past it in the direction.
    package static func stop(from index: Int, in stops: [DiffStop], forward: Bool) -> Int? {
        var index = index
        while stops.indices.contains(index) {
            if stops[index] != .pass { return index }
            index += forward ? 1 : -1
        }
        return nil
    }

    /// Returns the start of the next change below `cursor` (`]`), or of the change above it (`[`).
    ///
    /// - Parameters:
    ///   - cursor: The cursor row.
    ///   - starts: Rows where blocks of changes start, top to bottom.
    ///   - forward: True for `]`.
    /// - Returns: The row, `nil` past the last change or before the first.
    package static func change(from cursor: Int, starts: [Int], forward: Bool) -> Int? {
        forward ? starts.first { $0 > cursor } : starts.last { $0 < cursor }
    }

    /// Returns the next note below `cursor` (`}`) or above it (`{`), going round the file.
    ///
    /// - Parameters:
    ///   - cursor: The cursor row, `nil` for none: `}` then takes the first note and `{` the last.
    ///   - notes: Rows with a note, in any order.
    ///   - forward: True for `}`.
    /// - Returns: The row, `nil` without notes or when the only note is under the cursor.
    package static func note(from cursor: Int?, notes: [Int], forward: Bool) -> Int? {
        let sorted = notes.sorted()
        guard let first = sorted.first, let last = sorted.last else { return nil }
        guard let cursor else { return forward ? first : last }
        let target = forward ? (sorted.first { $0 > cursor } ?? first) : (sorted.last { $0 < cursor } ?? last)
        return target == cursor ? nil : target
    }

    /// Returns the code lines between two rows, both ends included, top to bottom.
    ///
    /// This is what a drag or Shift selects; folds and headers in between are left out.
    package static func picked(from anchor: Int, to head: Int, in stops: [DiffStop]) -> [Int] {
        let range = min(anchor, head)...max(anchor, head)
        return range.filter { stops.indices.contains($0) && stops[$0] == .line }
    }
}
