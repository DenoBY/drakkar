import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of a failure's card: the block of its reason, its buttons and its output.
enum InboxFailureMetrics {
    /// The block of the reason: `padding: 12px 16px`, 8 between what happened and what to do.
    static let reasonTop = DesignTokens.Space.s12
    static let reasonSide = DesignTokens.Space.s16
    static let reasonGap = DesignTokens.Space.s8
    /// The reason to the buttons, the buttons to the output.
    static let buttonsGap = DesignTokens.Space.s20
    static let outputGap = DesignTokens.Space.s28
    static let buttonsSpacing = DesignTokens.Space.s16
    /// The output's head to its lines; the lines' `padding: 8px 12px`.
    static let logGap = DesignTokens.Space.s8
    static let logTop = DesignTokens.Space.s8
    static let logSide = DesignTokens.Space.s12
    static let copyIcon: CGFloat = 13
}

/// Text with a link after its last word, as inline text would have it: on its last line while it fits, else on a
/// line of its own.
final class InboxLinkedText: FlippedView {
    let label: TextLabel
    /// The link, `nil` for text alone.
    let link: ChromeButton?
    /// A space of the text: the last word to the link.
    private let space: CGFloat

    /// Creates the text.
    ///
    /// - Parameters:
    ///   - text: What it says, in its fonts and colours.
    ///   - link: The words of the link, `nil` for none.
    ///   - font: The link's font, that of the text.
    ///   - onLink: Runs on the link.
    init(text: NSAttributedString, link: String?, font: NSFont, onLink: (() -> Void)? = nil) {
        let label = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        label.attributedStringValue = text
        self.label = label
        self.link = link.map { ChromeButton($0, style: .link, onPress: onLink) }
        self.link?.textFont = font
        space = ceil((" " as NSString).size(withAttributes: [.font: font]).width)
        super.init(frame: .zero)
        addSubview(label)
        if let button = self.link { addSubview(button) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The height of the text at `width`.
    func height(width: CGFloat) -> CGFloat {
        arrange(width: width, places: false)
    }

    override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, places: true)
    }

    private func arrange(width: CGFloat, places: Bool) -> CGFloat {
        let height = label.fittingHeight(width: width)
        if places { label.frame = NSRect(x: 0, y: 0, width: width, height: height) }
        guard let link else { return height }
        let line = label.fittingHeight(width: .greatestFiniteMagnitude)
        let linkWidth = link.intrinsicContentSize.width
        // The text's inset after its last letter and the link's before its first stand in the space.
        let gap = space - InboxPartMetrics.labelInset * 2
        let last = InboxTitleFlow.lastLineEnd(of: label.attributedStringValue, width: width)
        if last + gap + linkWidth <= width {
            if places { link.frame = NSRect(x: last + gap, y: height - line, width: linkWidth, height: line) }
            return height
        }
        if places {
            link.frame = NSRect(x: InboxPartMetrics.labelInset, y: height, width: linkWidth, height: line)
        }
        return height + line
    }
}

/// What went wrong with a run, on a red-tinted block with a red edge: the reason, then `What to do:` with the link
/// that tells more at its end.
final class InboxReasonBlock: Surface {
    private let edge = InboxLevelEdge(color: Theme.Color.statusError)
    private let reason: TextLabel
    /// `What to do: …`, `nil` when nothing helps but the next run.
    let whatToDo: InboxLinkedText?

