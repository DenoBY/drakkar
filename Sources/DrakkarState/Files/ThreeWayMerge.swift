import Foundation

/// The editor buffer against the agent's file on disk, both grown from the text last loaded.
///
/// Like `diff3`: lines equal in all three texts anchor the comparison; between anchors each
/// side either kept the base, or changed it. A place only the agent changed is taken from the
/// agent at once, a place only you changed keeps yours, and only a place both changed asks.
package struct ThreeWayMerge: Sendable, Hashable {
    /// Who changed a place where the two versions differ.
    package enum Origin: Sendable, Hashable {
        /// Only the agent: its lines are taken without asking.
        case theirs
        /// Only you: your lines stay without asking.
        case mine
        /// Both: one side must be chosen, unless both made the same edit (only in ``changes``).
        case both
    }

    /// Which version a difference uses.
    package enum Side: Sendable, Hashable {
        case mine
        case theirs
    }

    /// A run of the comparison: equal lines, or a place where the versions differ.
    package enum Segment: Sendable, Hashable {
        /// Lines the same in both versions.
        case same([String])
        /// A difference: your lines, the agent's lines and who changed them.
        case difference(Difference)
    }

    /// One place where your version and the agent's differ, or where both changed the base alike.
    package struct Difference: Sendable, Hashable {
        /// The lines both versions grew from.
        package var base: [String]
        package var mine: [String]
        package var theirs: [String]
        package var origin: Origin
        /// One-based line in the base where the place starts.
        package var baseStart: Int
        /// One-based line in your version where the place starts.
        package var mineStart: Int
        /// One-based line in the agent's version where the place starts.
        package var theirsStart: Int

        /// Whether both versions changed the base the same way.
        package var isSameEdit: Bool { mine == theirs }
    }

    /// The comparison in runs, where the same edit on both sides joins the equal lines.
    package let segments: [Segment]

    /// Every place either version changed the base, in order, the same edit on both sides included.
    package let changes: [Difference]

    /// Compares three versions of a text split into lines.
    package init(base: [String], mine: [String], theirs: [String]) {
        let toMine = Self.map(LineDiff.matches(base, mine), count: base.count)
        let toTheirs = Self.map(LineDiff.matches(base, theirs), count: base.count)
        var segments: [Segment] = []
        var changes: [Difference] = []
        var previous = Anchor(base: -1, mine: -1, theirs: -1)
        func flush(upTo next: Anchor) {
            let baseLines = Array(base[(previous.base + 1)..<next.base])
            let mineLines = Array(mine[(previous.mine + 1)..<next.mine])
            let theirLines = Array(theirs[(previous.theirs + 1)..<next.theirs])
            guard !(baseLines.isEmpty && mineLines.isEmpty && theirLines.isEmpty) else { return }
            let origin: Origin = mineLines == baseLines ? .theirs : (theirLines == baseLines ? .mine : .both)
            let difference = Difference(
                base: baseLines,
                mine: mineLines,
                theirs: theirLines,
                origin: origin,
                baseStart: previous.base + 2,
                mineStart: previous.mine + 2,
                theirsStart: previous.theirs + 2
            )
            // Lines the anchors skipped can be equal in all three: nobody changed them.
            if !(mineLines == baseLines && theirLines == baseLines) { changes.append(difference) }
            if mineLines == theirLines {
                if !mineLines.isEmpty { Self.append(.same(mineLines), to: &segments) }
                return
            }
            segments.append(.difference(difference))
        }
        for index in base.indices {
            guard let inMine = toMine[index], let inTheirs = toTheirs[index],
                inMine > previous.mine, inTheirs > previous.theirs
            else { continue }
            let anchor = Anchor(base: index, mine: inMine, theirs: inTheirs)
            flush(upTo: anchor)
            Self.append(.same([base[index]]), to: &segments)
            previous = anchor
        }
        flush(upTo: Anchor(base: base.count, mine: mine.count, theirs: theirs.count))
        self.segments = segments
        self.changes = changes
    }

    /// The places where the versions differ, in order.
    package var differences: [Difference] {
        segments.compactMap {
            if case .difference(let difference) = $0 { return difference }
            return nil
        }
    }

    /// The side each difference starts with: the agent's where only it changed, yours where
    /// only you did, none where both did.
    package var automaticChoices: [Side?] {
        differences.map { difference in
            switch difference.origin {
            case .theirs: .theirs
            case .mine: .mine
            case .both: nil
            }
        }
    }

    /// Joins the versions by the side chosen for each difference.
    ///
    /// - Parameter choices: One side per difference; `nil` keeps yours.
    /// - Returns: The resulting lines.
    package func result(_ choices: [Side?]) -> [String] {
        var lines: [String] = []
        var index = 0
        for segment in segments {
            switch segment {
            case .same(let same):
                lines += same
            case .difference(let difference):
                let side = index < choices.count ? choices[index] : nil
                lines += side == .theirs ? difference.theirs : difference.mine
                index += 1
            }
        }
        return lines
    }

    /// A line equal in all three texts, by its index in each.
    private struct Anchor {
        var base: Int
        var mine: Int
        var theirs: Int
    }

    private static func map(_ matches: [(a: Int, b: Int)], count: Int) -> [Int?] {
        var map = [Int?](repeating: nil, count: count)
        for match in matches { map[match.a] = match.b }
        return map
    }

    private static func append(_ segment: Segment, to segments: inout [Segment]) {
        if case .same(let lines) = segment, case .same(let previous)? = segments.last {
            segments[segments.count - 1] = .same(previous + lines)
        } else {
            segments.append(segment)
        }
    }
}
