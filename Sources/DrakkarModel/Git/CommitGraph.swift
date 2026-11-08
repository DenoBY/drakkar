#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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

    package init(kind: Kind, lane: Int, color: Int) {
        self.kind = kind
        self.lane = lane
        self.color = color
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

    package init(lane: Int, color: Int, width: Int, lines: [GraphLine]) {
        self.lane = lane
        self.color = color
        self.width = width
        self.lines = lines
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
    /// - Parameter commits: Commits with children before parents.
    /// - Returns: One row per commit, in the same order.
    package static func layout(_ commits: [Commit]) -> [GraphRow] {
        var builder = Builder(trunk: trunk(of: commits))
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
        /// Hash each lane waits for, `nil` for a free lane.
        var lanes: [String?] = []
        var colors: [Int] = []
        var nextColor = 0

        mutating func row(for commit: Commit) -> GraphRow {
            let incoming = lanes.indices.filter { lanes[$0] == commit.hash }
            let lane = incoming.first ?? openLane(for: commit.hash)
            let before = lanes
            let beforeColors = colors

            lanes[lane] = commit.parents.first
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
                if incoming.contains(index) {
                    lines.append(GraphLine(kind: .intoNode, lane: index, color: beforeColors[index]))
                } else if wasBusy, isBusy, index != lane {
                    lines.append(GraphLine(kind: .through, lane: index, color: beforeColors[index]))
                }
                if index == lane ? !commit.parents.isEmpty : merged.contains(index) {
                    lines.append(GraphLine(kind: .outOfNode, lane: index, color: colors[index]))
                }
            }

            let busy = lines.map(\.lane) + [lane]
            let row = GraphRow(lane: lane, color: beforeColors[lane], width: (busy.max() ?? 0) + 1, lines: lines)
            while let last = lanes.last, last == nil {
                lanes.removeLast()
                colors.removeLast()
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
                }
                lanes.append(nil)
                colors.append(0)
                index = lanes.count - 1
            }
            lanes[index] = hash
            colors[index] = nextColor
            nextColor += 1
            return index
        }
    }
}
