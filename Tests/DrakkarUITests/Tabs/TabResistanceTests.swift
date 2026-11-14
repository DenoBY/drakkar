import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A tab pulled past the edge of its group")
struct TabResistanceTests {
    @Test("Goes a third of the way the mouse goes, at most 24 points, either way")
    func resistance() {
        #expect(TabStripView.resistance(to: 0) == 0)
        #expect(abs(TabStripView.resistance(to: 30) - 9) < 0.001)
        #expect(abs(TabStripView.resistance(to: -30) + 9) < 0.001)
        #expect(TabStripView.resistance(to: 80) == 24)
        #expect(TabStripView.resistance(to: 200) == 24)
        #expect(TabStripView.resistance(to: -200) == -24)
    }
}
