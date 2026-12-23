import AppKit
import DrakkarCore
import DrakkarState

/// A one-line text field in the form look whose text macOS checks for spelling: a backlog task's title.
///
/// 34 tall on the terminal surface; the border turns accent while editing and red when ``isInvalid``.
/// ↵ and Esc go to ``onReturn`` and ``onEscape``; Esc does so even while the app is not active.
package final class SpellingField: Surface, NSTextFieldDelegate {
    /// The text field inside.
    let field = NSTextField()
    /// Runs after each edit with the new text.
    var onChange: ((String) -> Void)?
    /// Runs on ↵.
    var onReturn: (() -> Void)?
    /// Runs on Esc.
    var onEscape: (() -> Void)?
    /// Red border, for a title that cannot be saved.
    var isInvalid = false {
        didSet { updateBorder() }
    }
    private var isEditing = false {
        didSet { updateBorder() }
    }

    init(placeholder: String = "", font: NSFont) {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        field.cell = SpellingFieldCell(textCell: "")
        field.font = font
        field.textColor = Theme.Color.textPrimary.nsColor
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: font]
        )
        field.delegate = self
        // The border turns accent as the field takes the keyboard, not with the first key typed.
        (field.cell as? SpellingFieldCell)?.editor.onFocus = { [weak self] focused in self?.isEditing = focused }
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The field's text.
    var text: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    /// Puts the cursor in the field, at the end of its text.
    func focus() {
        guard let window else { return }
        window.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        }
    }

    private func updateBorder() {
        border = isInvalid ? Theme.Color.statusError : (isEditing ? Theme.Color.accent : Theme.Color.borderControl)
    }

    override package func layout() {
        super.layout()
        let padding = DesignTokens.Space.s10
        let height = field.fittingSize.height
        field.frame = NSRect(
            x: padding,
            y: (bounds.height - height) / 2,
            width: bounds.width - padding * 2,
            height: height
        )
    }

    override package func mouseDown(with event: NSEvent) {
        focus()
    }

    // MARK: - NSTextFieldDelegate

    package func controlTextDidBeginEditing(_ notification: Notification) {
        isEditing = true
    }

    package func controlTextDidEndEditing(_ notification: Notification) {
        isEditing = false
    }

    package func controlTextDidChange(_ notification: Notification) {
        onChange?(field.stringValue)
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onReturn?()
            return onReturn != nil
        case #selector(NSResponder.cancelOperation(_:)):
            onEscape?()
            return onEscape != nil
        default:
            return false
        }
    }

    override package func isAccessibilityElement() -> Bool { false }
}

/// The cell of a ``SpellingField``: its own field editor, which checks spelling as the user types, so the
/// window's shared editor keeps its settings for the other fields.
private final class SpellingFieldCell: NSTextFieldCell {
    lazy var editor: BacklogTextView = {
        let editor = BacklogTextView()
        editor.isFieldEditor = true
        editor.isContinuousSpellCheckingEnabled = true
        editor.isAutomaticSpellingCorrectionEnabled = false
        return editor
    }()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor
    }
}

