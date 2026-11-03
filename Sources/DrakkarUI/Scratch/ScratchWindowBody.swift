import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal

/// The body of the Scratch window: the agent's terminal, the empty terminal before it, or a message.
final class ScratchWindowBody: FlippedView {
    /// What the body shows.
    enum Shown {
        /// An empty terminal: nothing runs yet.
        case caret
        case terminal(TerminalView)
        /// The last screen of `terminal` over the strip of the agent that exited.
        case ended(TerminalView, kind: AgentKind, exit: PaneExit)
        /// A message in place of the terminal; `id` changes when the message does.
        case message(id: AnyHashable, make: () -> EmptyStateView)
    }

    let exitStrip = ScratchExitStrip()

    private let caret = Surface(background: Theme.Color.termForeground)
    private let scroller = TerminalScroller()
    private var messageView: EmptyStateView?
    private var messageID: AnyHashable?
    private weak var terminal: TerminalView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        caret.isHidden = true
        scroller.isHidden = true
        exitStrip.isHidden = true
        [caret, scroller, exitStrip].forEach(addSubview)
        scroller.onScrollToRow = { [weak self] row in self?.terminal?.scroll(toRow: row) }
        scroller.onWheel = { [weak self] event in self?.terminal?.scrollWheel(with: event) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The terminal on show, which takes the keyboard.
    var shownTerminal: TerminalView? {
        guard let terminal, terminal.superview === self else { return nil }
        return terminal
    }

    func show(_ shown: Shown) {
        var showsCaret = false
        var showsStrip = false
        switch shown {
        case .caret:
            showMessage(nil, make: nil)
            adopt(nil)
            showsCaret = true
        case .terminal(let view):
            showMessage(nil, make: nil)
            adopt(view)
        case .ended(let view, let kind, let exit):
            showMessage(nil, make: nil)
            adopt(view)
            exitStrip.show(exit, of: kind)
            showsStrip = true
        case .message(let id, let make):
            adopt(nil)
            showMessage(id, make: make)
        }
        caret.isHidden = !showsCaret
        exitStrip.isHidden = !showsStrip
        needsLayout = true
    }

    /// Takes `view` in as the terminal shown, or lets go of the one shown.
    private func adopt(_ view: TerminalView?) {
        if terminal !== view, let old = terminal, old.superview === self {
            terminal = nil
            old.removeFromSuperview()
        }
        terminal = view
        guard let view else {
            scroller.update(nil, byUser: false)
            return
        }
        guard view.superview !== self else { return }
        // Under the scroller.
        addSubview(view, positioned: .below, relativeTo: scroller)
        view.onScroll = { [weak self, weak view] byUser in
            guard let self, let view, self.terminal === view else { return }
            self.scroller.update(view.scrollbar, byUser: byUser)
        }
        scroller.update(view.scrollbar, byUser: false)
    }

    private func showMessage(_ id: AnyHashable?, make: (() -> EmptyStateView)?) {
        if messageID == id { return }
        messageView?.removeFromSuperview()
        messageView = nil
        messageID = id
        guard let make else { return }
        let view = make()
        addSubview(view)
        messageView = view
    }

    override func layout() {
        super.layout()
        typealias Dims = ScratchWindowMetrics
        caret.frame = NSRect(origin: NSPoint(x: Dims.caretX, y: Dims.caretY), size: Dims.caretSize)
        messageView?.frame = bounds
        let stripHeight = exitStrip.isHidden ? 0 : PaneMetrics.exitStripHeight
        let height = max(0, bounds.height - stripHeight)
        exitStrip.frame = NSRect(x: 0, y: height, width: bounds.width, height: stripHeight)
        let ownsTerminal = terminal?.superview === self
        scroller.isHidden = !ownsTerminal
        if ownsTerminal { terminal?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height) }
        let width = TerminalScrollerMetrics.width
        scroller.frame = NSRect(x: bounds.maxX - width, y: 0, width: width, height: height)
    }
}

/// The strip under the last screen of the agent that exited: New session and Resume.
final class ScratchExitStrip: Surface {
    /// Which of the strip's quieter parts fit, as it narrows.
    struct Fit: Equatable {
        var showsNote = true
        var showsDetail = true
        var showsKey = true

        /// What fits in `room`: the note goes first, then the code and time, then the key's hint.
        ///
        /// - Parameters:
        ///   - room: The width between the title and the buttons.
        ///   - note: The width the note takes.
        ///   - detail: The width the code and time take.
        ///   - key: The width the key's hint takes.
        init(room: CGFloat, note: CGFloat, detail: CGFloat, key: CGFloat) {
            var needed = note + detail + key
            if needed > room {
                showsNote = false
                needed -= note
            }
            if needed > room {
                showsDetail = false
                needed -= detail
            }
            if needed > room { showsKey = false }
        }
    }

    var onNew: (() -> Void)?
    var onResume: (() -> Void)?
    private let glyph = TextLabel("", font: Typography.glyph, color: Theme.Color.accent)
    private let title = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let detail = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let note = TextLabel(
        "Its last output is above.",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let key = KeyHintLine([KeyHint("↵", "new session")])
    private let resume = ChromeButton("Resume", style: .secondary)
    private let new = ChromeButton(ScratchStore.newSessionTitle, style: .primary)

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        new.onPress = { [weak self] in self?.onNew?() }
        resume.onPress = { [weak self] in self?.onResume?() }
        [glyph, title, detail, note, key, resume, new].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows how the agent exited; a code of 0 tells nothing, as it is often the code of the program's wrapper.
    func show(_ exit: PaneExit, of agent: AgentKind) {
        glyph.stringValue = agent.mark
        glyph.color = agent.markColor
        title.stringValue = "\(agent.name) exited"
        detail.stringValue =
            exit.code == 0 ? "" : "(code \(exit.code)) · \(exit.date.formatted(date: .omitted, time: .shortened))"
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s10 - PaneMetrics.stripSlack
        var x = DesignTokens.Space.s16
        for label in [glyph, title] {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + gap
        }
        var right = bounds.width - DesignTokens.Space.s12
        for button in [new, resume] {
            let width = button.intrinsicContentSize.width
            let buttonHeight = PaneMetrics.buttonHeight
            button.frame = NSRect(x: right - width, y: (height - buttonHeight) / 2, width: width, height: buttonHeight)
            right -= width + DesignTokens.Space.s10
        }
        let detailWidth = detail.stringValue.isEmpty ? 0 : detail.fittingWidth + gap
        let fit = Fit(
            room: right - x,
            note: note.fittingWidth + gap,
            detail: detailWidth,
            key: key.fittingWidth
        )
        detail.isHidden = !fit.showsDetail || detailWidth == 0
        if !detail.isHidden {
            place(detail, x: x, height: height, width: detailWidth - gap)
            x += detailWidth
        }
        note.isHidden = !fit.showsNote
        place(note, x: x, height: height, width: note.fittingWidth)
        key.isHidden = !fit.showsKey
        let keyWidth = key.fittingWidth
        place(key, x: right - keyWidth, height: height, width: keyWidth)
    }
}
