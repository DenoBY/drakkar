import AppKit
import DrakkarCore
import DrakkarModel

private enum NoteKey {
    static let escape: UInt16 = 53
}

/// A saved note below its line: `● text  ✎ ×`; a note on a range starts with its lines, `● L47–49 text`.
///
/// An outdated note has a ring for the dot and, above its text, `line changed` and the code it was
/// written on (``ChangedCodeView``).
package final class SavedNoteView: Surface {
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?
    /// Where the dot sits: the code column of the diff.
    var inset: CGFloat {
        didSet { needsLayout = true }
    }
    /// Room kept clear at the right end, past what lies over the diff's edge.
    var right: CGFloat {
        didSet { needsLayout = true }
    }
    let mark: NoteMarkView
    /// `line changed` and the quoted code of an outdated note, `nil` for a current one.
    package let changed: ChangedCodeView?
    private let text: TextLabel
    private let edit = ChromeButton(icon: .pencil, style: .toolbar)
    private let delete = ChromeButton(icon: .close, style: .toolbar)

    /// Creates the note.
    ///
    /// - Parameters:
    ///   - text: The note.
    ///   - lines: `L47–49` before the text of a current range note.
    ///   - outdated: The note when its code changed: the ring, the caption and the quote show.
    ///   - inset: Where the dot sits.
    ///   - right: Room kept clear at the right end.
    init(
        text: String,
        lines: String? = nil,
        outdated: LineNote? = nil,
        inset: CGFloat,
        right: CGFloat = ReviewMetrics.noteRight
    ) {
        self.inset = inset
        self.right = right
        self.text = TextLabel(text, style: DesignTokens.Text.body, color: Theme.Color.textPrimary).wraps()
        mark = NoteMarkView(outdated == nil ? .dot : .ring)
        changed = outdated.map(ChangedCodeView.init)
        if let lines, outdated == nil {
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
        [mark, self.text, edit, delete].forEach(addSubview)
        if let changed { addSubview(changed) }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        let buttons = ReviewMetrics.noteButton * 2 + DesignTokens.Space.s8 * 2
        let available = width - inset - mark.fittingWidth - DesignTokens.Space.s8 - buttons - right
        return max(ReviewMetrics.noteButton, min(ReviewMetrics.noteTextWidth, available))
    }

    /// The caption and the quote above the text, with the gap under them; 0 for a current note.
    private var changedHeight: CGFloat {
        changed.map { $0.fittingHeight + DesignTokens.Space.s4 } ?? 0
    }

    /// Height of the note at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        let content = changedHeight + text.fittingHeight(width: textWidth(width))
        return ReviewMetrics.noteTop + max(content, ReviewMetrics.noteButton) + ReviewMetrics.noteBottom
    }

    override package func layout() {
        super.layout()
        let top = ReviewMetrics.noteTop
        let content = bounds.height - top - ReviewMetrics.noteBottom
        var x = inset
        let width = textWidth(bounds.width)
        let textHeight = text.fittingHeight(width: width)
        if let changed {
            // The ring stands by the caption, the text under the quote.
            let stackTop = top + max(0, (content - changedHeight - textHeight) / 2)
            mark.frame = NSRect(x: x, y: stackTop, width: mark.fittingWidth, height: ReviewMetrics.noteLineHeight)
            x += mark.fittingWidth + DesignTokens.Space.s8
            changed.frame = NSRect(x: x, y: stackTop, width: width, height: changed.fittingHeight)
            text.frame = NSRect(x: x, y: stackTop + changedHeight, width: width, height: textHeight)
        } else {
            mark.frame = NSRect(x: x, y: top, width: mark.fittingWidth, height: content)
            x += mark.fittingWidth + DesignTokens.Space.s8
            text.frame = NSRect(x: x, y: top + (content - textHeight) / 2, width: width, height: textHeight)
        }
        x += width + DesignTokens.Space.s8
        let side = ReviewMetrics.noteButton
        edit.frame = NSRect(x: x, y: top + (content - side) / 2, width: side, height: side)
        delete.frame = NSRect(x: x + side + DesignTokens.Space.s8, y: edit.frame.minY, width: side, height: side)
    }
}

/// The commit a note is written on, as the note editor's caption names it.
struct NoteCommit: Equatable {
    /// The copy whose agent reads the note: `main`.
    var copy: String
    /// The commit's short hash.
    var hash: String
}