/// A text view whose Esc reaches its delegate as `cancelOperation` while the app is not active, and which
/// tells when it takes or leaves the keyboard.
final class BacklogTextView: NSTextView {
    /// Runs with true when the view takes the keyboard and false when it leaves it.
    var onFocus: ((Bool) -> Void)?
    /// Runs on ↵ in place of a line break, which ⇧↵ still makes; an input method finishing its text keeps its ↵.
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Esc becomes `cancelOperation` only in the active app.
        if event.keyCode == BacklogKey.escape, !NSApp.isActive {
            doCommand(by: #selector(cancelOperation(_:)))
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if let onReturn, [.carriageReturn, .enter].contains(event.specialKey), modifiers.isEmpty, !hasMarkedText() {
            onReturn()
            return
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocus?(false) }
        return resigned
    }
}

/// A multi-line text field in the form look whose text macOS checks for spelling: a task's description.
///
/// The border turns accent while editing; ``note`` stands muted in its bottom right corner, such as
/// `Markdown`; ``placeholder`` shows while it is empty.
package final class DescriptionField: Surface, NSTextViewDelegate {
    /// Runs after each edit with the new text.
    var onChange: ((String) -> Void)?
    /// Runs on Esc.
    var onEscape: (() -> Void)?
    var onReturn: (() -> Void)? {
        get { textView.onReturn }
        set { textView.onReturn = newValue }
    }
    private let scroll = ChromeScrollView()
    private let textView = BacklogTextView()
    private let noteLabel: TextLabel?
    private let placeholderLabel: TextLabel?
    private let insets: NSSize
    private let bottomRoom: CGFloat

    /// Creates the field.
    ///
    /// - Parameters:
    ///   - font: Font of the text: mono for the Markdown source.
    ///   - lineHeight: Height of a line of the text.
    ///   - note: Muted word in the bottom right corner.
    ///   - placeholder: Muted text while the field is empty.
    ///   - textColor: Colour of the text.
    ///   - placeholderColor: Colour of ``placeholder``.
    init(
        font: NSFont,
        lineHeight: CGFloat,
        note: String? = nil,
        placeholder: String? = nil,
        textColor: RGBA = Theme.Color.textBody,
        placeholderColor: RGBA = Theme.Color.textFaint
    ) {
        insets = BacklogMetrics.descriptionInsets
        bottomRoom = note == nil ? insets.height : BacklogMetrics.descriptionBottom
        noteLabel = note.map { TextLabel($0, style: DesignTokens.Text.caption, color: Theme.Color.textMuted) }
        placeholderLabel = placeholder.map { TextLabel($0, font: font, color: placeholderColor) }
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        textView.font = font
        textView.textColor = textColor.nsColor
        textView.insertionPointColor = Theme.Color.textPrimary.nsColor
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [
            .font: font, .foregroundColor: textColor.nsColor, .paragraphStyle: paragraph,
        ]
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        textView.onFocus = { [weak self] focused in
            self?.border = focused ? Theme.Color.accent : Theme.Color.borderControl
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerRoom = .always
        scroll.clipInsets = NSEdgeInsets(
            top: insets.height - borderWidth,
            left: insets.width - borderWidth,
            bottom: bottomRoom - scrollBottom,
            right: 0
        )
        scroll.documentView = textView
        addSubview(scroll)
        if let noteLabel { addSubview(noteLabel) }
        if let placeholderLabel { addSubview(placeholderLabel) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The field's text.
    var text: String {
        get { textView.string }
        set {
            textView.string = newValue
            placeholderLabel?.isHidden = !newValue.isEmpty
        }
    }

    /// The view that takes the keyboard.
    var editor: NSTextView { textView }

    /// The muted text while the field is empty; only for a field made with one.
    var placeholder: String {
        get { placeholderLabel?.stringValue ?? "" }
        set {
            guard placeholderLabel?.stringValue != newValue else { return }
            placeholderLabel?.stringValue = newValue
        }
    }

    /// Puts the cursor in the field, at the end of its text.
    func focus() {
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    override package func layout() {
        super.layout()
        // The scroller lies at the box's edge, inside its border; the clip view keeps the text at the padding.
        scroll.frame = NSRect(
            x: borderWidth,
            y: borderWidth,
            width: max(0, bounds.width - borderWidth * 2),
            height: max(0, bounds.height - borderWidth - scrollBottom)
        )
        let content = scroll.contentSize
        textView.minSize = NSSize(width: 0, height: content.height)
        textView.frame.size.width = content.width
        if let noteLabel {
            let size = noteLabel.fittingSize
            let inset = BacklogMetrics.noteInset
            noteLabel.frame = NSRect(
                x: bounds.width - inset.width - size.width,
                y: bounds.height - inset.height - size.height,
                width: size.width,
                height: size.height
            )
        }
        if let placeholderLabel {
            placeholderLabel.frame = NSRect(
                x: insets.width - 2,
                y: insets.height,
                width: content.width,
                height: placeholderLabel.fittingSize.height
            )
        }
    }

    override package func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(textView)
    }

    /// What the scroll view leaves at the bottom of the box: the note's row, which the scroller stays above.
    private var scrollBottom: CGFloat {
        noteLabel == nil ? borderWidth : bottomRoom
    }

    package func textDidChange(_ notification: Notification) {
        placeholderLabel?.isHidden = !textView.string.isEmpty
        onChange?(textView.string)
    }

    package func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), let onEscape else { return false }
        onEscape()
        return true
    }
}

/// Text to read and select with the mouse, such as a task's title.
///
/// A double click takes a word, ⌘A all of it and ⌘C the selected part, a text view's own. Leaving the keyboard takes
/// the selection off.
///
/// A text view and not a selectable `NSTextField`, which wraps differently once it has the keyboard and paints
/// the selection in the system's colour.
package final class SelectableText: NSTextView {
    /// Runs on Esc.
    var onEscape: (() -> Void)?
    /// Runs as the view takes the keyboard.
    var onFocus: (() -> Void)?
    private let textFont: NSFont
    private let color: RGBA
    /// The text views of TextKit 1 do not keep their storage alive.
    private let ownedStorage: NSTextStorage
    /// The text last shown: the storage swaps fonts for glyphs they lack, so it does not compare equal to it.
    private var shown = NSAttributedString()

    /// Creates the view; `font` and `color` are those of ``text``.
    init(font: NSFont, color: RGBA) {
        textFont = font
        self.color = color
        ownedStorage = NSTextStorage()
        let manager = NSLayoutManager()
        ownedStorage.addLayoutManager(manager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        // A text field's own padding: the text stays in line with the labels above and below it.
        container.lineFragmentPadding = 2
        manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        isRichText = false
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        writingToolsBehavior = .none
        selectedTextAttributes = [.backgroundColor: Theme.Color.termSelection.nsColor]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The text in the view's font and colour; setting the text it shows keeps the selection.
    package var text: String {
        get { string }
        set {
            show(NSAttributedString(string: newValue, attributes: [.font: textFont, .foregroundColor: color.nsColor]))
        }
    }

    /// Shows `text`, its own fonts and colours kept; the text it shows already keeps the selection.
    func show(_ text: NSAttributedString) {
        guard text != shown else { return }
        shown = text
        ownedStorage.setAttributedString(text)
    }

    /// The height of the text wrapped to `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        guard let manager = layoutManager, let container = textContainer else { return 0 }
        let tracked = container.size.width
        container.size.width = width
        manager.ensureLayout(for: container)
        let height = ceil(manager.usedRect(for: container).height)
        container.size.width = tracked
        return height
    }

    override package func keyDown(with event: NSEvent) {
        // Esc becomes `cancelOperation` only in the active app.
        if event.keyCode == BacklogKey.escape {
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }

    override package func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { setSelectedRange(NSRange(location: 0, length: 0)) }
        return resigned
    }

    override package func mouseMoved(with event: NSEvent) {
        // NSTextView sets the I-beam on every move, also under a menu or dialog on top.
        if receivesMouse(at: event.locationInWindow) { super.mouseMoved(with: event) }
    }

    override package func isAccessibilityElement() -> Bool { true }
    override package func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override package func accessibilityValue() -> String? { string }
}

/// A chip of a label or a project: mono 11 in a `border-control` frame, no fill.
package final class BacklogChip: Surface {
    private let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init(_ text: String = "", color: RGBA = Theme.Color.textMuted) {
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        label.stringValue = text
        label.color = color
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `text` in `color`.
    func show(_ text: String, color: RGBA) {
        if label.stringValue != text { label.stringValue = text }
        label.color = color
        needsLayout = true
    }

    var text: String { label.stringValue }

    override package var fittingSize: NSSize {
        NSSize(width: label.fittingWidth + BacklogMetrics.chipPadding * 2, height: BacklogMetrics.chipHeight)
    }

    override package func layout() {
        super.layout()
        place(label, x: BacklogMetrics.chipPadding, height: bounds.height, width: label.fittingWidth)
    }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A select of the card and the bar: `Status: Todo ▾`, 26 tall in a control border; a disabled one says why
/// in its tooltip.
package final class BacklogSelect: Surface {
    /// Runs on a click while enabled.
    var onPress: (() -> Void)?
    var isEnabled = true {
        didSet {
            showsPointingHand = isEnabled
            updateColors()
        }
    }
    /// Shows the title before the value; a narrow card shows the values alone.
    var showsCaption = true {
        didSet {
            caption.isHidden = !showsCaption
            needsLayout = true
        }
    }
    /// Lit while its menu is open.
    var isOpen = false {
        didSet { background = isOpen ? Theme.Color.surfaceSelected : nil }
    }
    private let caption: TextLabel
    private let value = TextLabel(
        "",
        font: DesignTokens.Text.smallStrong.nsFont,
        color: Theme.Color.textPrimary
    )
    private let chevron = IconView(.chevronDown, size: BacklogMetrics.chevron, color: Theme.Color.textMuted)
    private var valueColor = Theme.Color.textPrimary
    private var valueIsMono = false

    /// Creates a select; `title` names it before its value, empty for the value alone.
    init(title: String) {
        caption = TextLabel(
            title.isEmpty ? "" : "\(title):",
            style: DesignTokens.Text.small,
            color: Theme.Color.textBody
        )
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        value.lineBreakMode = .byTruncatingTail
        [caption, value, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `text` as the value, mono in `color` for a label.
    func show(_ text: String, color: RGBA = Theme.Color.textPrimary, mono: Bool = false) {
        valueColor = color
        if mono != valueIsMono {
            valueIsMono = mono
            value.font =
                mono
                ? DesignTokens.Text.monoLabel.nsFont
                : DesignTokens.Text.smallStrong.nsFont
        }
        if value.stringValue != text { value.stringValue = text }
        updateColors()
        needsLayout = true
    }

    private func updateColors() {
        caption.color = isEnabled ? Theme.Color.textBody : Theme.Color.textDisabled
        value.color = isEnabled ? valueColor : Theme.Color.textDisabled
        chevron.color = isEnabled ? Theme.Color.textMuted : Theme.Color.textDisabled
    }

    private var gap: CGFloat { DesignTokens.Space.s4 }

    override package var fittingSize: NSSize {
        let captionWidth = caption.isHidden || caption.stringValue.isEmpty ? 0 : caption.fittingWidth + gap
        let width = DesignTokens.Space.s8 * 2 + captionWidth + value.fittingWidth + gap + BacklogMetrics.chevron
        return NSSize(width: ceil(width), height: BacklogMetrics.headerControl)
    }

    override package func layout() {
        super.layout()
        var x = DesignTokens.Space.s8
        if !caption.isHidden, !caption.stringValue.isEmpty {
            place(caption, x: x, height: bounds.height, width: caption.fittingWidth)
            x += caption.fittingWidth + gap
        }
        // A narrow select shortens its value, never its chevron.
        let room = bounds.width - x - gap - BacklogMetrics.chevron - DesignTokens.Space.s8
        let valueWidth = max(0, min(value.fittingWidth, room))
        place(value, x: x, height: bounds.height, width: valueWidth)
        x += valueWidth + gap
        let size = BacklogMetrics.chevron
        chevron.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
    }

    override package func mouseDown(with event: NSEvent) {
        if isEnabled { onPress?() }
    }

    override package func isAccessibilityElement() -> Bool { true }
    override package func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
    override package func accessibilityLabel() -> String? {
        caption.stringValue.isEmpty ? value.stringValue : caption.stringValue
    }
    override package func accessibilityValue() -> Any? { value.stringValue }
    override package func isAccessibilityEnabled() -> Bool { isEnabled }

    override package func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }
}
