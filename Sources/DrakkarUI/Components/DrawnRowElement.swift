import AppKit

/// A row a list draws rather than makes a view of, to VoiceOver: a button named by the row, which a
/// press selects as a click does.
nonisolated final class DrawnRowElement: NSAccessibilityElement {
    private let press: @MainActor () -> Bool

    /// Creates the row.
    ///
    /// - Parameters:
    ///   - label: The name VoiceOver reads first.
    ///   - frame: The row in the list's coordinates.
    ///   - parent: The list.
    ///   - isSelected: True for the selected row.
    ///   - isEnabled: False for a row a click does not pick; a press then does nothing.
    ///   - value: What VoiceOver reads after the name, such as the row's other columns.
    ///   - help: Why the row is off, or what its name leaves out.
    ///   - actions: What VoiceOver offers besides the press, such as `Expand`, each run by its closure;
    ///     the closure is false once the list no longer shows the row.
    ///   - press: Selects the row as a click does; false once the list no longer shows it.
    @MainActor
    init(
        label: String,
        frame: NSRect,
        parent: NSView,
        isSelected: Bool,
        isEnabled: Bool = true,
        value: String? = nil,
        help: String? = nil,
        actions: [(name: String, run: @MainActor () -> Bool)] = [],
        press: @escaping @MainActor () -> Bool
    ) {
        self.press = press
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityParent(parent)
        setAccessibilityFrameInParentSpace(frame)
        setAccessibilitySelected(isSelected)
        setAccessibilityEnabled(isEnabled)
        if let value { setAccessibilityValue(value) }
        if let help { setAccessibilityHelp(help) }
        if !actions.isEmpty {
            setAccessibilityCustomActions(
                actions.map { action in
                    let run = action.run
                    // AppKit runs custom actions on the main thread, as it asks for presses.
                    return NSAccessibilityCustomAction(name: action.name) { MainActor.assumeIsolated { run() } }
                }
            )
        }
    }

    /// Selects the row as a click does; false once the list no longer shows it or the row is off.
    override func accessibilityPerformPress() -> Bool {
        guard isAccessibilityEnabled() else { return false }
        // AppKit asks accessibility elements for their actions on the main thread.
        let press = press
        return MainActor.assumeIsolated { press() }
    }
}
