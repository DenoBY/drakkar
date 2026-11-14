import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

/// Whole file w / Changes c / Final f in Review's header: 30 tall, as the compare switch beside it, keys in mono
/// after the titles.
@MainActor
@Suite("The review size of SegmentedControl")
struct SegmentedControlReviewSizeTests {
    private func makeSwitch() -> SegmentedControl {
        let control = SegmentedControl(
            [
                Segment("Whole file", key: "w"),
                Segment("Changes", key: "c"),
                Segment("Final", key: "f", hint: "The code as it will be: no +/−, markers in the margin"),
            ],
            selectedIndex: 1,
            size: .review
        )
        control.frame = NSRect(origin: .zero, size: control.fittingSize)
        control.layoutSubtreeIfNeeded()
        return control
    }

    @Test func sizeAndSegments() {
        let control = makeSwitch()
        #expect(control.fittingSize == NSSize(width: 267, height: 30))
        #expect(
            control.subviews.map(\.frame) == [
                NSRect(x: 3, y: 3, width: 98, height: 24),
                NSRect(x: 103, y: 3, width: 91, height: 24),
                NSRect(x: 196, y: 3, width: 68, height: 24),
            ]
        )
    }

    @Test func titlesAndKeys() {
        let labels = makeSwitch().subviews.map { $0.subviews.map(\.frame) }
        #expect(
            labels == [
                [NSRect(x: 10, y: 4.5, width: 61, height: 15), NSRect(x: 77, y: 5, width: 11, height: 14)],
                [NSRect(x: 10, y: 4.5, width: 54, height: 15), NSRect(x: 70, y: 5, width: 11, height: 14)],
                [NSRect(x: 10, y: 4.5, width: 31, height: 15), NSRect(x: 47, y: 5, width: 11, height: 14)],
            ]
        )
    }

    @Test func colorsFollowTheChoice() {
        let control = makeSwitch()
        func colors(_ index: Int) -> [RGBA] {
            control.subviews[index].subviews.compactMap { ($0 as? TextLabel)?.color }
        }
        #expect(colors(0) == [Theme.Color.textBody, Theme.Color.textMuted])
        #expect(colors(1) == [Theme.Color.textPrimary, Theme.Color.textBody])
        #expect(colors(2) == [Theme.Color.textBody, Theme.Color.textMuted])
        control.setDisabledReason("Nothing changed", at: 2)
        #expect(colors(2) == [Theme.Color.textDisabled, Theme.Color.textDisabled])
    }

    @Test func voiceOverReadsTheChoice() {
        let segments = makeSwitch().subviews
        #expect(segments.map { $0.accessibilityRole() } == [.radioButton, .radioButton, .radioButton])
        #expect(segments.map { $0.accessibilityLabel() } == ["Whole file", "Changes", "Final"])
        #expect(segments.map { $0.accessibilityValue() as? Bool } == [false, true, false])
    }
}
