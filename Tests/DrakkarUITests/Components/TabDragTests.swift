import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A tab dragged along its row")
struct TabDragTests {
    private final class Tab {}

    private static let natural = [
        NSRect(x: 0, y: 0, width: 100, height: 40),
        NSRect(x: 100, y: 0, width: 160, height: 40),
        NSRect(x: 260, y: 0, width: 120, height: 40),
    ]

    @Test("Passes another once its middle is past the middle of the room both take, and the others close up")
    func passes() {
        var drag = TabDrag(tab: Tab(), at: 2, frame: Self.natural[2], pressedAt: 300)
        #expect(drag.grip == 40)
        let short = drag.aim(left: 181, within: 0...2, natural: Self.natural, index: 2)
        #expect(!short)
        #expect(drag.target == 2)
        drag.x = 179
        let past = drag.aim(left: drag.x, within: 0...2, natural: Self.natural, index: 2)
        #expect(past)
        #expect(drag.target == 1)
        #expect(drag.frames(natural: Self.natural, index: 2).map(\.minX) == [0, 220, 179])
        drag.x = 0
        let first = drag.aim(left: drag.x, within: 0...2, natural: Self.natural, index: 2)
        #expect(first)
        #expect(drag.target == 0)
        #expect(drag.frames(natural: Self.natural, index: 2).map(\.minX) == [120, 220, 0])
        #expect(drag.origin == 2)
    }

    @Test("Stays within its group")
    func group() {
        var drag = TabDrag(tab: Tab(), at: 2, frame: Self.natural[2], pressedAt: 300)
        let moved = drag.aim(left: 0, within: 1...2, natural: Self.natural, index: 2)
        #expect(moved)
        #expect(drag.target == 1)
    }
}
