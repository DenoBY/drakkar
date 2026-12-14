import AppKit
import DrakkarCore

/// Sizes of the inline rename field: field 24 tall, hint row in mono 11, `gap: 4px`.
enum RenameFieldMetrics {
    static let fieldHeight: CGFloat = DesignTokens.Space.s24
    static let hintHeight: CGFloat = DesignTokens.Space.s16
    static let gap: CGFloat = DesignTokens.Space.s4
}

private enum EmptyStateMetrics {
    /// `width: 460px; max-width: 100%`, with room around it in narrow areas.
    static let contentWidth = Scale.length(460)
    static let sideRoom = Scale.length(48)
    /// Gaps under the glyph, title, message and detail: `gap: 8px`, `margin-top: 6px/10px`.
    static let glyphGap = Scale.length(14)
    static let titleHeight: CGFloat = DesignTokens.Space.s20
    static let textGap: CGFloat = DesignTokens.Space.s8
    static let detailGap = Scale.length(18)
    /// Gap between the actions: `gap: 8px 18px`.
    static let actionGap = Scale.length(18)
    /// The quiet line of an area still being read: icon 22, `gap: 10px`.
    static let loadingIcon: CGFloat = 22
    static let loadingGap: CGFloat = DesignTokens.Space.s10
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

/// A message in the middle of an empty area: glyph or icon, title with a status dot, text and actions.
///
/// Used for an agent's program not found and for areas with nothing to show yet; ``init(loading:icon:)`` is the
/// quiet line of an area still being read.
package final class EmptyStateView: FlippedView {
    private let glyph: TextLabel?
    private let icon: IconView?
    private let iconSide: CGFloat
    private let iconGap: CGFloat
    private let dot: StatusDotView?
    private let title: TextLabel
    private let titleHeight: CGFloat
    private let message: TextLabel?
    private let detail: TextLabel?
    private let actions: [NSView]
    /// The widest the text column gets; `nil` for the usual width.
    private let messageWidth: CGFloat?
    /// Whether the title, its dot and icon show: without them the message alone sits in the middle.
    package var showsTitle = true {
        didSet {
            guard showsTitle != oldValue else { return }
            title.isHidden = !showsTitle
            dot?.isHidden = !showsTitle
            icon?.isHidden = !showsTitle
            needsLayout = true
        }
    }

    private struct Block {
        let view: NSView
        let height: CGFloat
        let gap: CGFloat
    }

    /// Creates the message.
    ///
    /// - Parameters:
    ///   - glyph: Large glyph on top, such as `✻`, and its colour.
    ///   - icon: Grey icon on top, as on the empty Inbox.
    ///   - dot: Status dot before the title.
    ///   - title: The one-line headline.
    ///   - message: Explanation in body text.
    ///   - detail: A mono line, such as the command that was run.
    ///   - actions: Buttons and links in one row.
    ///   - messageColor: Colour of the message: muted in a narrow panel, where it is a hint.
    ///   - messageFont: Font of the message.
    ///   - messageWidth: The widest the text column gets, narrower than the usual one.
    package init(
        glyph: (String, RGBA)? = nil,
        icon: Icon? = nil,
        dot: DotStyle? = nil,
        title: String,
        message: String? = nil,
        detail: String? = nil,
        actions: [NSView] = [],
        messageColor: RGBA = Theme.Color.textBody,
        messageFont: NSFont = DesignTokens.Text.body.nsFont,
        messageWidth: CGFloat? = nil
    ) {
        self.glyph = glyph.map { TextLabel(marked: $0.0, font: Typography.bigGlyph, color: $0.1) }
        self.icon = icon.map { IconView($0, size: Metrics.emptyStateIcon, color: Theme.Color.borderControl) }
        iconSide = Metrics.emptyStateIcon
        iconGap = Metrics.emptyStateIconGap
        self.dot = dot.map { StatusDotView($0, diameter: Metrics.dotLarge) }
        self.title = TextLabel(title, style: DesignTokens.Text.title, color: Theme.Color.textPrimary)
        titleHeight = EmptyStateMetrics.titleHeight
        self.message = message.map { TextLabel($0, font: messageFont, color: messageColor).wraps() }
        self.messageWidth = messageWidth
        self.detail = detail.map {
            TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted).wraps()
        }
        self.actions = actions
        super.init(frame: .zero)
        [self.glyph, self.icon, self.dot, self.title, self.message, self.detail].compactMap(\.self).forEach(addSubview)
        actions.forEach(addSubview)
        self.message?.alignment = .center
        self.detail?.alignment = .center
    }

