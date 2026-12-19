import AppKit
import Testing

extension NSView {
    /// `rect` of the view, its bounds by default, drawn into a bitmap of `scale` pixels a point, in sRGB.
    ///
    /// `bitmapImageRepForCachingDisplay` takes the scale of the displays: 1 while the display sleeps, so a pixel at
    /// the edge of a stroke reads differently from one run to the next.
    func picture(of rect: NSRect? = nil, scale: CGFloat) throws -> NSBitmapImageRep {
        let rect = rect ?? bounds
        let blank = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int((rect.width * scale).rounded(.up)),
                pixelsHigh: Int((rect.height * scale).rounded(.up)),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        let rep = try #require(blank.retagging(with: .sRGB))
        rep.size = rect.size
        cacheDisplay(in: rect, to: rep)
        return rep
    }

    /// The colour drawn at `point` of the view, in its points, at `scale` pixels a point, in sRGB: that of the pixel
    /// holding the point.
    func color(at point: NSPoint, scale: CGFloat) throws -> NSColor {
        // A one-point square with the point in its pixels: below its top edge, whichever way the view counts y.
        let top = isFlipped ? point.y.rounded(.down) : point.y.rounded(.up) - 1
        let rect = NSRect(x: point.x.rounded(.down), y: top, width: 1, height: 1)
        let fromTop = isFlipped ? point.y - rect.minY : rect.maxY - point.y
        let x = Int(((point.x - rect.minX) * scale).rounded(.down))
        let y = Int((fromTop * scale).rounded(.down))
        return try #require(picture(of: rect, scale: scale).colorAt(x: x, y: y))
    }

    /// The alpha drawn at `point` of the view, in its points, at `scale` pixels a point: that of the pixel
    /// holding the point.
    func alpha(at point: NSPoint, scale: CGFloat) throws -> CGFloat {
        try color(at: point, scale: scale).alphaComponent
    }
}
