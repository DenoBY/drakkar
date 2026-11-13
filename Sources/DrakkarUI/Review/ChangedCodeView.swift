import AppKit
import DrakkarCore
import DrakkarModel

/// The mark before a note's text: the accent dot, or a hollow ring of it while the note's code changed.
package final class NoteMarkView: FlippedView {
    private let dot = TextLabel("●", style: DesignTokens.Text.body, color: Theme.Color.accent)
    private let ring = StatusDotView(.idle, diameter: Metrics.dotLarge)

    /// The mark shown.
    var mark: NoteMark {
        didSet {
            dot.isHidden = mark != .dot
            ring.isHidden = mark != .ring
        }
    }

    init(_ mark: NoteMark) {
        self.mark = mark
        super.init(frame: .zero)
        ring.ringColor = Theme.Color.accent
        dot.isHidden = mark != .dot
        ring.isHidden = mark != .ring
        addSubview(dot)
        addSubview(ring)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The width of the dot, which the ring takes too, so the text starts in the same place.
    var fittingWidth: CGFloat {
        dot.fittingWidth
    }

    override package func layout() {
        super.layout()
        place(dot, x: 0, height: bounds.height, width: bounds.width)
        let side = Metrics.dotLarge
        ring.frame = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }
}

/// Above the text or the editor of an outdated note: `line changed` (`lines changed` for a range) and,
/// quoted under a bar, the code the note was written on with its line numbers then.
package final class ChangedCodeView: FlippedView {
    /// `line changed`, or `lines changed`.
    package let caption: TextLabel
    /// The quoted lines: their numbers and their code, top to bottom.
    package private(set) var numbers: [TextLabel] = []
    package private(set) var code: [TextLabel] = []
    private let bar = Surface(background: Theme.Color.borderControl)
    private let numberWidth: CGFloat

    init(_ note: LineNote) {
        caption = TextLabel(note.changeWording, font: ReviewType.noteLines, color: Theme.Color.textMuted)
        let lines = note.writtenCode
        let font = ReviewType.mono12
        let widest = lines.compactMap(\.number).map { String($0).count }.max() ?? 0
        let digits = max(ReviewMetrics.quoteNumberDigits, widest)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        numberWidth = ceil(CGFloat(digits) * advance) + ReviewMetrics.quoteNumberSlack
        super.init(frame: .zero)
        addSubview(caption)
        guard !lines.isEmpty else { return }
        addSubview(bar)
        for line in lines {
            let number = TextLabel(line.number.map(String.init) ?? "", font: font, color: Theme.Color.textFaint)
            number.alignment = .right
            let text = TextLabel(line.text, font: font, color: Theme.Color.textMuted)
            numbers.append(number)
            code.append(text)
            addSubview(number)
            addSubview(text)
        }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The caption and the quote under it.
    var fittingHeight: CGFloat {
        let line = ReviewMetrics.noteLineHeight
        guard !code.isEmpty else { return line }
        return line + DesignTokens.Space.s4 + quoteHeight
    }

    private var quoteHeight: CGFloat {
        CGFloat(code.count) * ReviewMetrics.noteLineHeight + ReviewMetrics.quotePadding * 2
    }

    override package func layout() {
        super.layout()
        let line = ReviewMetrics.noteLineHeight
        place(caption, x: 0, height: line, width: min(caption.fittingWidth, bounds.width))
        guard !code.isEmpty else { return }
        let top = line + DesignTokens.Space.s4
        bar.frame = NSRect(x: 0, y: top, width: ReviewMetrics.quoteBar, height: quoteHeight)
        let numberX = ReviewMetrics.quoteBar + ReviewMetrics.quoteIndent
        let codeX = numberX + numberWidth + ReviewMetrics.quoteNumberGap
        for (index, (number, text)) in zip(numbers, code).enumerated() {
            let y = top + ReviewMetrics.quotePadding + CGFloat(index) * line
            place(number, x: numberX, top: y, height: line, width: numberWidth)
            place(text, x: codeX, top: y, height: line, width: max(0, bounds.width - codeX))
        }
    }
}
