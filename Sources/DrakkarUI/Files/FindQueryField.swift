import AppKit

/// The query field of a search: Match case, Whole words and Regex take their keys before it types them.
///
/// ⌥C is typing to a text field, so only the field editor sees it in time.
final class FindQueryField: PlainField {
    /// The toggles the keys press, whose tooltips name them.
    var toggles: [FindOptionCommand: OptionToggle] = [:] {
        didSet { showKeys() }
    }
    /// Settings › Keymap.
    var keymap: [String: String] = [:] {
        didSet {
            if keymap != oldValue { showKeys() }
        }
    }

    override static var cellClass: AnyClass? {
        get { FindQueryCell.self }
        set { super.cellClass = newValue }
    }

    /// Flips the toggle `event` presses; false when it presses none, so the field goes on with it.
    fileprivate func toggleOption(pressedBy event: NSEvent) -> Bool {
        guard let command = Keymap.findOption(pressedBy: event, in: keymap), let toggle = toggles[command] else {
            return false
        }
        toggle.toggle()
        return true
    }

    private func showKeys() {
        for (command, toggle) in toggles {
            toggle.keys = Keymap.keys(of: command, in: keymap)
        }
    }
}

/// The cell of a ``FindQueryField``: its own field editor, so the window's shared one stays as it is for
/// the other fields.
private final class FindQueryCell: NSTextFieldCell {
    private lazy var editor: FindQueryEditor = {
        let editor = FindQueryEditor()
        editor.isFieldEditor = true
        return editor
    }()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.field = controlView as? FindQueryField
        return editor
    }
}

/// The field editor of a ``FindQueryField``.
private final class FindQueryEditor: NSTextView {
    weak var field: FindQueryField?

    override func keyDown(with event: NSEvent) {
        // Esc of an app that is not active reaches here as a plain key, not as `cancelOperation`.
        if Int(event.keyCode) == FilesKeyCode.escape, !hasMarkedText() {
            doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            return
        }
        if !togglesOption(event) { super.keyDown(with: event) }
    }

    /// A shortcut with ⌘ or ⌃, as Settings › Keymap may give an option, comes here, not to `keyDown`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        togglesOption(event) || super.performKeyEquivalent(with: event)
    }

    private func togglesOption(_ event: NSEvent) -> Bool {
        // A press that finishes a dead key belongs to the input method.
        guard window?.firstResponder === self, !hasMarkedText() else { return false }
        return field?.toggleOption(pressedBy: event) == true
    }
}