    /// Creates the block.
    ///
    /// - Parameters:
    ///   - reason: What happened and why.
    ///   - whatToDo: What the person can do about it, `nil` for nothing.
    ///   - link: The page that tells more, at the end of `whatToDo`.
    init(reason: String, whatToDo: String?, link: RunFailureExplanation.Link?) {
        self.reason = TextLabel(reason, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        // Read as a page reads: `md-body`, 13 on lines of 22.
        InboxLines.set(self.reason, style: DesignTokens.Text.mdBody)
        self.whatToDo = whatToDo.map { words in
            let font = DesignTokens.Text.body.nsFont
            let text = NSMutableAttributedString(
                string: "What to do: ",
                attributes: [
                    .font: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask),
                    .foregroundColor: Theme.Color.textPrimary.nsColor,
                ]
            )
            text.append(
                NSAttributedString(
                    string: words,
                    attributes: [.font: font, .foregroundColor: Theme.Color.textBody.nsColor]
                )
            )
            let lined = InboxLines.set(text, height: DesignTokens.Text.mdBody.lineHeight, font: font)
            return InboxLinkedText(text: lined, link: link.map { "\($0.title) ↗" }, font: font) {
                if let url = link?.url { NSWorkspace.shared.open(url) }
            }
        }
        super.init(background: Theme.Color.statusErrorFill, cornerRadius: InboxMetrics.boxRadius)
        addSubview(self.reason)
        if let whatToDo = self.whatToDo { addSubview(whatToDo) }
        addSubview(edge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The reason, as shown.
    var reasonText: String { reason.stringValue }

    func height(width: CGFloat) -> CGFloat {
        arrange(width: width, places: false)
    }

    override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, places: true)
        edge.frame = NSRect(x: 0, y: 0, width: InboxPartMetrics.edgeWidth, height: bounds.height)
    }

    private func arrange(width: CGFloat, places: Bool) -> CGFloat {
        typealias Dims = InboxFailureMetrics
        // The labels' own inset stands in the padding: their letters start 16 in.
        let x = Dims.reasonSide - InboxPartMetrics.labelInset
        let inner = max(0, width - x * 2)
        var y = Dims.reasonTop
        let reasonHeight = reason.fittingHeight(width: inner)
        if places { reason.frame = NSRect(x: x, y: y, width: inner, height: reasonHeight) }
        y += reasonHeight
        if let whatToDo {
            y += Dims.reasonGap
            let height = whatToDo.height(width: inner)
            if places { whatToDo.frame = NSRect(x: x, y: y, width: inner, height: height) }
            y += height
        }
        return y + Dims.reasonTop
    }
}

/// The buttons under a failure's reason: `Run again` and, for a task whose setup waits, `Allow the setup`; while it
/// runs again, what comes of that beside them.
final class InboxFailureButtons: FlippedView {
    let buttons: [ChromeButton]
    private let note: TextLabel?

    init(buttons: [ChromeButton], note: String?) {
        self.buttons = buttons
        self.note = note.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted) }
        super.init(frame: .zero)
        buttons.forEach(addSubview)
        if let label = self.note { addSubview(label) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// What it says beside the buttons.
    var noteText: String? { note?.stringValue }

    var height: CGFloat { Metrics.dialogButtonHeight }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for button in buttons {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + InboxFailureMetrics.buttonsSpacing
        }
        if let note { place(note, x: x, height: bounds.height, width: max(0, bounds.width - x)) }
    }
}

/// What the failed run printed: `› Show output · 3 events` folded, open its lines as a person reads them, and
/// `Copy raw output` at the right for the output as it was.
final class InboxOutputBlock: FlippedView {
    let toggle: ChromeButton
    let copy = ChromeButton("Copy raw output", icon: .copy, style: .link)
    private let log = Surface(background: Theme.Color.surfaceChrome, cornerRadius: DesignTokens.Radius.sm)
    private let text: SelectableText
    private let count: Int

