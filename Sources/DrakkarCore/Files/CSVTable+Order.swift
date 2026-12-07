import Foundation

/// The column a table is sorted by and which way.
package struct CSVSort: Sendable, Hashable {
    /// Which way the rows go.
    package enum Direction: Sendable, Hashable {
        case ascending
        case descending
    }

    package var column: Int
    package var direction: Direction

    package init(column: Int, direction: Direction) {
        self.column = column
        self.direction = direction
    }

    /// The sort after a click on the header of `column`: ascending, then descending, then the file's order.
    ///
    /// - Parameters:
    ///   - sort: The sort now; `nil` for the file's order.
    ///   - column: The column clicked.
    /// - Returns: The next sort; `nil` for the file's order.
    package static func next(after sort: CSVSort?, column: Int) -> CSVSort? {
        guard let sort, sort.column == column else { return CSVSort(column: column, direction: .ascending) }
        return sort.direction == .ascending ? CSVSort(column: column, direction: .descending) : nil
    }
}

extension CSVTable {
    /// Puts `rows` in the order of `sort`.
    ///
    /// A numeric column compares numbers, and a worksheet's column of numbers, dates and booleans the numbers under
    /// them; any other compares text without case or accents, the numbers inside it as numbers, so `item2` comes
    /// before `item10`. Empty cells go last either way, Excel's errors too, and equal cells keep the file's order.
    ///
    /// - Parameters:
    ///   - rows: Rows of the table, as the filter leaves them.
    ///   - sort: The column and the direction.
    /// - Returns: The same rows, sorted.
    package func sorted(_ rows: [Int], by sort: CSVSort) -> [Int] {
        guard sort.column < columnCount else { return rows }
        let ascending = sort.direction == .ascending
        if keyedColumns[sort.column] {
            var keys = [Double?](repeating: nil, count: rowCount)
            for row in rows { keys[row] = sortKey(row, sort.column) }
            let compare: (Double, Double) -> Int = { $0 < $1 ? -1 : $0 > $1 ? 1 : 0 }
            return rows.sorted { Self.precedes(($0, keys[$0]), ($1, keys[$1]), ascending: ascending, by: compare) }
        }
        var keys = [[UInt8]?](repeating: nil, count: rowCount)
        for row in rows {
            let value = cell(row, sort.column)
            if !value.isEmpty { keys[row] = Self.textKey(value) }
        }
        return rows.sorted {
            Self.precedes(($0, keys[$0]), ($1, keys[$1]), ascending: ascending, by: Self.naturalOrder)
        }
    }

    /// True when the row `first` goes before `second`: empty keys last, equal ones in file order.
    private static func precedes<Key>(
        _ first: (row: Int, key: Key?),
        _ second: (row: Int, key: Key?),
        ascending: Bool,
        by compare: (Key, Key) -> Int
    ) -> Bool {
        guard let firstKey = first.key, let secondKey = second.key else {
            if first.key == nil, second.key == nil { return first.row < second.row }
            return second.key == nil
        }
        let order = compare(firstKey, secondKey)
        guard order != 0 else { return first.row < second.row }
        return ascending ? order < 0 : order > 0
    }

    /// The bytes text compares by: without case and accents.
    package static func textKey(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        // Most cells are ASCII, which folds by lowering its letters; folding through Foundation is far slower.
        guard bytes.allSatisfy({ $0 < 0x80 }) else {
            return Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
        }
        return bytes.map(lowered)
    }

    /// An ASCII letter in lower case; any other byte as it is.
    static func lowered(_ byte: UInt8) -> UInt8 {
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte + 32 : byte
    }

