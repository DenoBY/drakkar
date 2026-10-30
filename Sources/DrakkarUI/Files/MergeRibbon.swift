import CoreGraphics

/// The shapes that join a change's rows through a gutter of the Merge… editor, and the dotted outline of a resolved
/// change, in the canvas's points.
///
/// A ribbon fills the side's rows and the result's flat over the gutter's buttons and numbers and bends in an S
/// between them; where a column has no line of the change, it narrows to a strip ``strip`` high on the border of two
/// rows. A dotted line is a point high, in the point above the border it follows, its dots on every third point of
/// the canvas's x: drawn piece by piece across the columns and the gutters, it runs on without a seam.
enum MergeRibbon {
    /// Height of the strip a ribbon narrows to where a column has no line of the change.
    static let strip: CGFloat = 2
    /// A dot of a dotted line, and the step from one dot to the next.
    static let dot: CGFloat = 1
    static let dotStep: CGFloat = 3

    /// One edge of a resolved change's outline through a gutter: dotted flat over the side's and the result's parts,
    /// a dotted S across the bend between them.
    struct Edge {
        /// The flat parts: where each runs, and the border of rows it follows.
        var flats: [(x: Range<CGFloat>, border: CGFloat)]
        /// The S, through the middle of the point above each border.
        var curve: CGPath
        /// The dash pattern of the S, and how far into it the S starts: its dots meet the flats' on the grid.
        var dashes: [CGFloat]
        var phase: CGFloat
    }

    /// `span`, or a strip ``strip`` high about it when it is a point.
    static func thick(_ span: Range<CGFloat>) -> Range<CGFloat> {
        guard span.isEmpty else { return span }
        return (span.lowerBound - strip / 2)..<(span.lowerBound + strip / 2)
    }

    /// Where a column with no line of a waiting change would get its lines: a strip ``strip`` high about the border
    /// `y`, across `x`.
    static func insertion(at y: CGFloat, across x: Range<CGFloat>) -> CGRect {
        CGRect(x: x.lowerBound, y: y - strip / 2, width: x.upperBound - x.lowerBound, height: strip)
    }

    /// The filled S across `bend` between the rows `start` at its left edge and `end` at its right one; a point
    /// thickens to a strip.
    static func band(across bend: Range<CGFloat>, from start: Range<CGFloat>, to end: Range<CGFloat>) -> CGPath {
        let start = thick(start)
        let end = thick(end)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: bend.lowerBound, y: start.lowerBound))
        addS(to: path, ending: CGPoint(x: bend.upperBound, y: end.lowerBound))
        path.addLine(to: CGPoint(x: bend.upperBound, y: end.upperBound))
        addS(to: path, ending: CGPoint(x: bend.lowerBound, y: start.upperBound))
        path.closeSubpath()
        return path
    }

    /// One edge of a resolved change's outline through `gutter`: flat on the border `start` up to `bend`, an S across
    /// it, flat on the border `end` on to the gutter's far edge.
    static func edge(
        through gutter: Range<CGFloat>,
        bend: Range<CGFloat>,
        from start: CGFloat,
        to end: CGFloat
    ) -> Edge {
        let from = CGPoint(x: bend.lowerBound, y: start - dot / 2)
        let to = CGPoint(x: bend.upperBound, y: end - dot / 2)
        let curve = CGMutablePath()
        curve.move(to: from)
        addS(to: curve, ending: to)
        let middle = (from.x + to.x) / 2
        let length = length(
            from: from,
            CGPoint(x: middle, y: from.y),
            CGPoint(x: middle, y: to.y),
            to: to
        )
        let pattern = dashes(length: length, across: bend)
        return Edge(
            flats: [(gutter.lowerBound..<bend.lowerBound, start), (bend.upperBound..<gutter.upperBound, end)],
            curve: curve,
            dashes: pattern.lengths,
            phase: pattern.phase
        )
    }

    /// The dash pattern of a dotted line `length` long across `bend`, stretched or squeezed a little so that it
    /// starts and ends in step with the grid of dots; and how far into the pattern it starts.
    static func dashes(length: CGFloat, across bend: Range<CGFloat>) -> (lengths: [CGFloat], phase: CGFloat) {
        let offset = gridOffset(bend.upperBound - bend.lowerBound)
        let periods = max(0, ((length - offset) / dotStep).rounded())
        let pattern = periods * dotStep + offset
        let scale = pattern > 0 ? length / pattern : 1
        return ([dot * scale, (dotStep - dot) * scale], gridOffset(bend.lowerBound) * scale)
    }

    /// The left edges of the dots of a dotted line across `span`: every third point of the canvas.
    static func dots(across span: Range<CGFloat>) -> [CGFloat] {
        var x = (span.lowerBound / dotStep).rounded(.up) * dotStep
        var result: [CGFloat] = []
        while x + dot <= span.upperBound {
            result.append(x)
            x += dotStep
        }
        return result
    }

    /// The parts of `span` that none of `covered` takes: where a gutter's edge shows past the fills over it.
    static func uncovered(_ span: Range<CGFloat>, by covered: [Range<CGFloat>]) -> [Range<CGFloat>] {
        var parts: [Range<CGFloat>] = []
        var start = span.lowerBound
        for piece in covered.sorted(by: { $0.lowerBound < $1.lowerBound }) where piece.upperBound > start {
            if piece.lowerBound > start { parts.append(start..<min(piece.lowerBound, span.upperBound)) }
            start = piece.upperBound
            if start >= span.upperBound { break }
        }
        if start < span.upperBound { parts.append(start..<span.upperBound) }
        return parts.filter { !$0.isEmpty }
    }

    /// Adds an S from the path's current point to `point`: level at both ends, its control points over the middle.
    private static func addS(to path: CGMutablePath, ending point: CGPoint) {
        let from = path.currentPoint
        let middle = (from.x + point.x) / 2
        path.addCurve(to: point, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: point.y))
    }

    /// The length of a cubic Bézier curve, summed over short chords.
    private static func length(from start: CGPoint, _ first: CGPoint, _ second: CGPoint, to end: CGPoint) -> CGFloat {
        let steps = 64
        var previous = start
        var total: CGFloat = 0
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let u = 1 - t
            let point = CGPoint(
                x: u * u * u * start.x + 3 * u * u * t * first.x + 3 * u * t * t * second.x + t * t * t * end.x,
                y: u * u * u * start.y + 3 * u * u * t * first.y + 3 * u * t * t * second.y + t * t * t * end.y
            )
            total += hypot(point.x - previous.x, point.y - previous.y)
            previous = point
        }
        return total
    }

    /// How far `x` lies past the last dot's step of the grid, from 0 up to ``dotStep``.
    private static func gridOffset(_ x: CGFloat) -> CGFloat {
        x - (x / dotStep).rounded(.down) * dotStep
    }
}
