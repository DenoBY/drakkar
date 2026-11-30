import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Changed pictures in Review")
struct ReviewPictureCompareTests {
    private static let bytes = ReviewPictureSide.bytes(Data([0]))

    @Test(
        "Changes shows the old version beside the new one; Whole file and Final the new one, a deleted file's old one"
    )
    func halves() {
        let modified = ReviewPictures(kind: .raster, before: Self.bytes, after: Self.bytes)
        let added = ReviewPictures(kind: .raster, before: nil, after: Self.bytes)
        let deleted = ReviewPictures(kind: .pdf, before: Self.bytes, after: nil)
        #expect(ReviewPictureHalf.shown(of: modified, in: .changes) == [.before, .after])
        #expect(ReviewPictureHalf.shown(of: added, in: .changes) == [.after])
        #expect(ReviewPictureHalf.shown(of: deleted, in: .changes) == [.before])
        for mode in [DiffMode.wholeFile, .final] {
            #expect(ReviewPictureHalf.shown(of: modified, in: mode) == [.after])
            #expect(ReviewPictureHalf.shown(of: added, in: mode) == [.after])
            #expect(ReviewPictureHalf.shown(of: deleted, in: mode) == [.before])
        }
    }

    @Test("Each version has its caption over it and its pixel size and bytes under it")
    func captionsAndSizes() throws {
        let old = try png(width: 40, height: 20)
        let new = try png(width: 64, height: 32)
        let view = ReviewPictureCompare(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
        view.show(ReviewPictures(kind: .raster, before: .bytes(old), after: .bytes(new)), path: "assets/logo.png")
        view.layoutSubtreeIfNeeded()
        let shown = visibleTexts(in: view)
        #expect(shown.contains("Before") && shown.contains("After"))
        #expect(shown.contains("40 × 20 · \(UnreadableText.size(old.count))"))
        #expect(shown.contains("64 × 32 · \(UnreadableText.size(new.count))"))
        view.mode = .final
        view.layoutSubtreeIfNeeded()
        let final = visibleTexts(in: view)
        #expect(!final.contains("Before") && final.contains("After"))
    }

    @Test("A version too large or not read says so in place of the picture")
    func unreadVersions() {
        let view = ReviewPictureCompare(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
        view.show(
            ReviewPictures(kind: .raster, before: .unread, after: .tooLarge(bytes: 60_000_000)),
            path: "logo.png"
        )
        view.layoutSubtreeIfNeeded()
        let shown = visibleTexts(in: view)
        #expect(shown.contains("logo.png could not be read"))
        #expect(shown.contains("logo.png is too large to show (60 MB)"))
    }

    private func visibleTexts(in view: NSView) -> [String] {
        var texts: [String] = []
        for subview in view.subviews where !subview.isHidden {
            if let label = subview as? TextLabel { texts.append(label.stringValue) }
            texts += visibleTexts(in: subview)
        }
        return texts
    }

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
}
