import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

/// The filter chip of Sessions, the Git log and Backlog, with and without its name.
@MainActor
@Suite("Filter chip")
struct FilterChipTests {
    private func chip(_ name: String, value: String?, style: FilterChip.ValueStyle = .strong) -> FilterChip {
        let chip = FilterChip(name: name)
        chip.emptyValue = "All"
        chip.show(value: value, isOpen: false, style: style)
        chip.frame = NSRect(origin: .zero, size: chip.fittingSize)
        chip.layoutSubtreeIfNeeded()
        return chip
    }

    private func shownTexts(of chip: FilterChip) -> [String] {
        chip.subviews.compactMap { $0 as? TextLabel }.filter { !$0.isHidden }.map(\.stringValue)
    }

    @Test("By default spells `Status: All` with no tooltip")
    func namedByDefault() {
        let named = chip("Status", value: nil)
        #expect(shownTexts(of: named) == ["Status:", "All"])
        #expect(named.toolTip == nil)
    }

    @Test("Without its name shows the value alone, narrower, and puts `Status: All` in the tooltip")
    func nameless() {
        let named = chip("Status", value: nil)
        let nameless = chip("Status", value: nil)
        nameless.showsName = false
        #expect(shownTexts(of: nameless) == ["All"])
        #expect(nameless.toolTip == "Status: All")
        #expect(nameless.fittingWidth < named.fittingWidth)
        nameless.show(value: "bug", isOpen: false)
        #expect(nameless.toolTip == "Status: bug")
        nameless.showsName = true
        #expect(nameless.toolTip == nil)
        #expect(shownTexts(of: nameless) == ["Status:", "bug"])
    }

    @Test("Without its name and value, a chip still shows its name")
    func namelessWithoutValue() {
        let branch = FilterChip(name: "Branch")
        branch.showsName = false
        branch.show(value: nil, isOpen: false)
        #expect(shownTexts(of: branch) == ["Branch"])
        #expect(branch.toolTip == "Branch")
    }

    @Test("A mono value draws in the mono font and its own colour; a later strong one goes back")
    func monoValue() throws {
        let label = chip("Label", value: "bug", style: .mono(Theme.Color.labelBug))
        let value = try #require(label.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == "bug" })
        #expect(value.font?.fontName == DesignTokens.Text.monoSmall.nsFont.fontName)
        #expect(value.color == Theme.Color.labelBug)
        label.show(value: "main", isOpen: false)
        #expect(value.font?.fontName != DesignTokens.Text.monoSmall.nsFont.fontName)
        #expect(value.color == Theme.Color.textPrimary)
    }

    @Test("A chip narrower than it fits cuts its value and keeps the × inside")
    func narrowCutsValue() throws {
        let long = chip("Project", value: "a-very-long-project-name-that-runs-on")
        long.showsName = false
        long.frame.size.width = long.fittingWidth - 40
        long.layoutSubtreeIfNeeded()
        let value = try #require(long.subviews.compactMap { $0 as? TextLabel }.first { !$0.isHidden })
        let clear = try #require(long.subviews.compactMap { $0 as? ChromeButton }.first)
        #expect(value.frame.maxX <= clear.frame.minX)
        #expect(clear.frame.maxX <= long.bounds.width)
    }

    @Test("VoiceOver names the filter and reads the value, with or without the name shown")
    func accessibility() {
        let status = chip("Status", value: nil)
        status.showsName = false
        #expect(status.isAccessibilityElement())
        #expect(status.accessibilityLabel() == "Status")
        #expect(status.accessibilityValue() as? String == "All")
        let label = chip("Label", value: "bug", style: .mono(Theme.Color.labelBug))
        #expect(label.accessibilityLabel() == "Label")
        #expect(label.accessibilityValue() as? String == "bug")
        #expect(label.accessibilityChildren()?.count == 1)
    }
}
