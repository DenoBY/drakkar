import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of a git error: the box of output `margin-top: 6px; padding: 6px 10px 4px`, Copy in its top right corner
/// `top: 2px; right: 6px` 24 tall with `padding: 0 4px`, the lines kept 48 clear of it; while folded, the row under
/// the lines `margin-top: 2px; padding-top: 3px` with no line over it; SwiftUI's ``ProblemOutput`` too.
enum GitErrorMetrics {
    static let boxGap: CGFloat = DesignTokens.Space.s6
    /// Between the red line and what to do under it.
    static let fixGap: CGFloat = DesignTokens.Space.s2
    static let boxPadding = NSEdgeInsets(
        top: DesignTokens.Space.s6,
        left: DesignTokens.Space.s10,
        bottom: DesignTokens.Space.s4,
        right: DesignTokens.Space.s10
    )
    static let copyTop: CGFloat = DesignTokens.Space.s2
    static let copyRight: CGFloat = DesignTokens.Space.s6
    static let copyHeight: CGFloat = DesignTokens.Space.s24
    static let copyPadding: CGFloat = DesignTokens.Space.s4
    /// How far the lines keep from the box's right edge inside its padding, clear of Copy.
    static let copyClearance = Scale.length(48)
    static let footerGap: CGFloat = DesignTokens.Space.s2
    static let footerRowTop: CGFloat = DesignTokens.Space.s3
    static let footerRow = CGFloat(DesignTokens.Text.small.lineHeight)
    static let footerHeight = footerRowTop + footerRow
    /// Between `N more lines` and Show all.
    static let moreGap: CGFloat = DesignTokens.Space.s10
    static let line = CGFloat(DesignTokens.Text.monoSmall.lineHeight)
    /// Lines shown until Show all.
    static let foldedLines = 8
}

/// A git command that failed: a red line on what failed, what to do under it when known and, when git printed more,
/// its output in a mono box with Copy in its top right corner, the first lines until Show all.
///
/// Output lines do not wrap; a long one ends in an ellipsis. The box never scrolls: Show all makes the
/// dialog's body taller.
final class GitErrorView: FlippedView, DialogBody {
    private let summary = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError).wraps()
    private let fix = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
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

    /// Creates the view of what `program` printed, as its Copy tells: git, or an agent's program.
    init(program: String = "git") {
        super.init(frame: .zero)
        for button in [toggle, copy] { button.textFont = DesignTokens.Text.small.nsFont }
        footer.addSubview(toggle)
        toggle.onPress = { [weak self] in self?.toggleLines() }
        copy.onPress = { [weak self] in self?.copyOutput() }
        copy.toolTip = "Copy all of \(program)'s output"
        footer.addSubview(more)
        box.addSubview(lines)
        box.addSubview(footer)
        box.addSubview(copy)
        addSubview(summary)
        addSubview(fix)
        addSubview(box)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `text` in red, `fix` under it when given, and `output` when git printed more than its one line.
    func show(_ text: String, fix: String = "", output: [String]) {
        summary.stringValue = text
        self.fix.stringValue = fix
        self.fix.isHidden = fix.isEmpty
        if output != self.output {
            self.output = output
            showsAll = false
        }
        box.isHidden = output.isEmpty
        footer.isHidden = !isFolded
        more.stringValue = "\(output.count - GitErrorMetrics.foldedLines) more lines"
        lines.needsDisplay = true
        needsLayout = true
    }

    /// True while git printed more lines than show, until Show all.
    private var isFolded: Bool {
        !showsAll && output.count > GitErrorMetrics.foldedLines
    }

    private var shownLines: Int {
        showsAll ? output.count : min(output.count, GitErrorMetrics.foldedLines)
    }

    private var boxHeight: CGFloat {
        let padding = GitErrorMetrics.boxPadding
        let footer = isFolded ? GitErrorMetrics.footerGap + GitErrorMetrics.footerHeight : 0
        return max(
            padding.top + CGFloat(shownLines) * GitErrorMetrics.line + footer + padding.bottom,
            GitErrorMetrics.copyTop * 2 + GitErrorMetrics.copyHeight
        )
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let text = textHeight(width: width)
        return output.isEmpty ? text : text + GitErrorMetrics.boxGap + boxHeight
    }

    /// The red line and what to do under it.
    private func textHeight(width: CGFloat) -> CGFloat {
        let line = summary.fittingHeight(width: width)
        return fix.isHidden ? line : line + GitErrorMetrics.fixGap + fix.fittingHeight(width: width)
    }

    override func layout() {
        super.layout()
        let line = summary.fittingHeight(width: bounds.width)
        summary.frame = NSRect(x: 0, y: 0, width: bounds.width, height: line)
        fix.frame = NSRect(
            x: 0,
            y: line + GitErrorMetrics.fixGap,
            width: bounds.width,
            height: fix.isHidden ? 0 : fix.fittingHeight(width: bounds.width)
        )
        let text = textHeight(width: bounds.width)
        box.frame = NSRect(x: 0, y: text + GitErrorMetrics.boxGap, width: bounds.width, height: boxHeight)
        let padding = GitErrorMetrics.boxPadding
        let inner = bounds.width - padding.left - padding.right
        let linesHeight = CGFloat(shownLines) * GitErrorMetrics.line
        lines.frame = NSRect(
            x: padding.left,
            y: padding.top,
            width: max(0, inner - GitErrorMetrics.copyClearance),
            height: linesHeight
        )
        let copyWidth = copy.intrinsicContentSize.width + GitErrorMetrics.copyPadding * 2
        copy.frame = NSRect(
            x: bounds.width - GitErrorMetrics.copyRight - copyWidth,
            y: GitErrorMetrics.copyTop,
            width: copyWidth,
            height: GitErrorMetrics.copyHeight
        )
        footer.frame = NSRect(
            x: padding.left,
            y: padding.top + linesHeight + GitErrorMetrics.footerGap,
            width: inner,
            height: GitErrorMetrics.footerHeight
        )
        let rowTop = GitErrorMetrics.footerRowTop
        let rowHeight = GitErrorMetrics.footerRow
        footer.place(more, x: 0, top: rowTop, height: rowHeight, width: more.fittingWidth)
        toggle.frame = NSRect(
            x: more.fittingWidth + GitErrorMetrics.moreGap,
            y: rowTop,
            width: toggle.intrinsicContentSize.width,
            height: rowHeight
        )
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
        show(summary.stringValue, fix: fix.stringValue, output: output)
        enclosingDialog?.bodyDidResize()
        superview?.needsLayout = true
    }

    private func copyOutput() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output.joined(separator: "\n"), forType: .string)
    }
}
