import AppKit
import CoreImage
import DrakkarCore
import SwiftUI
import Testing

@testable import DrakkarUI

@MainActor
struct QRCodeTests {
    private let asLongAsALink = "https://drakkar.run/pair#" + String(repeating: "Ab3_-", count: 22)

    private func read(_ view: some View) throws -> [String] {
        let host = NSHostingView(rootView: view.frame(width: 198, height: 198))
        host.frame = NSRect(x: 0, y: 0, width: 198, height: 198)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = try #require(CIImage(bitmapImageRep: bitmap))
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        return try #require(detector).features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    @Test func cameraReadsTheCodeUnderTheMark() throws {
        #expect(try read(QRCodeView(text: asLongAsALink)) == [asLongAsALink])
    }

    @Test func codeIsSquareAndHasItsCorners() throws {
        let code = try #require(QRCode(asLongAsALink))
        #expect(code.side % 4 == 1)
        for (column, row) in [(0, 0), (code.side - 1, 0), (0, code.side - 1), (3, 3)] {
            #expect(code.isDark(column, row))
        }
        #expect(!code.isDark(1, 1))
        #expect(!code.isDark(7, 0))
    }

    @Test func textThatDoesNotFitHasNoCode() {
        #expect(QRCode(String(repeating: "a", count: 4000)) == nil)
    }
}