    /// Creates the block.
    ///
    /// - Parameters:
    ///   - lines: The output's lines as a person reads them.
    ///   - isOpen: The lines show.
    ///   - onEscape: Runs on Esc in the lines.
    init(lines: [RunOutputLine], isOpen: Bool, onEscape: @escaping () -> Void) {
        count = lines.count
        toggle = InboxDetailsButton.make()
        toggle.textFont = DesignTokens.Text.body.nsFont
        text = SelectableText(font: DesignTokens.Text.terminal.nsFont, color: Theme.Color.textTerminal)
        super.init(frame: .zero)
        text.show(Self.text(of: lines))
        text.onEscape = onEscape
        copy.textFont = DesignTokens.Text.body.nsFont
        copy.iconSize = InboxFailureMetrics.copyIcon
        copy.iconTitleGap = DesignTokens.Space.s4
        log.addSubview(text)
        [toggle, copy, log].forEach(addSubview)
        self.isOpen = isOpen
        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The lines show.
    var isOpen = false {
        didSet { if isOpen != oldValue { show() } }
    }

    /// The lines, as shown.
    var linesText: String { text.string }

    /// The lines with their fonts and colours, as shown.
    var shownLines: NSAttributedString { text.attributedString() }

    /// Returns the lines in the terminal's font and colour, the part of a line that tells an error in the colour of
    /// errors.
    static func text(of lines: [RunOutputLine]) -> NSAttributedString {
        let font = DesignTokens.Text.terminal.nsFont
        let text = NSMutableAttributedString(
            string: lines.map(\.text).joined(separator: "\n"),
            attributes: [.font: font, .foregroundColor: Theme.Color.textTerminal.nsColor]
        )
        var start = 0
        for line in lines {
            if let error = line.error {
                let range = NSRange(error, in: line.text)
                text.addAttribute(
                    .foregroundColor,
                    value: Theme.Color.statusError.nsColor,
                    range: NSRange(location: start + range.location, length: range.length)
                )
            }
            start += (line.text as NSString).length + 1
        }
        return text
    }

    private func show() {
        let events = count == 1 ? "1 event" : "\(count) events"
        toggle.title = (isOpen ? "Hide output" : "Show output") + " · " + events
        toggle.icon = isOpen ? .chevronDown : .chevronRight
        toggle.setAccessibilityExpanded(isOpen)
        copy.isHidden = !isOpen
        log.isHidden = !isOpen
        needsLayout = true
    }

    private typealias Dims = InboxFailureMetrics

    private func logHeight(width: CGFloat) -> CGFloat {
        Dims.logTop * 2 + text.height(forWidth: max(0, width - Dims.logSide * 2))
    }

    func height(width: CGFloat) -> CGFloat {
        let head = InboxPartMetrics.actionsHeight
        return isOpen ? head + Dims.logGap + logHeight(width: width) : head
    }

    override func layout() {
        super.layout()
        let head = InboxPartMetrics.actionsHeight
        toggle.frame = NSRect(x: 0, y: 0, width: toggle.intrinsicContentSize.width, height: head)
        let copyWidth = copy.intrinsicContentSize.width
        copy.frame = NSRect(x: bounds.width - copyWidth, y: 0, width: copyWidth, height: head)
        let logTop = head + Dims.logGap
        log.frame = NSRect(x: 0, y: logTop, width: bounds.width, height: logHeight(width: bounds.width))
        let inner = max(0, bounds.width - Dims.logSide * 2)
        text.frame = NSRect(x: Dims.logSide, y: Dims.logTop, width: inner, height: text.height(forWidth: inner))
    }
}

/// Why a task waits: `In queue`, `<automation> runs at most N tasks at once; this one starts when one of them
/// ends. Change limit`, then the tasks of that automation that run now, with how each is getting on.
final class InboxQueueBlock: Surface {
    private let ring = StatusDotView(.idle, diameter: Metrics.dotLarge)
    private let head = TextLabel("In queue", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    /// The limit and `Change limit`.
    let note: InboxLinkedText
    private let rows: [InboxRunningRow]

    /// Creates the block.
    ///
    /// - Parameters:
    ///   - automation: The automation's name.
    ///   - wait: Its limit and the tasks that hold its places.
    ///   - onChangeLimit: Runs on `Change limit`.
    init(automation: String, wait: InboxQueueWait, onChangeLimit: @escaping () -> Void) {
        let font = DesignTokens.Text.small.nsFont
        let text = InboxLines.set(
            NSAttributedString(
                string: Self.note(automation: automation, limit: wait.limit),
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            ),
            height: DesignTokens.Text.small.lineHeight,
            font: font
        )
        note = InboxLinkedText(text: text, link: "Change limit", font: font, onLink: onChangeLimit)
        rows = wait.running.map { InboxRunningRow(task: $0.task) }
        super.init(border: Theme.Color.borderControl, cornerRadius: InboxMetrics.boxRadius)
        [ring, head, note].forEach(addSubview)
        rows.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Returns why the task waits, such as `Morning logs runs at most 3 tasks at once; …`.
    static func note(automation: String, limit: Int) -> String {
        let tasks = limit == 1 ? "1 task" : "\(limit) tasks"
        return "\(automation) runs at most \(tasks) at once; this one starts when one of them ends."
    }

    /// What the rows of the running tasks say, top to bottom.
    var rowTexts: [String] { rows.map(\.text) }

    private typealias Dims = InboxQueueMetrics

    func height(width: CGFloat) -> CGFloat {
        arrange(width: width, places: false)
    }

    override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, places: true)
    }