/// The note being written below its line: a growing text box, `✻ claude · line 53` (or
/// `lines 47–49` for a range; `✻ claude in main · line 17 of a41c9e2` on a commit), Cancel and Save.
///
/// Editing an outdated note keeps its ring, caption and quote above the box (``showChanged(_:)``).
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
    /// Room kept clear at the right end, past what lies over the diff's edge.
    var right: CGFloat {
        didSet { needsLayout = true }
    }
    /// What the note is on, as the caption says it: `line 53`, `lines 47–49`.
    var lines: String {
        didSet {
            guard lines != oldValue else { return }
            caption.attributedStringValue = Self.caption(agent: agent, lines: lines, commit: noteCommit)
            needsLayout = true
        }
    }
    private let agent: AgentKind?
    /// The commit a note on a commit is written on, and the copy whose agent reads it.
    private let noteCommit: NoteCommit?
    private let box = FieldSurface(background: Theme.Color.surfaceChrome)
    private let textView = NSTextView()
    private let caption: TextLabel
    private let cancel = ChromeButton("Cancel", style: .plain)
    private let save = ChromeButton("Save", style: .primary)
    private var lastHeight: CGFloat = 0
    private let mark = NoteMarkView(.ring)
    /// `line changed` and the quoted code of the outdated note being edited.
    private(set) var changed: ChangedCodeView?

    /// Creates an editor.
    ///
    /// - Parameters:
    ///   - text: Text of the note being edited, empty for a new one.
    ///   - agent: Who reads it, such as claude; `nil` for your own branch without an agent.
    ///   - lines: What the note is on, as the caption says it: `line 53`, `lines 47–49`.
    ///   - commit: The commit a note on a commit is written on: the caption reads
    ///     `claude in main · line 17 of a41c9e2`.
    ///   - inset: Where the box starts.
    ///   - right: Room kept clear at the right end.
    init(
        text: String,
        agent: AgentKind?,
        lines: String,
        commit: NoteCommit? = nil,
        inset: CGFloat,
        right: CGFloat = ReviewMetrics.noteRight
    ) {
        self.inset = inset
        self.right = right
        self.agent = agent
        self.lines = lines
        self.noteCommit = commit
        let caption = RichText().label()
        caption.attributedStringValue = Self.caption(agent: agent, lines: lines, commit: commit)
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
        box.input = textView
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
        save.toolTip = "Save (↵) · new line (⇧↵)"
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

    private static func caption(agent: AgentKind?, lines: String, commit: NoteCommit?) -> NSAttributedString {
        let font = DesignTokens.Text.caption.resized(to: ReviewMetrics.editorCaption)
        let rich = RichText()
        if let agent {
            let reader = commit.map { "\(agent.name) in \($0.copy)" } ?? agent.name
            rich.add("\(agent.mark) ", font, agent.markColor).add("\(reader) · ", font, Theme.Color.textMuted)
        }
        rich.add(lines, font, Theme.Color.textMuted)
        guard let commit else { return rich.value }
        let mono = DesignTokens.Text.monoSmall.resized(to: ReviewMetrics.editorCaption)
        return rich.add(" of ", font, Theme.Color.textMuted).add(commit.hash, mono, Theme.Color.textMuted).value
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

    /// Shows the ring, caption and quote of an outdated note above the box, or takes them away.
    func showChanged(_ note: LineNote?) {
        changed?.removeFromSuperview()
        mark.removeFromSuperview()
        changed = note.map(ChangedCodeView.init)
        if let changed {
            addSubview(mark)
            addSubview(changed)
        }
        needsLayout = true
    }

    /// Where the box starts: under the caption of an outdated note, else at ``inset``.
    private var boxX: CGFloat {
        changed == nil ? inset : inset + mark.fittingWidth + DesignTokens.Space.s8
    }

    /// The caption and the quote above the box, with the gap under them; 0 for a current note.
    private var changedHeight: CGFloat {
        changed.map { $0.fittingHeight + DesignTokens.Space.s6 } ?? 0
    }

    private func boxWidth(_ width: CGFloat) -> CGFloat {
        let available = width - boxX - right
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
        return ReviewMetrics.noteTop + changedHeight + box + ReviewMetrics.noteBottom
    }

    override package func layout() {
        super.layout()
        let top = ReviewMetrics.noteTop
        let width = boxWidth(bounds.width)
        if let changed {
            mark.frame = NSRect(x: inset, y: top, width: mark.fittingWidth, height: ReviewMetrics.noteLineHeight)
            changed.frame = NSRect(x: boxX, y: top, width: width, height: changed.fittingHeight)
        }
        box.frame = NSRect(
            x: boxX,
            y: top + changedHeight,
            width: width,
            height: bounds.height - top - changedHeight - ReviewMetrics.noteBottom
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
