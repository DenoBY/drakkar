import AppKit
import DrakkarCore

/// Sizes of the inline rename field: field 24 tall, hint row in mono 11, `gap: 4px`.
private enum RenameMetrics {
    static let fieldHeight = Scale.length(24)
    static let hintHeight = Scale.length(16)
    static let gap = Scale.length(4)
}

private enum EmptyStateMetrics {
    /// `width: 460px; max-width: 100%`, with room around it in narrow areas.
    static let contentWidth = Scale.length(460)
    static let sideRoom = Scale.length(48)
    /// Gaps under the glyph, title, message and detail: `gap: 8px`, `margin-top: 6px/10px`.
    static let glyphGap = Scale.length(14)
    static let titleHeight = Scale.length(20)
    static let textGap = Scale.length(8)
    static let detailGap = Scale.length(18)
    /// Gap between the actions: `gap: 8px 18px`.
    static let actionGap = Scale.length(18)
}

/// A name turned into a field in place: ↵ saves, Esc cancels, its text selected on open.
///
/// Below the field: `↵ rename · Esc cancel` and an optional note, as on the workspace row.
package final class InlineRenameField: FlippedView {
    /// Runs with the trimmed new name on ↵; not called for an empty name.
    package var onCommit: ((String) -> Void)?
    /// Runs on Esc and on the cancel link; losing focus leaves the field open.
    package var onCancel: (() -> Void)?

    private let box: FieldBox
    private let commitLink = ChromeButton("↵ rename", style: .link)
    private let separator = TextLabel("·", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let cancelLink = ChromeButton("Esc cancel", style: .link)
    private let note: TextLabel?
    private var finished = false

    /// Creates the field with `text` selected.
    ///
    /// - Parameters:
    ///   - text: The current name.
    ///   - note: A line under the hint, such as what the rename changes.
    ///   - font: Font of the name.
    package init(text: String, note: String? = nil, font: NSFont = DesignTokens.Text.bodyStrong.nsFont) {
        box = FieldBox(text: text, font: font, padding: DesignTokens.Space.s6)
        box.showsFocus = true
        self.note = note.map { TextLabel($0, style: DesignTokens.Text.caption, color: Theme.Color.textMuted).wraps() }
        super.init(frame: .zero)
        commitLink.textFont = DesignTokens.Text.monoSmall.nsFont
        cancelLink.textFont = DesignTokens.Text.monoSmall.nsFont
        cancelLink.textColor = Theme.Color.textMuted
        commitLink.onPress = { [weak self] in self?.commit() }
        cancelLink.onPress = { [weak self] in self?.cancel() }
        box.field.delegate = self
        [box, commitLink, separator, cancelLink].forEach(addSubview)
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
        typealias Dims = RenameMetrics
        var height = Dims.fieldHeight + Dims.gap + Dims.hintHeight
        if let note { height += Dims.gap + note.fittingHeight(width: width) }
        return height
    }

    override package func layout() {
        super.layout()
        typealias Dims = RenameMetrics
        box.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Dims.fieldHeight)
        var x: CGFloat = 0
        for view in [commitLink, separator, cancelLink] as [NSView] {
            let width = (view as? ChromeButton)?.intrinsicContentSize.width ?? (view as? TextLabel)?.fittingWidth ?? 0
            view.frame = NSRect(x: x, y: Dims.fieldHeight + Dims.gap, width: width, height: Dims.hintHeight)
            x += width + Dims.gap
        }
        if let note {
            let top = Dims.fieldHeight + Dims.gap + Dims.hintHeight + Dims.gap
            note.frame = NSRect(x: 0, y: top, width: bounds.width, height: note.fittingHeight(width: bounds.width))
        }
    }

    private func commit() {
        let name = box.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !finished else { return }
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

/// A message in the middle of an empty area: glyph, title with a status dot, text and actions.
///
/// Used for an agent's program not found and for areas with nothing to show yet.
package final class EmptyStateView: FlippedView {
    private let glyph: TextLabel?
    private let dot: StatusDotView?
    private let title: TextLabel
    private let message: TextLabel?
    private let detail: TextLabel?
    private let actions: [NSView]

    private struct Block {
        let view: NSView
        let height: CGFloat
        let gap: CGFloat
    }

    /// Creates the message.
    ///
    /// - Parameters:
    ///   - glyph: Large glyph on top, such as `✻`, and its colour.
    ///   - dot: Status dot before the title.
    ///   - title: The one-line headline.
    ///   - message: Explanation in body text.
    ///   - detail: A mono line, such as the command that was run.
    ///   - actions: Buttons and links in one row.
    package init(
        glyph: (String, RGBA)? = nil,
        dot: DotStyle? = nil,
        title: String,
        message: String? = nil,
        detail: String? = nil,
        actions: [NSView] = []
    ) {
        self.glyph = glyph.map { TextLabel($0.0, font: Typography.bigGlyph, color: $0.1) }
        self.dot = dot.map { StatusDotView($0, diameter: Metrics.dotLarge) }
        self.title = TextLabel(title, style: DesignTokens.Text.title, color: Theme.Color.textPrimary)
        self.message = message.map { TextLabel($0, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps() }
        self.detail = detail.map {
            TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted).wraps()
        }
        self.actions = actions
        super.init(frame: .zero)
        [self.glyph, self.dot, self.title, self.message, self.detail].compactMap(\.self).forEach(addSubview)
        actions.forEach(addSubview)
        self.message?.alignment = .center
        self.detail?.alignment = .center
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        typealias Dims = EmptyStateMetrics
        let width = min(Dims.contentWidth, bounds.width - Dims.sideRoom)
        let left = (bounds.width - width) / 2
        var blocks: [Block] = []
        if let glyph { blocks.append(Block(view: glyph, height: glyph.fittingSize.height, gap: Dims.glyphGap)) }
        blocks.append(Block(view: title, height: Dims.titleHeight, gap: Dims.textGap))
        if let message {
            blocks.append(Block(view: message, height: message.fittingHeight(width: width), gap: Dims.textGap))
        }
        if let detail {
            blocks.append(Block(view: detail, height: detail.fittingHeight(width: width), gap: Dims.detailGap))
        }
        let actionsHeight: CGFloat = actions.isEmpty ? 0 : Metrics.dialogButtonHeight
        let total = blocks.reduce(0) { $0 + $1.height + $1.gap } + actionsHeight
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
