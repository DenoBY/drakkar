import AppKit

/// A code paragraph that draws its glyphs centred in the 22-point line box.
///
/// TextKit 2 puts all of a fixed line height's extra space above the glyphs, and takes a
/// `.baselineOffset` back out of the line height, so no paragraph style centres them. The line
/// box stays where TextKit put it — the band, caret, selection, match pills and gutter all use
/// it — and only the drawing moves up to the baseline they assume.
nonisolated final class CodeLayoutFragment: NSTextLayoutFragment {
    /// Distance from a line's top to the baseline of glyphs centred in it.
    var centredBaseline: CGFloat = 0

    /// How far the glyphs move up: TextKit's baseline minus the centred one.
    private var lift: CGFloat {
        guard let line = textLineFragments.first else { return 0 }
        return max(0, line.typographicBounds.minY + line.glyphOrigin.y - centredBaseline)
    }

    override var renderingSurfaceBounds: CGRect {
        let bounds = super.renderingSurfaceBounds
        return bounds.union(bounds.offsetBy(dx: 0, dy: -lift))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: CGPoint(x: point.x, y: point.y - lift), in: context)
    }
}

/// Lays the code view's paragraphs out as `CodeLayoutFragment`s.
nonisolated final class CodeLayoutDelegate: NSObject, NSTextLayoutManagerDelegate {
    private let centredBaseline: CGFloat

    init(centredBaseline: CGFloat) {
        self.centredBaseline = centredBaseline
    }

    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        let fragment = CodeLayoutFragment(textElement: textElement, range: textElement.elementRange)
        fragment.centredBaseline = centredBaseline
        return fragment
    }
}
