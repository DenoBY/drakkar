import CoreGraphics

/// A side of a pane, for moving focus to the neighbour there.
package enum PaneSide: Sendable, CaseIterable {
    case left, right, up, down
}

/// Finds the pane next to another one on a side.
package enum PaneNavigation {
    /// The index in `frames` of the pane adjacent to `current` on `side`, or `nil` when there is none.
    ///
    /// Frames share one coordinate space with y growing downward. A candidate lies wholly on that side and
    /// overlaps the current pane across the movement; the one nearest to the current pane's centre line
    /// wins, then the closest, then the one overlapping most. There is no wrap-around.
    package static func neighbour(of current: Int, on side: PaneSide, in frames: [CGRect]) -> Int? {
        guard frames.indices.contains(current) else { return nil }
        let origin = frames[current]
        let horizontal = side == .left || side == .right
        let centre = horizontal ? origin.midY : origin.midX
        var best: Candidate?
        for (index, frame) in frames.enumerated() where index != current {
            let gap: CGFloat
            switch side {
            case .left: gap = origin.minX - frame.maxX
            case .right: gap = frame.minX - origin.maxX
            case .up: gap = origin.minY - frame.maxY
            case .down: gap = frame.minY - origin.maxY
            }
            // Panes touch at a divider, so a small negative gap is rounding.
            guard gap >= -1 else { continue }
            let span = horizontal ? (frame.minY, frame.maxY) : (frame.minX, frame.maxX)
            let own = horizontal ? (origin.minY, origin.maxY) : (origin.minX, origin.maxX)
            let overlap = min(span.1, own.1) - max(span.0, own.0)
            guard overlap > 0 else { continue }
            let offset = centre < span.0 ? span.0 - centre : max(0, centre - span.1)
            let candidate = Candidate(index: index, offset: offset, gap: max(gap, 0), overlap: overlap)
            if best.map({ candidate.beats($0) }) ?? true { best = candidate }
        }
        return best?.index
    }

    private struct Candidate {
        let index: Int
        let offset: CGFloat
        let gap: CGFloat
        let overlap: CGFloat

        func beats(_ other: Candidate) -> Bool {
            if offset != other.offset { return offset < other.offset }
            if gap != other.gap { return gap < other.gap }
            return overlap > other.overlap
        }
    }
}
