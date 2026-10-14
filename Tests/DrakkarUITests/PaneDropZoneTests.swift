import CoreGraphics
import DrakkarUI
import Testing

@Suite("Drop zones of a pane")
struct PaneDropZoneTests {
    /// A pane 400 wide and 200 tall at (100, 50): bands are 100 wide on the sides, 50 tall on top and bottom.
    private let frame = CGRect(x: 100, y: 50, width: 400, height: 200)

    @Test("Each 25 % band along an edge is that edge; the rest is the middle; outside is nothing")
    func bands() {
        #expect(PaneDropZone.at(CGPoint(x: 150, y: 150), in: frame) == .left)
        #expect(PaneDropZone.at(CGPoint(x: 450, y: 150), in: frame) == .right)
        #expect(PaneDropZone.at(CGPoint(x: 300, y: 60), in: frame) == .top)
        #expect(PaneDropZone.at(CGPoint(x: 300, y: 240), in: frame) == .bottom)
        #expect(PaneDropZone.at(CGPoint(x: 300, y: 150), in: frame) == .middle)
        #expect(PaneDropZone.at(CGPoint(x: 201, y: 101), in: frame) == .middle)
        #expect(PaneDropZone.at(CGPoint(x: 199, y: 150), in: frame) == .left)
        #expect(PaneDropZone.at(CGPoint(x: 50, y: 150), in: frame) == nil)
        #expect(PaneDropZone.at(CGPoint(x: 300, y: 150), in: .zero) == nil)
    }

    @Test("In a corner the nearer edge wins")
    func corners() {
        // 10 from the left, 40 from the top: left.
        #expect(PaneDropZone.at(CGPoint(x: 110, y: 90), in: frame) == .left)
        // 90 from the left, 5 from the top: top.
        #expect(PaneDropZone.at(CGPoint(x: 190, y: 55), in: frame) == .top)
        // 20 from the right, 30 from the bottom: right.
        #expect(PaneDropZone.at(CGPoint(x: 480, y: 220), in: frame) == .right)
        #expect(PaneDropZone.at(CGPoint(x: 460, y: 245), in: frame) == .bottom)
    }

    @Test("A lit half is 50 % − 5 inside a 3-point inset; the middle lights the whole pane")
    func highlight() {
        #expect(PaneDropZone.left.highlight(in: frame) == CGRect(x: 103, y: 53, width: 195, height: 194))
        #expect(PaneDropZone.right.highlight(in: frame) == CGRect(x: 302, y: 53, width: 195, height: 194))
        #expect(PaneDropZone.top.highlight(in: frame) == CGRect(x: 103, y: 53, width: 394, height: 95))
        #expect(PaneDropZone.bottom.highlight(in: frame) == CGRect(x: 103, y: 152, width: 394, height: 95))
        #expect(PaneDropZone.middle.highlight(in: frame) == CGRect(x: 103, y: 53, width: 394, height: 194))
    }
}
