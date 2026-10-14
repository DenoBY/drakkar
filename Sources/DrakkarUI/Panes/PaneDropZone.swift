import CoreGraphics

/// Where on a pane a dragged pane would land: a band along one of its edges, or the middle.
///
/// Geometry from `PaneToTab.dc.html`, picture 18: each edge band is 25 % of the pane's width or
/// height; in a corner the nearer edge wins. Frames have y growing downward.
package enum PaneDropZone: Sendable, Hashable {
    case left, right, top, bottom
    /// The two panes swap places.
    case middle

    /// Share of the pane's width or height an edge band takes.
    package static let band: CGFloat = 0.25
    /// The lit rectangle sits this far inside the pane (`left/top: 3px`).
    package static let inset: CGFloat = 3
    /// A lit half is `50% - 5px`: the inset on its outer side and 2 points short of the middle.
    package static let halfShortfall: CGFloat = 5

    /// The zone under `point` of a pane at `frame`; `nil` when the point is outside the pane.
    package static func at(_ point: CGPoint, in frame: CGRect) -> PaneDropZone? {
        guard frame.width > 0, frame.height > 0, frame.contains(point) else { return nil }
        let across = frame.width * band
        let along = frame.height * band
        let distances: [(zone: PaneDropZone, distance: CGFloat)] = [
            (.left, point.x - frame.minX),
            (.right, frame.maxX - point.x),
            (.top, point.y - frame.minY),
            (.bottom, frame.maxY - point.y),
        ]
        let edges = distances.filter { $0.distance < ($0.zone == .left || $0.zone == .right ? across : along) }
        return edges.min { $0.distance < $1.distance }?.zone ?? .middle
    }

    /// What lights for this zone in a pane at `frame`: the half the dropped pane would take, or the
    /// whole pane for a swap.
    package func highlight(in frame: CGRect) -> CGRect {
        let inner = frame.insetBy(dx: Self.inset, dy: Self.inset)
        let halfWidth = max(0, frame.width / 2 - Self.halfShortfall)
        let halfHeight = max(0, frame.height / 2 - Self.halfShortfall)
        switch self {
        case .left: return CGRect(x: inner.minX, y: inner.minY, width: halfWidth, height: inner.height)
        case .right: return CGRect(x: inner.maxX - halfWidth, y: inner.minY, width: halfWidth, height: inner.height)
        case .top: return CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: halfHeight)
        case .bottom: return CGRect(x: inner.minX, y: inner.maxY - halfHeight, width: inner.width, height: halfHeight)
        case .middle: return inner
        }
    }
}
