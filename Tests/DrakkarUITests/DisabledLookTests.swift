import AppKit
import DrakkarCore
import SwiftUI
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

    /// Every label under `view`, however deep.
    private func labels(in view: NSView) -> [TextLabel] {
        view.subviews.flatMap { ($0 as? TextLabel).map { [$0] } ?? labels(in: $0) }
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
        #expect(!checkbox.isAccessibilityEnabled())
        #expect(!checkbox.accessibilityPerformPress())
        #expect(!checkbox.isOn)
        let label = checkbox.subviews.compactMap { $0 as? TextLabel }.first
        #expect(label?.color == Theme.Color.textDisabled)
        checkbox.isEnabled = true
        #expect(checkbox.accessibilityPerformPress())
        #expect(checkbox.isOn)
        #expect(label?.color == Theme.Color.textBody)
    }

    @Test("A disabled secondary button keeps its border and draws its icon in text-disabled")
    func secondaryButton() throws {
        let button = ChromeButton(icon: .minus, style: .secondary)
        let toolbar = ChromeButton(icon: .minus, style: .toolbar)
        for (view, enabledColor) in [(button, Theme.Color.textBody), (toolbar, Theme.Color.textMuted)] {
            // A large icon so the stroke covers whole pixels at any backing scale.
            view.iconSize = 48
            view.frame = NSRect(x: 0, y: 0, width: 80, height: 60)
            let stroke = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            #expect(matches(try color(of: view, at: stroke), enabledColor))
            view.isEnabled = false
            #expect(matches(try color(of: view, at: stroke), Theme.Color.textDisabled))
            #expect(view.alphaValue == 1)
        }
        #expect(matches(try color(of: button, at: NSPoint(x: 0.5, y: button.bounds.midY)), Theme.Color.borderControl))
    }

    @Test("A disabled segment, select and Prev file button draw their labels in text-disabled")
    func labelControls() {
        let segments = SegmentedControl([Segment("All"), Segment("Changes")], selectedIndex: 0)
        segments.setDisabledReason("Nothing changed", at: 1)
        let changes = labels(in: segments).first { $0.stringValue == "Changes" }
        #expect(changes?.color == Theme.Color.textDisabled)
        segments.setDisabledReason(nil, at: 1)
        #expect(changes?.color == Theme.Color.textBody)

        let select = FormSelect()
        select.show(name: "main")
        select.isEnabled = false
        #expect(labels(in: select).allSatisfy { $0.color == Theme.Color.textDisabled })
        #expect(!select.isAccessibilityEnabled())

        var pressed = false
        let previous = TextIconButton("Prev file", icon: .chevronLeft, iconFirst: true)
        previous.onClick = { pressed = true }
        previous.isEnabled = false
        #expect(labels(in: previous).allSatisfy { $0.color == Theme.Color.textDisabled })
        #expect(!previous.accessibilityPerformPress())
        #expect(!pressed)
        previous.isEnabled = true
        #expect(previous.accessibilityPerformPress())
        #expect(pressed)
    }

    @Test("The Replace chevron over a Markdown preview is a disabled control, not a recoloured one")
    func findBarChevron() {
        let bar = FindBar()
        bar.replaceKeys = "⌘R"
        let chevrons = bar.subviews.compactMap { $0 as? PathButton }.filter { $0.toolTip == "Replace (⌘R)" }
        #expect(chevrons.count == 2)
        bar.allowsReplace = false
        let off = chevrons.filter { !$0.isEnabled && $0.color == Theme.Color.textMuted }
        #expect(off.count == 2)
        bar.allowsReplace = true
        let on = chevrons.filter(\.isEnabled)
        #expect(on.count == 2)
    }

    @Test("A disabled Settings button draws its colours at full opacity")
    func settingsButton() throws {
        var pixels: [NSColor] = []
        let swatch = Rectangle().fill(Theme.Color.fillDisabled.color).frame(width: 40, height: 20)
        for disabled in [false, true] {
            let button = Button(action: {}, label: { swatch })
            let view = NSHostingView(rootView: button.settingsButtonStyle(enabled: !disabled).disabled(disabled))
            view.frame = NSRect(x: 0, y: 0, width: 40, height: 20)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            pixels.append(try color(of: view, at: NSPoint(x: 20, y: 10)))
        }
        #expect(pixels.allSatisfy { $0.alphaComponent == 1 })
        #expect(pixels[0] == pixels[1])
    }
}
