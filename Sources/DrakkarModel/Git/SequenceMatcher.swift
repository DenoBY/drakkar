#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Longest-common-block matching of two sequences, ported from Python's `difflib.SequenceMatcher`.
///
/// Matches the behaviour with `autojunk=False` and no junk: no element is skipped as junk, however
/// often it repeats, so frequent tokens such as spaces and punctuation still match.
struct SequenceMatcher<Element: Hashable> {
    enum Tag {
        case equal
        case replace
        case delete
        case insert
    }

    /// One step turning `a[aRange]` into `b[bRange]`.
    struct Opcode: Equatable {
        var tag: Tag
        var aRange: Range<Int>
        var bRange: Range<Int>
    }

    private struct Match {
        var a: Int
        var b: Int
        var size: Int
    }

    let a: [Element]
    let b: [Element]
    private let positionsInB: [Element: [Int]]

    init(_ a: [Element], _ b: [Element]) {
        self.a = a
        self.b = b
        var positions: [Element: [Int]] = [:]
        for (index, element) in b.enumerated() {
            positions[element, default: []].append(index)
        }
        positionsInB = positions
    }

    /// Similarity in 0...1: twice the matched elements over the total.
    func ratio() -> Double {
        let total = a.count + b.count
        guard total > 0 else { return 1 }
        let matched = matchingBlocks().reduce(0) { $0 + $1.size }
        return 2 * Double(matched) / Double(total)
    }

    func opcodes() -> [Opcode] {
        var result: [Opcode] = []
        var i = 0
        var j = 0
        for block in matchingBlocks() {
            let tag: Tag? =
                switch (i < block.a, j < block.b) {
                case (true, true): .replace
                case (true, false): .delete
                case (false, true): .insert
                case (false, false): nil
                }
            if let tag {
                result.append(Opcode(tag: tag, aRange: i..<block.a, bRange: j..<block.b))
            }
            i = block.a + block.size
            j = block.b + block.size
            if block.size > 0 {
                result.append(Opcode(tag: .equal, aRange: block.a..<i, bRange: block.b..<j))
            }
        }
        return result
    }

    /// Non-overlapping matches in increasing order, adjacent ones merged, ending with an empty sentinel.
    private func matchingBlocks() -> [Match] {
        var queue = [(0, a.count, 0, b.count)]
        var blocks: [Match] = []
        while let (aLow, aHigh, bLow, bHigh) = queue.popLast() {
            let match = longestMatch(aLow..<aHigh, bLow..<bHigh)
            guard match.size > 0 else { continue }
            blocks.append(match)
            if aLow < match.a, bLow < match.b {
                queue.append((aLow, match.a, bLow, match.b))
            }
            if match.a + match.size < aHigh, match.b + match.size < bHigh {
                queue.append((match.a + match.size, aHigh, match.b + match.size, bHigh))
            }
        }
        blocks.sort { ($0.a, $0.b) < ($1.a, $1.b) }

        var merged: [Match] = []
        for block in blocks {
            if let last = merged.last, last.a + last.size == block.a, last.b + last.size == block.b {
                merged[merged.count - 1].size += block.size
            } else {
                merged.append(block)
            }
        }
        merged.append(Match(a: a.count, b: b.count, size: 0))
        return merged
    }

    /// Longest matching block in the ranges; among equals the earliest in `a`, then in `b`.
    private func longestMatch(_ aRange: Range<Int>, _ bRange: Range<Int>) -> Match {
        var best = Match(a: aRange.lowerBound, b: bRange.lowerBound, size: 0)
        // Length of the match ending at each position of `b` for the previous element of `a`.
        var lengths: [Int: Int] = [:]
        for i in aRange {
            var next: [Int: Int] = [:]
            for j in positionsInB[a[i]] ?? [] {
                if j < bRange.lowerBound { continue }
                if j >= bRange.upperBound { break }
                let length = (lengths[j - 1] ?? 0) + 1
                next[j] = length
                if length > best.size {
                    best = Match(a: i - length + 1, b: j - length + 1, size: length)
                }
            }
            lengths = next
        }
        return best
    }
}
