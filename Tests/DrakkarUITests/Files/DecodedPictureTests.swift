import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
struct DecodedPictureTests {
    private func png(width: Int, height: Int) throws -> Data {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    @Test("An image's size is its pixels; it is a still bitmap")
    func raster() throws {
        let picture = try #require(DecodedPicture.raster(try png(width: 30, height: 20)))
        #expect(picture.size == CGSize(width: 30, height: 20))
        #expect(picture.image.size == CGSize(width: 30, height: 20))
        #expect(picture.isBitmap && !picture.animates)
    }

    @Test("Bytes that are no complete image decode to nothing")
    func broken() throws {
        #expect(DecodedPicture.raster(Data("not an image".utf8)) == nil)
        let truncated = try png(width: 30, height: 20).prefix(40)
        #expect(DecodedPicture.raster(Data(truncated)) == nil)
    }

    @Test("An SVG takes its viewBox size; broken XML names its place; one without size says so")
    func svg() throws {
        let mark = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 56 40"><rect width="9" height="9"/></svg>"#
        let picture = try DecodedPicture.svg(Data(mark.utf8)).get()
        #expect(picture.size == CGSize(width: 56, height: 40))
        #expect(!picture.isBitmap)
        let broken = "<svg xmlns=\"http://www.w3.org/2000/svg\">\n<circle r=\"3\">\n</svg>"
        guard case .failure(.notSVG(let detail)) = DecodedPicture.svg(Data(broken.utf8)) else {
            Issue.record("broken XML decoded")
            return
        }
        #expect(detail?.hasPrefix("Line 3, column ") == true)
        #expect(detail?.hasSuffix("<circle> is not closed before </svg>") == true)
        let empty = #"<svg xmlns="http://www.w3.org/2000/svg"/>"#
        #expect(DecodedPicture.svg(Data(empty.utf8)).failure == .notSVG(detail: UnviewablePicture.noSize))
    }
}

extension Result {
    fileprivate var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
