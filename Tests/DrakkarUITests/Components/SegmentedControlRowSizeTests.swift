import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

/// `copy | sync` in a row of Workspace settings' files: 18-point segments in a 1-point inset track of its own, no
/// fill, the unchosen label muted.
@MainActor
@Suite("The row size of SegmentedControl")
struct SegmentedControlRowSizeTests {
    private func makeSwitch() -> SegmentedControl {
        let control = SegmentedControl([Segment("copy"), Segment("sync")], selectedIndex: 0, size: .row)
        control.frame = NSRect(origin: .zero, size: control.fittingSize)
        control.layoutSubtreeIfNeeded()
        return control
    }

    @Test func segmentsInATrackWithoutFill() {
        let control = makeSwitch()
        #expect(control.fittingSize.height == 22)
        #expect(control.subviews.map(\.frame.height) == [18, 18])
        #expect(control.subviews.map(\.frame.minY) == [2, 2])
        #expect(control.background == nil)
        #expect(control.border == Theme.Color.borderDivider)
    }

    @Test func theUnchosenLabelIsMuted() {
        let control = makeSwitch()
        let colors = control.subviews.map { ($0.subviews.first as? TextLabel)?.color }
        #expect(colors == [Theme.Color.textPrimary, Theme.Color.textMuted])
    }
}
