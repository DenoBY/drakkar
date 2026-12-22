import AppKit
import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Segments of every control stand in one track and light by one rule")
struct SegmentTrackTests {
    private static func laidOut<Control: NSView>(_ control: Control) -> Control {
        control.frame = NSRect(origin: .zero, size: control.fittingSize)
        control.layoutSubtreeIfNeeded()
        for view in control.subviews { view.layoutSubtreeIfNeeded() }
        return control
    }

    private static func pointer(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(
            NSEvent.enterExitEvent(
                with: type,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            )
        )
    }

    private static func cells(in view: NSView) -> [SegmentCell] {
        view.subviews.compactMap { $0 as? SegmentCell }
    }

    private static func textColors(in view: NSView) -> [RGBA] {
        view.subviews.compactMap { ($0 as? TextLabel)?.color ?? ($0 as? IconView)?.color }
    }

    @Test("Markdown's switch is the floating size: three 26×22 icon segments 2 apart in a chrome track")
    func markdownSwitchMetrics() {
        let control = Self.laidOut(MarkdownModeSwitch())
        #expect(control.fittingSize == NSSize(width: 88, height: 28))
        #expect(control.background == Theme.Color.surfaceChrome)
        #expect(control.border == Theme.Color.borderControl)
        #expect(control.cornerRadius == CGFloat(DesignTokens.Radius.md))
        #expect(
            control.subviews.map(\.frame) == [
                NSRect(x: 3, y: 3, width: 26, height: 22),
                NSRect(x: 31, y: 3, width: 26, height: 22),
                NSRect(x: 59, y: 3, width: 26, height: 22),
            ]
        )
        let cells = Self.cells(in: control)
        #expect(cells.map(\.cornerRadius) == Array(repeating: CGFloat(DesignTokens.Radius.sm), count: 3))
        let icon = NSRect(x: 6, y: 4, width: 14, height: 14)
        #expect(cells.map { $0.subviews.map(\.frame) } == [[icon], [icon], [icon]])
    }

    @Test("The mode lit is pressed and primary, the others muted; the pointer lights one that is not chosen")
    func markdownSwitchColors() throws {
        let control = Self.laidOut(MarkdownModeSwitch())
        control.mode = .split
        let cells = Self.cells(in: control)
        #expect(cells.map(\.background) == [nil, Theme.Color.surfacePressed, nil])
        #expect(
            cells.flatMap(Self.textColors) == [Theme.Color.textMuted, Theme.Color.textPrimary, Theme.Color.textMuted]
        )
        cells[0].mouseEntered(with: try Self.pointer(.mouseEntered))
        #expect(cells[0].background == Theme.Color.surfaceSelectedInactive)
        #expect(Self.textColors(in: cells[0]) == [Theme.Color.textPrimary])
        cells[1].mouseEntered(with: try Self.pointer(.mouseEntered))
        #expect(cells[1].background == Theme.Color.surfacePressed)
        cells[0].mouseExited(with: try Self.pointer(.mouseExited))
        #expect(cells[0].background == nil)
        #expect(Self.textColors(in: cells[0]) == [Theme.Color.textMuted])
    }

    @Test("A press on Markdown's switch reports the mode and leaves the choice to its owner")
    func markdownSwitchReports() {
        let control = MarkdownModeSwitch()
        var picked: [MarkdownViewMode] = []
        control.onPick = { picked.append($0) }
        let cells = Self.cells(in: control)
        #expect(cells.map { $0.accessibilityRole() } == [.radioButton, .radioButton, .radioButton])
        #expect(cells.map { $0.accessibilityLabel() } == ["Editor", "Split", "Preview"])
        #expect(cells[2].accessibilityPerformPress())
        #expect(cells[0].accessibilityPerformPress())
        #expect(picked == [.preview])
        #expect(control.mode == .editor)
        control.cycleKeys = "⌥⌘P"
        #expect(
            cells.map(\.toolTip) == [
                "Editor only · cycle (⌥⌘P)", "Editor and preview · cycle (⌥⌘P)", "Preview only · cycle (⌥⌘P)",
            ]
        )
    }

    @Test("The zoom group lays the same segments as buttons around its percent and divider")
    func zoomGroup() throws {
        let control = ZoomControl()
        control.show(scale: PictureZoom.smallest, fits: true, fitsWidth: false)
        _ = Self.laidOut(control)
        let word = TextLabel("Fit", font: DesignTokens.Text.hint.nsFont, color: Theme.Color.textMuted).fittingWidth + 14
        #expect(control.background == Theme.Color.surfaceChrome)
        #expect(control.fittingSize.height == 28)
        #expect(
            control.subviews.prefix(5).map(\.frame) == [
                NSRect(x: 3, y: 3, width: 26, height: 22),
                control.subviews[1].frame,
                NSRect(x: 79, y: 3, width: 26, height: 22),
                NSRect(x: 109, y: 7, width: 1, height: 14),
                NSRect(x: 114, y: 3, width: word, height: 22),
            ]
        )
        #expect(control.subviews[1].frame.minX == 31)
        #expect(control.subviews[1].frame.width == 46)
        let cells = Self.cells(in: control)
        #expect(cells.map { $0.accessibilityRole() } == [.button, .button, .button, .button])
        #expect(cells.map { $0.accessibilityLabel() } == ["Zoom out", "Zoom in", "Fit", "Actual size"])
        #expect(cells.map { $0.accessibilityValue() as? Bool } == [false, false, true, false])
        #expect(cells.map { $0.isAccessibilityEnabled() } == [false, true, true, true])
        #expect(cells[2].subviews.map(\.frame.minX) == [0])
        #expect(cells[2].subviews.map(\.frame.width) == [word])
        #expect(cells[2].background == Theme.Color.surfacePressed)

        cells[0].mouseEntered(with: try Self.pointer(.mouseEntered))
        #expect(cells[0].background == nil)
        #expect(Self.textColors(in: cells[0]) == [Theme.Color.textDisabled])
        #expect(!cells[0].accessibilityPerformPress())
    }

    @Test("Review's compare switch raises the side that is on; its sides stay out of accessibility")
    func compareSwitch() throws {
        let control = ReviewCompareSwitch()
        let label = ReviewCompareLabel(branch: "feature/payments", base: "main", opensBaseList: true)
        control.show(.sinceBase, label: label)
        _ = Self.laidOut(control)
        #expect(control.background == Theme.Color.surfaceTerminal)
        #expect(control.border == Theme.Color.borderDivider)
        #expect(control.fittingSize.height == 30)
        let cells = Self.cells(in: control)
        #expect(cells.map(\.frame.minY) == [3, 3])
        #expect(cells.map(\.frame.height) == [24, 24])
        #expect(cells[1].frame.minX == cells[0].frame.maxX + 2)
        #expect(cells.map(\.background) == [nil, Theme.Color.surfacePressed])
        #expect(Self.textColors(in: cells[0]).first == Theme.Color.textBody)
        #expect(Array(Self.textColors(in: cells[1]).prefix(4)) == Array(repeating: Theme.Color.textPrimary, count: 4))
        #expect(cells.map { $0.isAccessibilityElement() } == [false, false])
        #expect(!cells[0].accessibilityPerformPress())
        cells[0].mouseEntered(with: try Self.pointer(.mouseEntered))
        #expect(cells[0].background == Theme.Color.surfaceChrome)
        #expect(Self.textColors(in: cells[0]).first == Theme.Color.textPrimary)
        cells[1].mouseEntered(with: try Self.pointer(.mouseEntered))
        #expect(cells[1].background == Theme.Color.surfacePressed)
    }

    @Test(
        "A segment not chosen lights one step over its track, a disabled one stays as it is",
        arguments: [
            SegmentedControl.Size.large, SegmentedControl.Size.medium, SegmentedControl.Size.small,
            SegmentedControl.Size.row,
        ]
    )
    func quietHover(size: SegmentedControl.Size) throws {
        let control = Self.laidOut(
            SegmentedControl([Segment("copy"), Segment("sync"), Segment("link")], selectedIndex: 0, size: size)
        )
        control.setDisabledReason("Not here", at: 2)
        let cells = Self.cells(in: control)
        for cell in cells { cell.mouseEntered(with: try Self.pointer(.mouseEntered)) }
        #expect(cells.map(\.background) == [Theme.Color.surfacePressed, Theme.Color.surfaceChrome, nil])
        #expect(Self.textColors(in: cells[1]) == [Theme.Color.textPrimary])
        #expect(Self.textColors(in: cells[2]) == [Theme.Color.textDisabled])
        cells[1].mouseExited(with: try Self.pointer(.mouseExited))
        #expect(cells[1].background == nil)
        #expect(Self.textColors(in: cells[1]) == [size.unchosenText])
    }

    @Test("Review's project picker fills its one segment as a button with an open menu while its menu is open")
    func projectPicker() {
        let control = ReviewProjectPicker()
        control.show("api")
        _ = Self.laidOut(control)
        let cell = Self.cells(in: control)[0]
        #expect(control.fittingSize.height == 30)
        #expect(cell.frame == NSRect(x: 3, y: 3, width: control.fittingSize.width - 6, height: 24))
        #expect(cell.background == nil)
        #expect(Self.textColors(in: cell) == Array(repeating: Theme.Color.textBody, count: 3))
        control.isOpen = true
        #expect(cell.background == Theme.Color.surfaceSelected)
        #expect(Self.textColors(in: cell) == Array(repeating: Theme.Color.textPrimary, count: 3))
        control.isOpen = false
        #expect(cell.background == nil)
        #expect(Self.textColors(in: cell) == Array(repeating: Theme.Color.textBody, count: 3))
    }
}
