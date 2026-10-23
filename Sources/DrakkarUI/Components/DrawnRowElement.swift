import AppKit

/// A row a list draws rather than makes a view of, to VoiceOver: a button named by the row, which a
/// press selects as a click does.
nonisolated final class DrawnRowElement: NSAccessibilityElement {
    private let press: @MainActor () -> Bool

    /// Creates the row; `frame` is in the list's coordinates.
    @MainActor
    init(label: String, frame: NSRect, parent: NSView, isSelected: Bool, press: @escaping @MainActor () -> Bool) {
        self.press = press
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityParent(parent)
        setAccessibilityFrameInParentSpace(frame)
        setAccessibilitySelected(isSelected)
        setAccessibilityEnabled(true)
    }

    /// Selects the row as a click does; false once the list no longer shows it.
    override func accessibilityPerformPress() -> Bool {
        // AppKit asks accessibility elements for their actions on the main thread.
        let press = press
        return MainActor.assumeIsolated { press() }
    }
}
