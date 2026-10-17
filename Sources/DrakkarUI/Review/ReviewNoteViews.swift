import AppKit
import DrakkarCore

private enum NoteKey {
    static let escape: UInt16 = 53
}

/// A saved note below its line: `● text  ✎ ×`; a note on a range starts with its lines, `● L47–49 text`.
package final class SavedNoteView: Surface {
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?
    /// Where the dot sits: the code column of the diff.
    var inset: CGFloat {
        didSet { needsLayout = true }
    }
    private let dot = TextLabel("●", style: DesignTokens.Text.body, color: Theme.Color.accent)
    private let text: TextLabel
    private let edit = ChromeButton(icon: .pencil, style: .toolbar)
    private let delete = ChromeButton(icon: .close, style: .toolbar)

    init(text: String, lines: String? = nil, inset: CGFloat) {
        self.inset = inset
        self.text = TextLabel(text, style: DesignTokens.Text.body, color: Theme.Color.textPrimary).wraps()
        if let lines {
            let rich = RichText().add(lines + "  ", ReviewType.noteLines, Theme.Color.textMuted)
            rich.add(text, DesignTokens.Text.body.nsFont, Theme.Color.textPrimary)
            self.text.attributedStringValue = rich.value
        }
        super.init(background: Theme.Color.surfaceSidebar)
        edit.iconSize = ReviewMetrics.noteEditIcon
        edit.toolTip = "Edit note"
        edit.onPress = { [weak self] in self?.onEdit?() }
        delete.iconSize = ReviewMetrics.noteCloseIcon
        delete.toolTip = "Delete note"
        delete.onPress = { [weak self] in self?.onDelete?() }
        [dot, self.text, edit, delete].forEach(addSubview)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        let buttons = ReviewMetrics.noteButton * 2 + DesignTokens.Space.s8 * 2
        let available = width - inset - dot.fittingWidth - DesignTokens.Space.s8 - buttons - ReviewMetrics.noteRight
        return max(ReviewMetrics.noteButton, min(ReviewMetrics.noteTextWidth, available))
    }

    /// Height of the note at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        let textHeight = max(text.fittingHeight(width: textWidth(width)), ReviewMetrics.noteButton)
        return ReviewMetrics.noteTop + textHeight + ReviewMetrics.noteBottom
    }

    override package func layout() {
        super.layout()
        let top = ReviewMetrics.noteTop
        let content = bounds.height - top - ReviewMetrics.noteBottom
        var x = inset
        place(dot, x: x, top: top, height: content, width: dot.fittingWidth)
        x += dot.fittingWidth + DesignTokens.Space.s8
        let width = textWidth(bounds.width)
        let textHeight = text.fittingHeight(width: width)
        text.frame = NSRect(x: x, y: top + (content - textHeight) / 2, width: width, height: textHeight)
        x += width + DesignTokens.Space.s8
        let side = ReviewMetrics.noteButton
        edit.frame = NSRect(x: x, y: top + (content - side) / 2, width: side, height: side)
        delete.frame = NSRect(x: x + side + DesignTokens.Space.s8, y: edit.frame.minY, width: side, height: side)
    }
}

