import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of a git error: the box of output `margin-top: 6px; padding: 6px 10px 4px`, its footer
/// `margin-top: 2px; border-top; padding-top: 2px`, a row 24 tall.
private enum GitErrorMetrics {
    static let boxGap = Scale.length(6)
    static let boxPadding = NSEdgeInsets(
        top: Scale.length(6),
        left: Scale.length(10),
        bottom: Scale.length(4),
        right: Scale.length(10)
    )
    static let footerGap = Scale.length(2)
    /// The divider and the padding under it.
    static let footerRowTop = Scale.length(3)
    static let footerRow = Scale.length(24)
    static let footerHeight = footerRowTop + footerRow
    static let line = CGFloat(DesignTokens.Text.monoSmall.lineHeight)
    /// Lines shown until Show all.
    static let foldedLines = 8
}

/// A git command that failed: a red line on what failed and, when git printed more, its output in a
/// mono box, the first lines until Show all, with Copy.
///
/// Output lines do not wrap; a long one ends in an ellipsis. The box never scrolls: Show all makes the
/// dialog's body taller.
final class GitErrorView: FlippedView, DialogBody {
    private let summary = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError).wraps()
    private let box = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderDivider,
        cornerRadius: DesignTokens.Radius.md
    )
    private lazy var lines = DrawingView { [weak self] dirty in self?.drawLines(in: dirty) }
    private let footer = Surface()
    private let more = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let toggle = ChromeButton("Show all", style: .link)
    private let copy = ChromeButton("Copy", style: .link)
    private var output: [String] = []
    private var showsAll = false

    init() {
        super.init(frame: .zero)
        footer.dividers = [.top]
        for button in [toggle, copy] {
            button.textFont = DesignTokens.Text.small.nsFont
            footer.addSubview(button)
        }
        toggle.onPress = { [weak self] in self?.toggleLines() }
        copy.onPress = { [weak self] in self?.copyOutput() }
        copy.toolTip = "Copy all of git's output"
        footer.addSubview(more)
        box.addSubview(lines)
        box.addSubview(footer)
        addSubview(summary)
        addSubview(box)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `text` in red and, under it, `output` when git printed more than its one line.
    func show(_ text: String, output: [String]) {
        summary.stringValue = text
        if output != self.output {
            self.output = output
            showsAll = false
        }
        box.isHidden = output.isEmpty
        let folds = output.count > GitErrorMetrics.foldedLines
        more.isHidden = !folds
        toggle.isHidden = !folds
        more.stringValue =
            showsAll ? GitText.count(output.count, "line") : "\(output.count - GitErrorMetrics.foldedLines) more lines"
        toggle.title = showsAll ? "Show fewer" : "Show all"
        lines.needsDisplay = true
        needsLayout = true
    }

    private var shownLines: Int {
        showsAll ? output.count : min(output.count, GitErrorMetrics.foldedLines)
    }

    private var boxHeight: CGFloat {
        let padding = GitErrorMetrics.boxPadding
        return padding.top + CGFloat(shownLines) * GitErrorMetrics.line + GitErrorMetrics.footerGap
            + GitErrorMetrics.footerHeight + padding.bottom
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let text = summary.fittingHeight(width: width)
        return output.isEmpty ? text : text + GitErrorMetrics.boxGap + boxHeight
    }

    override func layout() {
        super.layout()
        let text = summary.fittingHeight(width: bounds.width)
        summary.frame = NSRect(x: 0, y: 0, width: bounds.width, height: text)
        box.frame = NSRect(x: 0, y: text + GitErrorMetrics.boxGap, width: bounds.width, height: boxHeight)
        let padding = GitErrorMetrics.boxPadding
        let inner = bounds.width - padding.left - padding.right
        let linesHeight = CGFloat(shownLines) * GitErrorMetrics.line
        lines.frame = NSRect(x: padding.left, y: padding.top, width: inner, height: linesHeight)
        footer.frame = NSRect(
            x: padding.left,
            y: padding.top + linesHeight + GitErrorMetrics.footerGap,
            width: inner,
            height: GitErrorMetrics.footerHeight
        )
        let rowTop = GitErrorMetrics.footerRowTop
        let rowHeight = GitErrorMetrics.footerRow
        var x: CGFloat = 0
        if !more.isHidden {
            footer.place(more, x: x, top: rowTop, height: rowHeight, width: more.fittingWidth)
            x += more.fittingWidth + DesignTokens.Space.s12
            let width = toggle.intrinsicContentSize.width
            toggle.frame = NSRect(x: x, y: rowTop, width: width, height: rowHeight)
        }
        let copyWidth = copy.intrinsicContentSize.width
        copy.frame = NSRect(x: inner - copyWidth, y: rowTop, width: copyWidth, height: rowHeight)
    }

    private func drawLines(in dirty: NSRect) {
        let font = DesignTokens.Text.monoSmall.nsFont
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: Theme.Color.textTerminal.nsColor, .paragraphStyle: paragraph,
        ]
        let natural = ceil(font.ascender - font.descender)
        let height = GitErrorMetrics.line
        let first = max(0, Int(dirty.minY / height))
        let last = min(shownLines, Int(ceil(dirty.maxY / height)))
        guard first < last else { return }
        for index in first..<last {
            let rect = NSRect(
                x: 0,
                y: CGFloat(index) * height + (height - natural) / 2,
                width: lines.bounds.width,
                height: natural
            )
            (output[index] as NSString).draw(
                with: rect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attributes
            )
        }
    }

    private func toggleLines() {
        showsAll.toggle()
        show(summary.stringValue, output: output)
        enclosingDialog?.bodyDidResize()
        superview?.needsLayout = true
    }

    private func copyOutput() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output.joined(separator: "\n"), forType: .string)
    }
}
