import Foundation

/// Line-level matching of two texts (Myers' O(ND) algorithm).
package nonisolated enum LineDiff {
    /// Edit distance above which the middle of two texts counts as one big change: the trace
    /// of Myers' search grows with its square.
    static let maximumDistance = 4000

    /// Pairs of equal lines, increasing in both texts: the longest common subsequence.
    ///
    /// - Returns: `(a, b)` index pairs; every other line is removed (in `a`) or added (in `b`).
    package static func matches<Element: Hashable>(_ a: [Element], _ b: [Element]) -> [(a: Int, b: Int)] {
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
            result += myers(middleA, middleB).map { (a: $0.a + prefix, b: $0.b + prefix) }
        }
        result += (0..<suffix).map { (a: a.count - suffix + $0, b: b.count - suffix + $0) }
        return result
    }

    private static func myers<Element: Hashable>(_ a: [Element], _ b: [Element]) -> [(a: Int, b: Int)] {
        let n = a.count
        let m = b.count
        let maximum = min(n + m, maximumDistance)
        let offset = maximum + 1
        var v = [Int](repeating: 0, count: 2 * maximum + 3)
        var trace: [[Int]] = []
        var found = false
        for d in 0...maximum {
            trace.append(v)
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
        return backtrack(trace, offset: offset, n: n, m: m)
    }

    /// Walks Myers' trace back from the end and collects the diagonal moves: the equal lines.
    private static func backtrack(_ trace: [[Int]], offset: Int, n: Int, m: Int) -> [(a: Int, b: Int)] {
        var pairs: [(a: Int, b: Int)] = []
        var x = n
        var y = m
        for d in stride(from: trace.count - 1, through: 0, by: -1) {
            let v = trace[d]
            let k = x - y
            let previousK: Int
            if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                previousK = k + 1
            } else {
                previousK = k - 1
            }
            let previousX = d == 0 ? 0 : v[offset + previousK]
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
