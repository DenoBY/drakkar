import AppKit
import DrakkarCore

/// Sizes of the inline rename field: field 24 tall, hint row in mono 11, `gap: 4px`.
enum RenameFieldMetrics {
    static let fieldHeight: CGFloat = DesignTokens.Space.s24
    static let hintHeight: CGFloat = DesignTokens.Space.s16
    static let gap: CGFloat = DesignTokens.Space.s4
}

/// A name turned into a field in place: ↵ saves, Esc cancels, its text selected on open.
///
/// Below the field: `↵ rename · Esc cancel` and an optional note, as on the workspace row.
package final class InlineRenameField: FlippedView {
    /// Runs with the trimmed new name on ↵; not called for an empty name unless the field ``allowsEmpty``.
    package var onCommit: ((String) -> Void)?
    /// Runs on Esc and on the cancel link; losing focus leaves the field open.
    package var onCancel: (() -> Void)?

    private let box: FieldBox
    private let hints = EditKeyHints(action: "rename")
    private let note: TextLabel?
    /// True for a name that can be emptied, such as a tab's, which gets its automatic one back.
    private let allowsEmpty: Bool
    private var finished = false

    /// Creates the field with `text` selected.
    ///
    /// - Parameters:
    ///   - text: The current name.
    ///   - placeholder: Muted text shown while the field is empty, such as the name an empty one stands for.
    ///   - note: A line under the hint, such as what the rename changes.
    ///   - font: Font of the name.
    ///   - allowsEmpty: True when ↵ on an empty field commits it.
    package init(
        text: String,
        placeholder: String = "",
        note: String? = nil,
        font: NSFont = DesignTokens.Text.bodyStrong.nsFont,
        allowsEmpty: Bool = false
    ) {
        self.allowsEmpty = allowsEmpty
        box = FieldBox(text: text, placeholder: placeholder, font: font, padding: DesignTokens.Space.s6)
        box.showsFocus = true
        self.note = note.map { TextLabel($0, style: DesignTokens.Text.caption, color: Theme.Color.textMuted).wraps() }
        super.init(frame: .zero)
        hints.onCommit = { [weak self] in self?.commit() }
        hints.onCancel = { [weak self] in self?.cancel() }
        box.field.delegate = self
        [box, hints].forEach(addSubview)
        if let note = self.note { addSubview(note) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Focuses the field and selects its text.
    package func beginEditing() {
        window?.makeFirstResponder(box.field)
        box.field.currentEditor()?.selectAll(nil)
    }

    /// Height for `width`: field, hint row, note.
    package func height(forWidth width: CGFloat) -> CGFloat {
        typealias Dims = RenameFieldMetrics
        var height = Dims.fieldHeight + Dims.gap + Dims.hintHeight
        if let note { height += Dims.gap + note.fittingHeight(width: width) }
        return height
    }

    override package func layout() {
        super.layout()
        typealias Dims = RenameFieldMetrics
        box.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Dims.fieldHeight)
        hints.frame = NSRect(
            x: 0,
            y: Dims.fieldHeight + Dims.gap,
            width: min(bounds.width, hints.fittingWidth),
            height: Dims.hintHeight
        )
        if let note {
            let top = Dims.fieldHeight + Dims.gap + Dims.hintHeight + Dims.gap
            note.frame = NSRect(x: 0, y: top, width: bounds.width, height: note.fittingHeight(width: bounds.width))
        }
    }

    private func commit() {
        let name = box.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty || allowsEmpty, !finished else { return }
        finished = true
        onCommit?(name)
    }

    private func cancel() {
        guard !finished else { return }
        finished = true
        onCancel?()
    }
}

extension InlineRenameField: NSTextFieldDelegate {
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancel()
            return true
        default:
            return false
        }
    }
}
