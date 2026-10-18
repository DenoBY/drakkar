import AppKit
import SwiftUI
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The ⋯ of a flow, set or plugin to VoiceOver")
struct FlowMoreButtonAccessibilityTests {
    /// The buttons SwiftUI shows VoiceOver in `view`, by label, with their press.
    private func buttons(in view: some View) -> [(label: String, press: () -> Bool)] {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        // SwiftUI builds its accessibility tree once an assistive app asks for it, as VoiceOver does. The
        // other tests share this app: it goes back to how they found it.
        Self.setEnhancedUserInterface(true)
        defer { Self.setEnhancedUserInterface(false) }
        var found: [(String, () -> Bool)] = []
        func walk(_ node: AnyObject) {
            let role: NSAccessibility.Role?? = node.accessibilityRole?()
            if role == .button {
                let label: String?? = node.accessibilityLabel?()
                found.append(((label ?? nil) ?? "", { node.accessibilityPerformPress?() ?? false }))
            }
            let children: [Any]?? = node.accessibilityChildren?()
            for child in (children ?? nil) ?? [] { walk(child as AnyObject) }
        }
        if let content = window.contentView { walk(content) }
        return found
    }

    /// Sets the attribute VoiceOver sets on an app; AppKit's only setter for it is deprecated.
    private static func setEnhancedUserInterface(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: NSNumber(value: on),
            with: "AXEnhancedUserInterface" as NSString
        )
    }

    @Test("The button is named after its set and pressing it opens the menu")
    func labelAndPress() throws {
        var toggled = 0
        let found = buttons(in: FlowMoreButton(isOpen: false, owner: "Review") { toggled += 1 })
        let button = try #require(found.first)
        #expect(button.label == "More for Review")
        #expect(button.press())
        #expect(toggled == 1)
    }
}
