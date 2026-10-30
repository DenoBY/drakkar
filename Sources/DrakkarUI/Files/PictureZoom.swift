import Foundation

/// The zoom of a picture in the Files viewer: fitted to the view, or a scale the user chose.
///
/// Fitted follows the view as it resizes; any other scale stays as it is. 1 is 100%: an image pixel
/// or a PDF point per point of the screen.
struct PictureZoom: Equatable {
    /// The scales − and + step through, 10% to 1600%.
    static let steps: [CGFloat] = [0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8, 12, 16]
    static let smallest: CGFloat = 0.1
    static let largest: CGFloat = 16
    /// The most an SVG fits to: a small icon fitted to a large view would show only its blur of edges.
    static let largestSVGFit: CGFloat = 4
    /// From this scale up an image shows its pixels sharp, not smoothed.
    static let sharpPixels: CGFloat = 2
    /// Below this difference two scales are one: 1:1 lights at 100% reached by steps or the wheel.
    private static let tolerance: CGFloat = 0.0001

    /// True while the zoom follows the view.
    var fits: Bool
    /// The scale chosen; unused while ``fits``.
    var chosen: CGFloat

    /// Fitted to the view.
    static let fit = PictureZoom(fits: true, chosen: 1)

    /// A scale the user chose, within 10%…1600%.
    static func scale(_ value: CGFloat) -> PictureZoom {
        PictureZoom(fits: false, chosen: min(max(value, smallest), largest))
    }

    /// How a picture opens: an image larger than the view fits, a smaller one shows at 100%; an SVG
    /// and a PDF always fit.
    static func initial(fitScale: CGFloat, alwaysFits: Bool) -> PictureZoom {
        alwaysFits || fitScale < 1 ? .fit : .scale(1)
    }

    /// The scale shown, given the scale that fits the view now.
    func scale(fitting fitScale: CGFloat) -> CGFloat {
        fits ? fitScale : chosen
    }

    /// The next step up from the scale shown; `nil` at 1600%.
    func stepIn(fitting fitScale: CGFloat) -> PictureZoom? {
        let now = scale(fitting: fitScale)
        return Self.steps.first { $0 > now + Self.tolerance }.map(Self.scale)
    }

    /// The next step down from the scale shown; `nil` at 10%.
    func stepOut(fitting fitScale: CGFloat) -> PictureZoom? {
        let now = scale(fitting: fitScale)
        return Self.steps.last { $0 < now - Self.tolerance }.map(Self.scale)
    }

    /// True when the scale shown is 100%.
    func isActualSize(fitting fitScale: CGFloat) -> Bool {
        abs(scale(fitting: fitScale) - 1) < Self.tolerance
    }

    /// The scale that fits a picture into an area with a margin on every side, from 10% up to `limit`.
    ///
    /// - Parameters:
    ///   - size: The picture at 100%.
    ///   - area: The view.
    ///   - margin: Space kept on each side.
    ///   - limit: The largest scale it fits to: 1600%, 400% for an SVG.
    /// - Returns: The scale; 1 for a picture without size.
    static func fitScale(of size: CGSize, in area: CGSize, margin: CGFloat, upTo limit: CGFloat = largest) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        let fitted = min((area.width - margin * 2) / size.width, (area.height - margin * 2) / size.height)
        return min(clamped(fitted), limit)
    }

    /// The scale that fits a PDF's widest page into the view's width with a margin on each side,
    /// within 10%…1600%; the pages scroll down.
    ///
    /// - Parameters:
    ///   - width: The widest page at 100%.
    ///   - area: The view's width.
    ///   - margin: Space kept on each side, on screen.
    /// - Returns: The scale; 1 for pages without width.
    static func fitWidthScale(of width: CGFloat, in area: CGFloat, margin: CGFloat) -> CGFloat {
        guard width > 0 else { return 1 }
        return clamped((area - margin * 2) / width)
    }

    private static func clamped(_ scale: CGFloat) -> CGFloat {
        guard scale > 0 else { return smallest }
        return min(max(scale, smallest), largest)
    }

    /// The percent the zoom group shows: `38%`.
    static func percent(_ scale: CGFloat) -> String {
        "\(Int((scale * 100).rounded()))%"
    }
}
