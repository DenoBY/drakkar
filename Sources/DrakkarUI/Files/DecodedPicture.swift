import AppKit
import DrakkarCore
import ImageIO
import UniformTypeIdentifiers

/// An image or an SVG ready to draw in the picture viewer.
struct DecodedPicture {
    let image: NSImage
    /// The size at 100%: an image's pixels, an SVG's own units.
    let size: CGSize
    /// True for an animated GIF, which plays.
    let animates: Bool
    /// True for a bitmap, whose pixels show sharp from 200%; an SVG redraws at any size.
    let isBitmap: Bool

    /// Pixels above which an image is shown from a smaller copy: decoding it whole would hold
    /// hundreds of megabytes.
    private static let largestDecoded: CGFloat = 50_000_000
    /// The longest side of that smaller copy.
    private static let reducedSide = 8192

    /// Decodes an image file's bytes.
    ///
    /// The size is read before decoding. Of several images in one file, as an icon's sizes, the largest
    /// counts; an image too large to decode whole shows from a reduced copy with its own size.
    ///
    /// - Parameter data: The bytes on disk.
    /// - Returns: The picture, or `nil` when the bytes are no complete image.
    static func raster(_ data: Data) -> DecodedPicture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        var pixels = CGSize.zero
        for index in 0..<count {
            let size = pixelSize(of: source, at: index)
            if size.width * size.height > pixels.width * pixels.height { pixels = size }
        }
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let image: NSImage
        if pixels.width * pixels.height > largestDecoded {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: reducedSide,
            ]
            guard let reduced = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            image = NSImage(cgImage: reduced, size: pixels)
        } else {
            guard let decoded = NSImage(data: data), decoded.isValid else { return nil }
            // A 144 dpi PNG reports half its pixels as its size; 100% is one pixel per point.
            decoded.size = pixels
            image = decoded
        }
        let isGIF = CGImageSourceGetType(source).map { $0 as String == UTType.gif.identifier } ?? false
        return DecodedPicture(image: image, size: pixels, animates: isGIF && count > 1, isBitmap: true)
    }

    /// Decodes an SVG's text.
    ///
    /// - Parameter data: The SVG's bytes.
    /// - Returns: The picture, or why it cannot be one: broken XML with its place, nothing drawable,
    ///   or no size.
    static func svg(_ data: Data) -> Result<DecodedPicture, UnviewablePicture> {
        guard let image = NSImage(data: data) else {
            return .failure(.notSVG(detail: SVGSyntaxError.find(in: data)?.description))
        }
        guard image.size.width > 0, image.size.height > 0 else {
            return .failure(.notSVG(detail: UnviewablePicture.noSize))
        }
        return .success(DecodedPicture(image: image, size: image.size, animates: false, isBitmap: false))
    }

    private static func pixelSize(of source: CGImageSource, at index: Int) -> CGSize {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return .zero }
        return CGSize(width: width, height: height)
    }
}
