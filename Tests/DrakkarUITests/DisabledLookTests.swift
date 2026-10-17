import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Disabled controls share one look")
struct DisabledLookTests {
    /// The colour drawn at `point` (in the view's flipped points), in sRGB.
    private func color(of view: NSView, at point: NSPoint) throws -> NSColor {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let pixel = try #require(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
        return try #require(pixel.usingColorSpace(.sRGB))
    }

    private func matches(_ color: NSColor, _ token: RGBA) -> Bool {
        let tolerance = 2.0 / 255
        return abs(color.redComponent - token.red) <= tolerance
            && abs(color.greenComponent - token.green) <= tolerance
            && abs(color.blueComponent - token.blue) <= tolerance
    }

    @Test("The disabled tokens alias the existing colours")
    func tokens() {
        #expect(Theme.Color.textDisabled == Theme.Color.textFaint)
        #expect(Theme.Color.fillDisabled == Theme.Color.surfacePressed)
    }

    @Test("A disabled primary or red button is filled with fill-disabled, not faded")
    func filledButtons() throws {
        let primary = ChromeButton("Commit", style: .primary)
        let rollback = FilledButton("Rollback", fill: Theme.Color.statusError)
        for (button, fill) in [(primary, Theme.Color.accent), (rollback, Theme.Color.statusError)] {
            button.frame = NSRect(x: 0, y: 0, width: 120, height: Metrics.dialogButtonHeight)
            let edge = NSPoint(x: 4, y: button.bounds.midY)
            #expect(matches(try color(of: button, at: edge), fill))
            button.isEnabled = false
            #expect(matches(try color(of: button, at: edge), Theme.Color.fillDisabled))
            #expect(button.alphaValue == 1)
            button.isEnabled = true
            #expect(matches(try color(of: button, at: edge), fill))
        }
    }

    @Test("A disabled menu row draws its title, icon, glyph and shortcut in text-disabled")
    func menuRow() {
        var item = MenuItem("Merge into main…", icon: .merge, key: "⌘M")
        item.isDestructive = true
        item.isEnabled = false
        let row = MenuRowView(item: item, entryIndex: 0)
        let labels = row.subviews.compactMap { $0 as? TextLabel }
        let icons = row.subviews.compactMap { $0 as? IconView }
        #expect(labels.count == 2)
        #expect(icons.count == 1)
        #expect(labels.allSatisfy { $0.color == Theme.Color.textDisabled })
        #expect(icons.allSatisfy { $0.color == Theme.Color.textDisabled })

        var glyphItem = MenuItem("Claude", glyph: "✻")
        glyphItem.note = "No commits yet"
        glyphItem.isEnabled = false
        let glyphRow = MenuRowView(item: glyphItem, entryIndex: 0)
        let glyphLabels = glyphRow.subviews.compactMap { $0 as? TextLabel }
        #expect(glyphLabels.count == 3)
        #expect(glyphLabels.allSatisfy { $0.color == Theme.Color.textDisabled })

        item.isEnabled = true
        let enabled = MenuRowView(item: item, entryIndex: 0)
        #expect(enabled.subviews.compactMap { $0 as? TextLabel }.contains { $0.color == Theme.Color.statusError })
    }

    @Test("A disabled checkbox ignores presses and greys its label")
    func checkbox() {
        let checkbox = Checkbox("Delete local copies of added files", isOn: false)
        checkbox.isEnabled = false
        #expect(!checkbox.accessibilityPerformPress())
        #expect(!checkbox.isOn)
        let label = checkbox.subviews.compactMap { $0 as? TextLabel }.first
        #expect(label?.color == Theme.Color.textDisabled)
        checkbox.isEnabled = true
        #expect(checkbox.accessibilityPerformPress())
        #expect(checkbox.isOn)
        #expect(label?.color == Theme.Color.textBody)
    }
}
