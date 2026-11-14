import AppKit
import DrakkarCore

/// The box of an editable text in the form look: control border, accent while ``input`` has the keyboard,
/// red when ``isInvalid`` is set.
package class FieldSurface: Surface {
    /// The text field or text view whose keyboard focus the border shows.
    weak var input: NSView? {
        didSet { updateBorder() }
    }
    /// Red border, for a value that cannot be used; wins over the accent.
    package var isInvalid = false {
        didSet { updateBorder() }
    }
    /// Accent border whether or not ``input`` has the keyboard, as the inline rename field has while it is open.
    package var showsFocus = false {
        didSet { updateBorder() }
    }
    private var focusObservation: NSKeyValueObservation?

    /// Creates a box with the control border and small corners.
    init(background: RGBA = Theme.Color.surfaceTerminal) {
        super.init(background: background, border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.sm)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The window reports a new first responder on the main thread, as it changes it there.
        focusObservation = window?.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateBorder() }
        }
        updateBorder()
    }

    /// True while ``input`` has the keyboard and takes typing: a read-only text is not being edited.
    private var inputHasKeyboard: Bool {
        guard let responder = window?.firstResponder else { return false }
        switch input {
        case let field as NSTextField: return field.isEditable && field.currentEditor() === responder
        case let text as NSTextView: return text.isEditable && text === responder
        default: return false
        }
    }

    private func updateBorder() {
        border =
            if isInvalid {
                Theme.Color.statusError
            } else if showsFocus || inputHasKeyboard {
                Theme.Color.accent
            } else {
                Theme.Color.borderControl
            }
    }
}