    /// Creates the quiet line of an area still being read, such as `Reading the transcript…`: `icon` over `title`,
    /// both muted, in body text — loading is no news.
    package init(loading title: String, icon: Icon) {
        glyph = nil
        self.icon = IconView(icon, size: EmptyStateMetrics.loadingIcon, color: Theme.Color.textMuted)
        iconSide = EmptyStateMetrics.loadingIcon
        iconGap = EmptyStateMetrics.loadingGap
        dot = nil
        self.title = TextLabel(title, style: DesignTokens.Text.body, color: Theme.Color.textMuted)
        titleHeight = CGFloat(DesignTokens.Text.body.lineHeight)
        message = nil
        detail = nil
        actions = []
        messageWidth = nil
        super.init(frame: .zero)
        [self.icon, self.title].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        typealias Dims = EmptyStateMetrics
        let width = min(messageWidth ?? Dims.contentWidth, bounds.width - Dims.sideRoom)
        let left = (bounds.width - width) / 2
        var blocks: [Block] = []
        if let glyph { blocks.append(Block(view: glyph, height: glyph.fittingSize.height, gap: Dims.glyphGap)) }
        if let icon, showsTitle { blocks.append(Block(view: icon, height: iconSide, gap: iconGap)) }
        if showsTitle { blocks.append(Block(view: title, height: titleHeight, gap: Dims.textGap)) }
        if let message {
            blocks.append(Block(view: message, height: message.fittingHeight(width: width), gap: Dims.textGap))
        }
        if let detail {
            blocks.append(Block(view: detail, height: detail.fittingHeight(width: width), gap: Dims.detailGap))
        }
        let actionsHeight: CGFloat = actions.isEmpty ? 0 : Metrics.dialogButtonHeight
        let trailingGap = actions.isEmpty ? blocks.last?.gap ?? 0 : 0
        let total = blocks.reduce(0) { $0 + $1.height + $1.gap } + actionsHeight - trailingGap
        var y = ((bounds.height - total) / 2).rounded()
        for block in blocks {
            let view = block.view
            let height = block.height
            let gap = block.gap
            if view === title {
                let titleWidth = title.fittingWidth
                let dotWidth: CGFloat = dot == nil ? 0 : Metrics.dotLarge + DesignTokens.Space.s8
                let x = (bounds.width - titleWidth - dotWidth) / 2
                dot?.frame = NSRect(
                    x: x,
                    y: y + (height - Metrics.dotLarge) / 2,
                    width: Metrics.dotLarge,
                    height: Metrics.dotLarge
                )
                title.frame = NSRect(x: x + dotWidth, y: y, width: titleWidth, height: height)
            } else if view === glyph {
                view.frame = NSRect(x: left, y: y, width: width, height: height)
                glyph?.alignment = .center
            } else if view === icon {
                view.frame = NSRect(x: ((bounds.width - height) / 2).rounded(), y: y, width: height, height: height)
            } else {
                view.frame = NSRect(x: left, y: y, width: width, height: height)
            }
            y += height + gap
        }
        let widths = actions.map { ($0 as? ChromeButton)?.intrinsicContentSize.width ?? $0.fittingSize.width }
        let gap = Dims.actionGap
        let rowWidth = widths.reduce(0, +) + gap * CGFloat(max(0, actions.count - 1))
        var x = (bounds.width - rowWidth) / 2
        for (action, actionWidth) in zip(actions, widths) {
            action.frame = NSRect(x: x, y: y, width: actionWidth, height: Metrics.dialogButtonHeight)
            x += actionWidth + gap
        }
    }
}
