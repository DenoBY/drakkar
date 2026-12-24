/// Line-level matching of two texts (Myers' O(ND) algorithm, in linear space).
package enum LineDiff {
    /// Edit distance above which two stretches of text count as one big change: the search
    /// takes time in proportion to it times the length.
    static let maximumDistance = 4000

    /// Pairs of equal lines, increasing in both texts: the longest common subsequence.
    ///
    /// - Parameters:
    ///   - a: The old lines.
    ///   - b: The new lines.
    ///   - shouldStop: Asked before each step of the search; true gives up with no pairs, as for a
    ///     diff the next keystroke made stale.
    /// - Returns: `(a, b)` index pairs; every other line is removed (in `a`) or added (in `b`).
    package static func matches<Element: Hashable>(
        _ a: [Element],
        _ b: [Element],
        shouldStop: () -> Bool = { false }
    ) -> [(a: Int, b: Int)] {
        var search = Search(a: a, b: b)
        search.collect(0..<a.count, 0..<b.count, shouldStop: shouldStop)
        return search.stopped ? [] : search.pairs
    }

    /// The lines that come and go; in texts of more than `searchedLines`, all between their equal ends.
    package static func changes<Element: Hashable>(
        from old: [Element],
        to new: [Element],
        searchedLines: Int = .max
    ) -> (added: [Element], removed: [Element]) {
        guard max(old.count, new.count) <= searchedLines else {
            let start = zip(old, new).prefix { $0 == $1 }.count
            let end = zip(old.dropFirst(start).reversed(), new.dropFirst(start).reversed()).prefix { $0 == $1 }.count
            return (Array(new[start..<new.count - end]), Array(old[start..<old.count - end]))
        }
        let kept = matches(old, new)
        let keptOld = Set(kept.map(\.a))
        let keptNew = Set(kept.map(\.b))
        return (
            added: new.indices.filter { !keptNew.contains($0) }.map { new[$0] },
            removed: old.indices.filter { !keptOld.contains($0) }.map { old[$0] }
        )
    }

    private struct Search<Element: Hashable> {
        let a: [Element]
        let b: [Element]
        var pairs: [(a: Int, b: Int)] = []
        var stopped = false

        /// Appends the equal lines of `a[aRange]` and `b[bRange]` in order: the common ends, and
        /// the two halves on each side of the middle of the shortest edit path, found again the same way.
        mutating func collect(_ aRange: Range<Int>, _ bRange: Range<Int>, shouldStop: () -> Bool) {
            var aStart = aRange.lowerBound
            var bStart = bRange.lowerBound
            while aStart < aRange.upperBound, bStart < bRange.upperBound, a[aStart] == b[bStart] {
                pairs.append((a: aStart, b: bStart))
                aStart += 1
                bStart += 1
            }
            var suffix = 0
            while aStart < aRange.upperBound - suffix, bStart < bRange.upperBound - suffix,
                a[aRange.upperBound - 1 - suffix] == b[bRange.upperBound - 1 - suffix]
            {
                suffix += 1
            }
            let aEnd = aRange.upperBound - suffix
            let bEnd = bRange.upperBound - suffix
            if aStart < aEnd, bStart < bEnd {
                switch middle(aStart..<aEnd, bStart..<bEnd, shouldStop: shouldStop) {
                case .stopped:
                    stopped = true
                    return
                case .tooFar:
                    // Nothing in common, or further apart than maximumDistance: the stretch counts as
                    // one big change.
                    break
                case .at(let x, let y):
                    collect(aStart..<x, bStart..<y, shouldStop: shouldStop)
                    guard !stopped else { return }
                    collect(x..<aEnd, y..<bEnd, shouldStop: shouldStop)
                    guard !stopped else { return }
                }
            }
            for line in 0..<suffix {
                pairs.append((a: aEnd + line, b: bEnd + line))
            }
        }

        /// Searches for the shortest edit path from both ends at once, keeping one row of furthest
        /// points per direction, until the two meet (Myers' middle snake, as in diff-match-patch's
        /// bisect).
        ///
        /// Both ranges are non-empty and differ in their first and in their last elements.
        func middle(_ aRange: Range<Int>, _ bRange: Range<Int>, shouldStop: () -> Bool) -> Middle {
            let n = aRange.count
            let m = bRange.count
            let a0 = aRange.lowerBound
            let b0 = bRange.lowerBound
            // The paths meet within (n + m + 1) / 2 steps; the rows hold only the steps searched.
            let steps = min((n + m + 1) / 2, maximumDistance / 2 + 1)
            var forward = Frontier(maximum: steps)
            var backward = Frontier(maximum: steps)
            let delta = n - m
            // With an odd difference in length the paths meet on a forward step, else on a backward one.
            let meetsForward = delta % 2 != 0
            for d in 0..<steps {
                if shouldStop() { return .stopped }
                for k in forward.diagonals(at: d) {
                    guard let point = forward.advance(k, step: d, n: n, m: m, same: { a[a0 + $0] == b[b0 + $1] }),
                        meetsForward, let back = backward.x(onDiagonal: delta - k), point.x >= n - back
                    else { continue }
                    return .at(a0 + point.x, b0 + point.y)
                }
                for k in backward.diagonals(at: d) {
                    let same = { (x: Int, y: Int) in a[a0 + n - x - 1] == b[b0 + m - y - 1] }
                    guard let point = backward.advance(k, step: d, n: n, m: m, same: same), !meetsForward,
                        let x = forward.x(onDiagonal: delta - k), x >= n - point.x
                    else { continue }
                    return .at(a0 + x, b0 + x - (delta - k))
                }
            }
            return .tooFar
        }
    }

    private enum Middle {
        /// A point on a shortest edit path that splits it in two shorter ones.
        case at(Int, Int)
        case tooFar
        case stopped
    }

    /// The furthest point one direction of the search reached on each diagonal `k = x - y`.
    private struct Frontier {
        private var row: [Int]
        private let offset: Int
        /// Diagonals at each end that ran off the grid, skipped from then on.
        private var skippedLow = 0
        private var skippedHigh = 0

        init(maximum: Int) {
            offset = maximum
            row = [Int](repeating: -1, count: 2 * maximum + 2)
            row[offset + 1] = 0
        }

        func diagonals(at d: Int) -> StrideThrough<Int> {
            stride(from: -d + skippedLow, through: d - skippedHigh, by: 2)
        }

        func x(onDiagonal k: Int) -> Int? {
            let index = offset + k
            guard index >= 0, index < row.count, row[index] != -1 else { return nil }
            return row[index]
        }

        /// Takes diagonal `k` one edit further at step `d` and along the equal elements after it;
        /// `nil` when it ran off the grid.
        mutating func advance(_ k: Int, step d: Int, n: Int, m: Int, same: (Int, Int) -> Bool) -> (x: Int, y: Int)? {
            var x =
                k == -d || (k != d && row[offset + k - 1] < row[offset + k + 1])
                ? row[offset + k + 1] : row[offset + k - 1] + 1
            var y = x - k
            while x < n, y < m, same(x, y) {
                x += 1
                y += 1
            }
            row[offset + k] = x
            if x > n {
                skippedHigh += 2
                return nil
            }
            if y > m {
                skippedLow += 2
                return nil
            }
            return (x, y)
        }
    }
}
