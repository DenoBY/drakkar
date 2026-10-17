import Foundation

/// Line-level matching of two texts (Myers' O(ND) algorithm).
package nonisolated enum LineDiff {
    /// Edit distance above which the middle of two texts counts as one big change: the trace
    /// of Myers' search grows with its square.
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
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
            a[a.count - 1 - suffix] == b[b.count - 1 - suffix]
        {
            suffix += 1
        }
        var result = (0..<prefix).map { (a: $0, b: $0) }
        let middleA = Array(a[prefix..<(a.count - suffix)])
        let middleB = Array(b[prefix..<(b.count - suffix)])
        if !middleA.isEmpty, !middleB.isEmpty {
            guard let middle = myers(middleA, middleB, shouldStop: shouldStop) else { return [] }
            result += middle.map { (a: $0.a + prefix, b: $0.b + prefix) }
        }
        result += (0..<suffix).map { (a: a.count - suffix + $0, b: b.count - suffix + $0) }
        return result
    }

    /// The equal lines of `a` and `b`; `nil` when `shouldStop` gave up.
    private static func myers<Element: Hashable>(
        _ a: [Element],
        _ b: [Element],
        shouldStop: () -> Bool
    ) -> [(a: Int, b: Int)]? {
        let n = a.count
        let m = b.count
        let maximum = min(n + m, maximumDistance)
        let offset = maximum + 1
        var v = [Int](repeating: 0, count: 2 * maximum + 3)
        // Step d keeps only the diagonals -d-1...d+1 it is walked back through, not all of v.
        var trace: [[Int]] = []
        var found = false
        for d in 0...maximum {
            if shouldStop() { return nil }
            trace.append(Array(v[(offset - d - 1)...(offset + d + 1)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x: Int
                if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                    x = v[offset + k + 1]
                } else {
                    x = v[offset + k - 1] + 1
                }
                var y = x - k
                while x < n, y < m, a[x] == b[y] {
                    x += 1
                    y += 1
                }
                v[offset + k] = x
                if x >= n, y >= m {
                    found = true
                    break
                }
            }
            if found { break }
        }
        guard found else { return [] }
        return backtrack(trace, n: n, m: m)
    }

    /// Walks Myers' trace back from the end and collects the diagonal moves: the equal lines.
    ///
    /// Step d of the trace holds diagonal k at index `k + d + 1`.
    private static func backtrack(_ trace: [[Int]], n: Int, m: Int) -> [(a: Int, b: Int)] {
        var pairs: [(a: Int, b: Int)] = []
        var x = n
        var y = m
        for d in stride(from: trace.count - 1, through: 0, by: -1) {
            let v = trace[d]
            let origin = d + 1
            let k = x - y
            let previousK: Int
            if k == -d || (k != d && v[origin + k - 1] < v[origin + k + 1]) {
                previousK = k + 1
            } else {
                previousK = k - 1
            }
            let previousX = d == 0 ? 0 : v[origin + previousK]
            let previousY = previousX - previousK
            while x > previousX, y > previousY {
                x -= 1
                y -= 1
                pairs.append((a: x, b: y))
            }
            if d > 0 {
                x = previousX
                y = previousY
            }
        }
        return pairs.reversed()
    }
}
