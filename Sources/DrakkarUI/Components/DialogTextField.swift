import AppKit
import DrakkarCore

/// A one-line text field in a dialog body: accent border, Return runs the dialog's default action,
/// Esc cancels it.
///
/// The field editor takes Return and Esc before the dialog sees them, so the field hands them on.
package final class DialogTextField: FlippedView, DialogBody, NSTextFieldDelegate {
    /// Runs on Return.
    package var onDefault: (() -> Void)?
    /// Runs on Esc.
    package var onCancel: (() -> Void)?

    private let box: FieldBox
    /// The field of the Flows dialogs of `Settings.dc.html`: as tall as a control.
    private static let height = CGFloat(DesignTokens.Size.control)

    /// Creates a field holding `text`, with `placeholder` while it is empty.
    package init(text: String, placeholder: String) {
        box = FieldBox(text: text, placeholder: placeholder, font: Typography.row)
        super.init(frame: .zero)
        box.showsFocus = true
        box.field.delegate = self
        addSubview(box)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// What is typed.
    package var text: String {
        box.field.stringValue
    }

    /// The view that takes the focus as the dialog opens.
    package var focusView: NSView {
        box.field
    }

    package func height(forWidth width: CGFloat) -> CGFloat {
        Self.height
    }

    override package func layout() {
        super.layout()
        box.frame = bounds
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onDefault?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }
}