    private func arrange(width: CGFloat, places: Bool) -> CGFloat {
        let line = Dims.line
        let left = Dims.side
        let inner = max(0, width - left * 2)
        var y = Dims.top
        if places {
            let side = Metrics.dotLarge
            ring.frame = NSRect(x: left, y: y + (line - side) / 2, width: side, height: side)
            let x = left + side + DesignTokens.Space.s8 - InboxPartMetrics.labelInset
            place(head, x: x, top: y, height: line, width: max(0, inner - x + left))
        }
        y += line + Dims.gap
        // The lines under the head start under its words.
        let indent = left + Dims.indent
        let indented = max(0, width - indent - left)
        let noteX = indent - InboxPartMetrics.labelInset
        let noteHeight = note.height(width: indented + InboxPartMetrics.labelInset)
        if places {
            note.frame = NSRect(x: noteX, y: y, width: indented + InboxPartMetrics.labelInset, height: noteHeight)
        }
        y += noteHeight
        for row in rows {
            y += Dims.gap
            if places { row.frame = NSRect(x: indent, y: y, width: indented, height: line) }
            y += line
        }
        return y + Dims.top
    }
}

enum InboxQueueMetrics {
    /// `padding: 12px 16px`, 8 between its lines, which are 18 high.
    static let top = DesignTokens.Space.s12
    static let side = DesignTokens.Space.s16
    static let gap = DesignTokens.Space.s8
    static let line = Scale.length(18)
    /// The lines under the head start 16 in, under its words.
    static let indent = DesignTokens.Space.s16
    static let dot: CGFloat = 6
    /// The text over the queue block: 20 under it.
    static let textGap = DesignTokens.Space.s20
}

/// A task of the automation that runs now: its dot, its title, and `Working in auto-export` at the right.
private final class InboxRunningRow: FlippedView {
    private let dot: StatusDotView
    private let title: TextLabel
    private let location: TextLabel

    init(task: InboxStartedTask) {
        let needsYou = task.status == .needsYou
        dot = StatusDotView(needsYou ? .waiting : .working, diameter: InboxQueueMetrics.dot)
        title = TextLabel(task.title, style: DesignTokens.Text.small, color: Theme.Color.textBody)
        let word = needsYou ? "Needs you" : "Working"
        location = TextLabel(
            task.workspace.map { "\(word) in \($0)" } ?? word,
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        super.init(frame: .zero)
        [dot, title, location].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var text: String { "\(title.stringValue) · \(location.stringValue)" }

    override func layout() {
        super.layout()
        let height = bounds.height
        let side = InboxQueueMetrics.dot
        dot.frame = NSRect(x: 0, y: (height - side) / 2, width: side, height: side)
        let locationWidth = min(location.fittingWidth, bounds.width / 2)
        place(location, x: bounds.width - locationWidth, height: height, width: locationWidth)
        // The dot's own 2 after it, then the gap.
        let x = side + DesignTokens.Space.s10 - InboxPartMetrics.labelInset
        place(title, x: x, height: height, width: max(0, bounds.width - locationWidth - DesignTokens.Space.s8 - x))
    }
}
