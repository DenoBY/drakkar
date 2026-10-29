import Foundation

/// A line segment drawn in one row of the commit graph.
package struct GraphLine: Sendable, Hashable {
    /// Where the segment starts and ends within the row.
    package enum Kind: Sendable, Hashable {
        /// From the top to the bottom of the row on `lane`, passing the node by.
        case through
        /// From the top of `lane` into the commit node: a child coming down.
        case intoNode
        /// From the commit node to the bottom of `lane`: a parent going down.
        case outOfNode
    }

    package var kind: Kind
    package var lane: Int
    /// Branch number for the palette; stays the same along a branch.
    package var color: Int
    /// True on the path from a commit not pushed yet down to its first parent.
    package var isUnpushed: Bool

    package init(kind: Kind, lane: Int, color: Int, isUnpushed: Bool = false) {
        self.kind = kind
        self.lane = lane
        self.color = color
        self.isUnpushed = isUnpushed
    }
}

/// The graph cell of one commit row in the log.
package struct GraphRow: Sendable, Hashable {
    /// Lane of the commit node, 0 is the leftmost.
    package var lane: Int
    /// Branch number of the node for the palette.
    package var color: Int
    /// Lanes the row spans, so the UI can size the graph column.
    package var width: Int
    package var lines: [GraphLine]
    /// True when the commit is not pushed yet.
    package var isUnpushed: Bool

    package init(lane: Int, color: Int, width: Int, lines: [GraphLine], isUnpushed: Bool = false) {
        self.lane = lane
        self.color = color
        self.width = width
        self.lines = lines
        self.isUnpushed = isUnpushed
    }
}

/// Lays out the commit DAG on lanes, one row per commit, the way IDEs draw the log graph.
package enum CommitGraph {
    /// Lays out commits in the order `git log --topo-order` printed them.
    ///
    /// The first-parent chain from the HEAD commit (or from the newest commit) keeps lane 0,
    /// so the trunk runs down the left edge and branches fork to the right. Parents missing
    /// from `commits` (a limited log) simply leave their lane running to the bottom.
    ///
    /// The dot of an unpushed commit and its lane down to its first parent are marked, passing rows
    /// of other branches included; the edge to a merge's second parent is not.
    ///
    /// - Parameters:
    ///   - commits: Commits with children before parents.
    ///   - unpushed: Hashes of the commits not pushed yet.
    /// - Returns: One row per commit, in the same order.
    package static func layout(_ commits: [Commit], unpushed: Set<String> = []) -> [GraphRow] {
        var builder = Builder(trunk: trunk(of: commits), unpushed: unpushed)
        return commits.map { builder.row(for: $0) }
    }

    /// Hashes of the first-parent chain from the HEAD commit, or from the newest one.
    private static func trunk(of commits: [Commit]) -> Set<String> {
        let byHash = Dictionary(commits.map { ($0.hash, $0) }, uniquingKeysWith: { first, _ in first })
        var current = commits.first { $0.refs.contains { $0.kind == .head } } ?? commits.first
        var chain: Set<String> = []
        while let commit = current, chain.insert(commit.hash).inserted {
            current = commit.parents.first.flatMap { byHash[$0] }
        }
        return chain
    }

    private struct Builder {
        let trunk: Set<String>
        let unpushed: Set<String>
        /// Hash each lane waits for, `nil` for a free lane.
        var lanes: [String?] = []
        var colors: [Int] = []
        /// True for a lane that runs from an unpushed commit to its first parent.
        var marks: [Bool] = []
        var nextColor = 0

        init(trunk: Set<String>, unpushed: Set<String>) {
            self.trunk = trunk
            self.unpushed = unpushed
        }

        mutating func row(for commit: Commit) -> GraphRow {
            let incoming = lanes.indices.filter { lanes[$0] == commit.hash }
            let lane = incoming.first ?? openLane(for: commit.hash)
            let before = lanes
            let beforeColors = colors
            let beforeMarks = marks
            let isUnpushed = unpushed.contains(commit.hash)

            lanes[lane] = commit.parents.first
            marks[lane] = isUnpushed && !commit.parents.isEmpty
            for index in incoming where index != lane {
                lanes[index] = nil
            }
            var merged: [Int] = []
            for parent in commit.parents.dropFirst() {
                merged.append(lanes.firstIndex(of: parent) ?? openLane(for: parent))
            }

            var lines: [GraphLine] = []
            for index in 0..<max(lanes.count, before.count) {
                let wasBusy = index < before.count && before[index] != nil
                let isBusy = index < lanes.count && lanes[index] != nil
                let wasMarked = index < beforeMarks.count && beforeMarks[index]
                if incoming.contains(index) {
                    lines.append(
                        GraphLine(kind: .intoNode, lane: index, color: beforeColors[index], isUnpushed: wasMarked)
                    )
                } else if wasBusy, isBusy, index != lane {
                    lines.append(
                        GraphLine(kind: .through, lane: index, color: beforeColors[index], isUnpushed: wasMarked)
                    )
                }
                if index == lane ? !commit.parents.isEmpty : merged.contains(index) {
                    // A merge's other parents stay unmarked, even when one joins a marked lane.
                    let isMarked = index == lane && marks[lane]
                    lines.append(GraphLine(kind: .outOfNode, lane: index, color: colors[index], isUnpushed: isMarked))
                }
            }

            let busy = lines.map(\.lane) + [lane]
            let row = GraphRow(
                lane: lane,
                color: beforeColors[lane],
                width: (busy.max() ?? 0) + 1,
                lines: lines,
                isUnpushed: isUnpushed
            )
            while let last = lanes.last, last == nil {
                lanes.removeLast()
                colors.removeLast()
                marks.removeLast()
            }
            return row
        }

        /// Takes a free lane for `hash` with a new branch colour; lane 0 is kept for the trunk.
        mutating func openLane(for hash: String) -> Int {
            let lowest = trunk.contains(hash) ? 0 : 1
            let index: Int
            if let free = lanes.indices.dropFirst(lowest).first(where: { lanes[$0] == nil }) {
                index = free
            } else {
                while lanes.count < lowest {
                    lanes.append(nil)
                    colors.append(0)
                    marks.append(false)
                }
                lanes.append(nil)
                colors.append(0)
                marks.append(false)
                index = lanes.count - 1
            }
            lanes[index] = hash
            colors[index] = nextColor
            marks[index] = false
            nextColor += 1
            return index
        }
    }
}
