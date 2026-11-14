import AppKit
import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The unseen ring")
struct UnseenRingDrawingTests {
    /// The alpha drawn at `point` of `view`, in its points.
    private func alpha(of view: NSView, at point: NSPoint) throws -> CGFloat {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let flipped = view.isFlipped ? point.y : view.bounds.height - point.y
        let pixel = try #require(rep.colorAt(x: Int(point.x * scale), y: Int(flipped * scale)))
        return pixel.alphaComponent
    }

    @Test("The ring goes round an 8-point dot past its bounds: 1.5 of gap, then 1.5 of ring, 14 across in all")
    func ringPastTheDot() throws {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        let dot = StatusDotView(.done, diameter: Metrics.dotLarge)
        dot.frame = NSRect(x: 16, y: 16, width: 8, height: 8)
        container.addSubview(dot)
        let gap = NSPoint(x: 24.75, y: 20)
        let ring = NSPoint(x: 26.25, y: 20)
        let outside = NSPoint(x: 27.75, y: 20)
        #expect(try alpha(of: container, at: ring) == 0)
        dot.unseenRing = .done
        #expect(try alpha(of: container, at: ring) > 0.9)
        #expect(try alpha(of: container, at: gap) == 0)
        #expect(try alpha(of: container, at: outside) == 0)
        #expect(try alpha(of: container, at: NSPoint(x: 20, y: 20)) > 0.9)
    }

    @Test("A status word's dot keeps its status, ringed in the unseen event's colour until it is seen")
    func statusWord() {
        let word = StatusWordView(.working)
        word.show(.waiting(agents: 0, workspaces: 1), unseen: .done)
        let dot = word.subviews.compactMap { $0 as? StatusDotView }.first
        #expect(dot?.style == AgentStatus.waiting(agents: 0, workspaces: 1).dotStyle)
        #expect(dot?.unseenRing == .done)
        word.show(.working)
        #expect(dot?.style == .working)
        #expect(dot?.showsUnseenRing == false)
    }
}
