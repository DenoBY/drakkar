import AppKit
import Testing

extension NSView {
    /// The view drawn into a bitmap of `scale` pixels a point, in device RGB.
    ///
    /// `bitmapImageRepForCachingDisplay` of a view in no window takes the scale of the displays: 1 while the
    /// display sleeps, so a pixel at the edge of a stroke reads differently from one run to the next.
    func picture(scale: CGFloat) throws -> NSBitmapImageRep {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int((bounds.width * scale).rounded(.up)),
                pixelsHigh: Int((bounds.height * scale).rounded(.up)),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        rep.size = bounds.size
        cacheDisplay(in: bounds, to: rep)
        return rep
    }

    /// The alpha drawn at `point` of the view, in its points, at `scale` pixels a point: that of the pixel
    /// holding the point.
    func alpha(at point: NSPoint, scale: CGFloat) throws -> CGFloat {
        let fromTop = isFlipped ? point.y : bounds.height - point.y
        let x = Int((point.x * scale).rounded(.down))
        let y = Int((fromTop * scale).rounded(.down))
        return try #require(picture(scale: scale).colorAt(x: x, y: y)).alphaComponent
    }
}
