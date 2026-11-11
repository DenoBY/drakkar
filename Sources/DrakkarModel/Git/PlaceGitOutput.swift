#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What git prints about a project's place: its worktrees, its objects, the progress of a clone; a line it does not
/// know is skipped.
package enum PlaceGitOutput {
    /// The worktrees `git worktree list --porcelain` lists, the checkout itself included: a `worktree <path>` line
    /// starts each.
    package static func worktreeCount(ofPorcelain list: String) -> Int {
        list.split(whereSeparator: \.isNewline).count { $0.hasPrefix("worktree ") }
    }

    /// The bytes of loose and packed objects `git count-objects -v` tells, each in KiB.
    package static func objectBytes(ofCounts counts: String) -> Int64 {
        var kib: Int64 = 0
        for line in counts.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimming(.whitespaces) }
            guard parts.count == 2, parts[0] == "size" || parts[0] == "size-pack", let value = Int64(parts[1]) else {
                continue
            }
            kib += value
        }
        return kib * 1024
    }

    /// The share of the whole a progress line of `git clone` tells, from 0 to 1: receiving objects counts most,
    /// resolving deltas and checking files out the rest; `nil` for a line of no such phase.
    package static func cloneShare(of line: String) -> Double? {
        let phases: [(name: String, span: ClosedRange<Double>)] = [
            ("Receiving objects:", 0...0.7), ("Resolving deltas:", 0.7...0.85), ("Updating files:", 0.85...1),
        ]
        guard let span = phases.first(where: { line.contains($0.name) })?.span,
            let percent = line.firstRange(of: "%")
        else { return nil }
        let digits = line[..<percent.lowerBound].reversed().prefix { $0.isNumber }
        guard let value = Double(String(digits.reversed())) else { return nil }
        return span.lowerBound + (span.upperBound - span.lowerBound) * min(value, 100) / 100
    }

    /// Takes the whole lines out of `pending`, git's stderr so far: git redraws a progress line after a carriage
    /// return and ends it with a newline.
    ///
    /// - Returns: The lines, without their ends; what follows the last end stays in `pending`.
    package static func takeLines(from pending: inout [UInt8]) -> [String] {
        var lines: [String] = []
        while let end = pending.firstIndex(where: { $0 == 13 || $0 == 10 }) {
            lines.append(Data(pending[..<end]).lossyUTF8)
            pending.removeSubrange(...end)
        }
        return lines
    }
}
