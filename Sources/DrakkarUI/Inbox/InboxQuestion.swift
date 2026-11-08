import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The answers to an agent's question in one frame, a row each; once answered, only the one picked, with a tick.
final class InboxOptionsBox: Surface {
    let rows: [InboxOptionRow]

    /// Creates the rows to pick from; `onPick` gets the one clicked.
    init(options: [InboxOption], onPick: @escaping (InboxOption) -> Void) {
        rows = options.map { option in InboxOptionRow(option: option, isAnswer: false) { onPick(option) } }
        super.init(border: Theme.Color.borderControl, cornerRadius: InboxMetrics.boxRadius)
        rows.forEach(addSubview)
    }

    /// Creates the frame of the answer given.
    init(answered option: InboxOption) {
        rows = [InboxOptionRow(option: option, isAnswer: true, onPick: nil)]
        super.init(border: Theme.Color.borderControl, cornerRadius: InboxMetrics.boxRadius)
        rows.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private typealias Dims = InboxQuestionMetrics

    func height(width: CGFloat) -> CGFloat {
        let inner = width - Dims.boxPadding * 2
        let rowsHeight = rows.reduce(0) { $0 + $1.height(width: inner) }
        return Dims.boxPadding * 2 + rowsHeight + Dims.rowGap * CGFloat(max(0, rows.count - 1))
    }

    override func layout() {
        super.layout()
        var y = Dims.boxPadding
        let inner = bounds.width - Dims.boxPadding * 2
        for row in rows {
            let height = row.height(width: inner)
            row.frame = NSRect(x: Dims.boxPadding, y: y, width: inner, height: height)
            y += height + Dims.rowGap
        }
    }
}

/// An answer to a question: its label and what picking it does; lit with `↵` under the pointer, or ticked once
/// picked.
final class InboxOptionRow: PressControl {
    private let name: TextLabel
    private let result: TextLabel?
    private let enter = TextLabel("↵", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
    private let tick: IconView?
    let isAnswer: Bool

    init(option: InboxOption, isAnswer: Bool, onPick: (() -> Void)?) {
        self.isAnswer = isAnswer
        name = TextLabel(option.label, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary).wraps()
        InboxLines.set(name, style: DesignTokens.Text.bodyStrong)
        result =
            option.outcome.isEmpty
            ? nil : TextLabel(option.outcome, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
        // `small` on a line of 16, as under a menu's item.
        if let result {
            let style = DesignTokens.Text.small
            result.attributedStringValue = InboxLines.set(
                result.attributedStringValue,
                height: InboxQuestionMetrics.resultLine,
                font: style.nsFont
            )
        }
        tick = isAnswer ? IconView(.check, size: InboxQuestionMetrics.tick, color: Theme.Color.statusDone) : nil
        super.init(frame: .zero)
        onPress = onPick
        enter.isHidden = true
        [name, enter].forEach(addSubview)
        if let result { addSubview(result) }
        if let tick { addSubview(tick) }
        setAccessibilityElement(true)
        setAccessibilityLabel(option.label)
        setAccessibilityValue(option.outcome)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private typealias Dims = InboxQuestionMetrics

    private var textX: CGFloat {
        Dims.rowSide - InboxPartMetrics.labelInset + (tick == nil ? 0 : Dims.tick + DesignTokens.Space.s8)
    }

    private func textWidth(in width: CGFloat) -> CGFloat {
        max(0, width - textX - Dims.rowSide - enter.fittingWidth - DesignTokens.Space.s8)
    }

    func height(width: CGFloat) -> CGFloat {
        let text = textWidth(in: width)
        return Dims.rowTop * 2 + name.fittingHeight(width: text) + (result?.fittingHeight(width: text) ?? 0)
    }

    private var isLit: Bool { hovering && !isAnswer }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        restyle()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        restyle()
    }

    private func restyle() {
        // text-muted does not read on the selected surface.
        result?.color = isLit ? Theme.Color.textBody : Theme.Color.textMuted
        enter.isHidden = !isLit
    }

    override func resetCursorRects() {
        if !isAnswer { super.resetCursorRects() }
    }

    override func mouseUp(with event: NSEvent) {
        if !isAnswer { super.mouseUp(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isLit else { return }
        Theme.Color.surfaceSelected.nsColor.setFill()
        let radius = DesignTokens.Radius.sm
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func layout() {
        super.layout()
        let text = textWidth(in: bounds.width)
        let nameHeight = name.fittingHeight(width: text)
        name.frame = NSRect(x: textX, y: Dims.rowTop, width: text, height: nameHeight)
        if let result {
            result.frame = NSRect(
                x: textX,
                y: Dims.rowTop + nameHeight,
                width: text,
                height: result.fittingHeight(width: text)
            )
        }
        if let tick {
            tick.frame = NSRect(
                x: Dims.rowSide,
                y: ((bounds.height - Dims.tick) / 2).rounded(),
                width: Dims.tick,
                height: Dims.tick
            )
        }
        let enterWidth = enter.fittingWidth
        place(enter, x: bounds.width - Dims.rowSide - enterWidth, height: bounds.height, width: enterWidth)
    }
}

enum InboxQuestionMetrics {
    /// The frame around the rows: `padding: 4px`, the rows 1 apart.
    static let boxPadding = DesignTokens.Space.s4
    static let rowGap: CGFloat = 1
    /// A row: `padding: 6px 10px`.
    static let rowTop = DesignTokens.Space.s6
    static let rowSide = DesignTokens.Space.s10
    static let tick: CGFloat = 14
    static let resultLine = Scale.length(16)
}
