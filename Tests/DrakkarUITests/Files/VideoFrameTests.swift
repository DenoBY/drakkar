import CoreGraphics
import Testing

@testable import DrakkarUI

@MainActor
struct VideoFrameTests {
    @Test("A video turned a quarter plays with its width and height swapped; unturned, as stored")
    func shownSize() {
        let natural = CGSize(width: 1920, height: 1080)
        let quarter = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        #expect(VideoFrame.shownSize(natural: natural, transform: quarter) == CGSize(width: 1080, height: 1920))
        let back = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1920)
        #expect(VideoFrame.shownSize(natural: natural, transform: back) == CGSize(width: 1080, height: 1920))
        let upsideDown = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1920, ty: 1080)
        #expect(VideoFrame.shownSize(natural: natural, transform: upsideDown) == natural)
        #expect(VideoFrame.shownSize(natural: natural, transform: .identity) == natural)
    }

    @Test("The picture fits the view less 24 on every side, in its middle, small ones at their own size")
    func fitted() {
        let area = CGRect(x: 0, y: 0, width: 1048, height: 648)
        let wide = VideoFrame.fitted(CGSize(width: 1920, height: 1080), in: area, margin: 24)
        #expect(wide == CGRect(x: 24, y: 43, width: 1000, height: 563))
        let tall = VideoFrame.fitted(CGSize(width: 1080, height: 1920), in: area, margin: 24)
        #expect(tall == CGRect(x: 355, y: 24, width: 338, height: 600))
        let small = VideoFrame.fitted(CGSize(width: 320, height: 240), in: area, margin: 24)
        #expect(small == CGRect(x: 364, y: 204, width: 320, height: 240))
        #expect(VideoFrame.fitted(.zero, in: area, margin: 24) == CGRect(x: 24, y: 24, width: 1000, height: 600))
        #expect(
            VideoFrame.fitted(CGSize(width: 16, height: 9), in: CGRect(x: 0, y: 0, width: 40, height: 40), margin: 24)
                .isEmpty
        )
    }
}