/// The note being written below its line: a growing text box, `✻ claude · line 53` (or
/// `lines 47–49` for a range), Cancel and Save.
///
/// Return saves, Shift-Return starts a new line, Esc cancels.
package final class NoteEditorView: Surface, NSTextViewDelegate {
    var onSave: ((String) -> Void)?
    var onCancel: (() -> Void)?
    /// Runs when the text needs another number of lines.
    var onResize: (() -> Void)?
    /// Runs after every edit of the text.
    var onTextChange: (() -> Void)?
    /// Where the box starts: the code column of the diff.
    var inset: CGFloat {
        didSet { needsLayout = true }
    }
    /// What the note is on, as the caption says it: `line 53`, `lines 47–49`.
    var lines: String {
        didSet {
            guard lines != oldValue else { return }
            caption.attributedStringValue = Self.caption(agent: agent, lines: lines)
            needsLayout = true
        }
    }
    private let agent: String?
    private let box = Surface(
        background: Theme.Color.surfaceChrome,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.sm
    )
    private let textView = NSTextView()
    private let caption: TextLabel
    private let cancel = ChromeButton("Cancel", style: .plain)
    private let save = ChromeButton("Save", style: .primary)
    private var lastHeight: CGFloat = 0

    /// Creates an editor.
    ///
    /// - Parameters:
    ///   - text: Text of the note being edited, empty for a new one.
    ///   - agent: Who reads it, such as `claude`; `nil` for your own branch without a claude.
    ///   - lines: What the note is on, as the caption says it: `line 53`, `lines 47–49`.
    ///   - inset: Where the box starts.
    init(text: String, agent: String?, lines: String, inset: CGFloat) {
        self.inset = inset
        self.agent = agent
        self.lines = lines
        let caption = RichText().label()
        caption.attributedStringValue = Self.caption(agent: agent, lines: lines)
        self.caption = caption
        super.init(background: Theme.Color.surfaceSidebar)
        textView.string = text
        textView.font = DesignTokens.Text.body.nsFont
        textView.textColor = Theme.Color.textPrimary.nsColor
        textView.insertionPointColor = Theme.Color.textPrimary.nsColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = false
        textView.delegate = self
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ReviewMetrics.editorLineHeight
        paragraph.maximumLineHeight = ReviewMetrics.editorLineHeight
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes[.paragraphStyle] = paragraph
        textView.textStorage?.addAttribute(
            .paragraphStyle,
            value: paragraph,
            range: NSRange(location: 0, length: (text as NSString).length)
        )
        textView.setAccessibilityLabel("Note on \(lines)")
        for button in [cancel, save] {
            button.textFont = DesignTokens.Text.small.nsFont
        }
        cancel.toolTip = "Cancel (Esc)"
        save.toolTip = "Save (Enter) · new line ⇧Enter"
        save.textFont = ReviewType.strong.withSize(DesignTokens.Text.small.size)
        cancel.onPress = { [weak self] in self?.onCancel?() }
        save.onPress = { [weak self] in self?.commit() }
        box.addSubview(textView)
        box.addSubview(caption)
        box.addSubview(cancel)
        box.addSubview(save)
        addSubview(box)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func caption(agent: String?, lines: String) -> NSAttributedString {
        let font = DesignTokens.Text.caption.resized(to: ReviewMetrics.editorCaption)
        let rich = RichText()
        if let agent {
            rich.add("✻ ", font, Theme.Color.accent).add("\(agent) · ", font, Theme.Color.textMuted)
        }
        return rich.add(lines, font, Theme.Color.textMuted).value
    }

    /// The text typed so far.
    var text: String {
        textView.string
    }

    /// Puts the cursor in the text.
    func focus() {
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    private func boxWidth(_ width: CGFloat) -> CGFloat {
        let available = width - inset - ReviewMetrics.noteRight
        return max(ReviewMetrics.noteTextWidth / 2, min(ReviewMetrics.noteTextWidth, available))
    }

    private func textHeight(boxWidth: CGFloat) -> CGFloat {
        let insets = ReviewMetrics.editorInsets
        let width = boxWidth - insets.left - insets.right
        let attributes: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.Text.body.nsFont, .paragraphStyle: textView.defaultParagraphStyle ?? .default,
        ]
        let text = textView.string.isEmpty ? " " : textView.string + (textView.string.hasSuffix("\n") ? " " : "")
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: attributes
        )
        let lines = max(1, (ceil(rect.height) / ReviewMetrics.editorLineHeight).rounded())
        return lines * ReviewMetrics.editorLineHeight
    }

    /// Height of the editor at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        let insets = ReviewMetrics.editorInsets
        let box =
            insets.top + ReviewMetrics.editorTextTop * 2 + textHeight(boxWidth: boxWidth(width))
            + ReviewMetrics.editorFooterGap + ReviewMetrics.editorButtonHeight + insets.bottom
        return ReviewMetrics.noteTop + box + ReviewMetrics.noteBottom
    }

    override package func layout() {
        super.layout()
        let top = ReviewMetrics.noteTop
        let width = boxWidth(bounds.width)
        box.frame = NSRect(
            x: inset,
            y: top,
            width: width,
            height: bounds.height - top - ReviewMetrics.noteBottom
        )
        let insets = ReviewMetrics.editorInsets
        let textHeight = textHeight(boxWidth: width)
        textView.frame = NSRect(
            x: insets.left,
            y: insets.top + ReviewMetrics.editorTextTop,
            width: width - insets.left - insets.right,
            height: textHeight
        )
        let footerY = textView.frame.maxY + ReviewMetrics.editorTextTop + ReviewMetrics.editorFooterGap
        let buttonHeight = ReviewMetrics.editorButtonHeight
        place(caption, x: insets.left, top: footerY, height: buttonHeight, width: caption.fittingWidth)
        let saveWidth = save.intrinsicContentSize.width
        save.frame = NSRect(
            x: width - insets.right - saveWidth,
            y: footerY,
            width: saveWidth,
            height: buttonHeight
        )
        let cancelWidth = cancel.intrinsicContentSize.width
        cancel.frame = NSRect(
            x: save.frame.minX - DesignTokens.Space.s6 - cancelWidth,
            y: footerY,
            width: cancelWidth,
            height: buttonHeight
        )
    }

    private func commit() {
        onSave?(textView.string)
    }

    package func textDidChange(_ notification: Notification) {
        onTextChange?()
        let height = height(forWidth: bounds.width)
        if height != lastHeight {
            lastHeight = height
            onResize?()
        }
    }

    package func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                commit()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    override package func keyDown(with event: NSEvent) {
        if event.keyCode == NoteKey.escape {
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }
}