    /// Compares two text keys with the runs of digits in them as numbers.
    ///
    /// - Returns: Below zero when `first` comes first, above zero when `second` does, zero when they are equal.
    package static func naturalOrder(_ first: [UInt8], _ second: [UInt8]) -> Int {
        var left = 0
        var right = 0
        while left < first.count, right < second.count {
            if isDigit(first[left]), isDigit(second[right]) {
                let leftRun = digitRun(first, from: left)
                let rightRun = digitRun(second, from: right)
                let order = compareNumbers(
                    first[leftRun.significant..<leftRun.end],
                    second[rightRun.significant..<rightRun.end]
                )
                if order != 0 { return order }
                left = leftRun.end
                right = rightRun.end
                continue
            }
            if first[left] != second[right] { return first[left] < second[right] ? -1 : 1 }
            left += 1
            right += 1
        }
        return (first.count - left) - (second.count - right)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    /// Where the digits from `start` end, and where they begin past their leading zeros.
    private static func digitRun(_ bytes: [UInt8], from start: Int) -> (significant: Int, end: Int) {
        var end = start
        while end < bytes.count, isDigit(bytes[end]) { end += 1 }
        var significant = start
        while significant < end - 1, bytes[significant] == UInt8(ascii: "0") { significant += 1 }
        return (significant, end)
    }

    /// Compares two runs of digits without leading zeros: the longer is larger, then digit by digit.
    private static func compareNumbers(_ first: ArraySlice<UInt8>, _ second: ArraySlice<UInt8>) -> Int {
        if first.count != second.count { return first.count - second.count }
        for (left, right) in zip(first, second) where left != right { return left < right ? -1 : 1 }
        return 0
    }
}

/// The rows of a table that hold a text, found without case.
package struct CSVSearch: Sendable {
    /// Every row's cells in lower case, a zero byte after each cell, one row after another.
    private let bytes: [UInt8]
    /// Where each row begins in ``bytes``, and one more for the end.
    private let starts: [Int]

    /// Makes the search over every cell of `table`.
    package init(_ table: CSVTable) {
        var bytes: [UInt8] = []
        var starts = [0]
        starts.reserveCapacity(table.rowCount + 1)
        func add(_ cell: String) {
            let utf8 = cell.utf8
            if utf8.allSatisfy({ $0 < 0x80 }) {
                bytes.append(contentsOf: utf8.map(CSVTable.lowered))
            } else {
                bytes.append(contentsOf: cell.lowercased().utf8)
            }
            bytes.append(0)
        }
        for row in 0..<table.rowCount {
            // A worksheet's row is read whole, not cell by cell: each cell would look up its row again.
            if table.isSheet {
                table.texts(ofRow: row).forEach(add)
            } else {
                for column in 0..<table.fieldCount(ofRow: row) { add(table.cell(row, column)) }
            }
            starts.append(bytes.count)
        }
        self.bytes = bytes
        self.starts = starts
    }

    /// The query a filter text searches for: trimmed and in lower case; `nil` when nothing is left.
    package static func query(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed.lowercased()
    }

    /// Finds the rows with a cell that holds `query`.
    ///
    /// - Parameter query: Text in lower case, as ``query(_:)`` makes it.
    /// - Returns: The rows in file order.
    package func rows(matching query: String) -> [Int] {
        let needle = Array(query.utf8)
        guard !needle.isEmpty else { return Array(0..<(starts.count - 1)) }
        var rows: [Int] = []
        bytes.withUnsafeBufferPointer { haystack in
            needle.withUnsafeBufferPointer { pattern in
                guard let base = haystack.baseAddress, let patternBase = pattern.baseAddress else { return }
                var offset = 0
                while offset < haystack.count {
                    guard let found = memmem(base + offset, haystack.count - offset, patternBase, pattern.count)
                    else { return }
                    let position = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                    let row = rowContaining(position)
                    rows.append(row)
                    offset = starts[row + 1]
                }
            }
        }
        return rows
    }

    /// The row whose bytes hold `position`, found by halving.
    private func rowContaining(_ position: Int) -> Int {
        var low = 0
        var high = starts.count - 2
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= position { low = mid } else { high = mid - 1 }
        }
        return low
    }
}
