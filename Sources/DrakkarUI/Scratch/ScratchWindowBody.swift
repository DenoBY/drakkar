import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal

/// What the app says in place of the terminal when there is none to show.
struct ScratchMessage: Equatable {
    /// What a button under the message does.
    enum Action: Equatable {
        case tryAgain
        case openScratchSettings
        case openAgentSettings
        case howToInstall(AgentKind)

        var title: String {
            switch self {
            case .tryAgain: "Try again"
            case .openScratchSettings: "Open Settings › Scratch"
            case .openAgentSettings: "Open Settings › Agents"
            case .howToInstall: "How to install"
            }
        }
    }

    var title: String
    /// A muted line under the title.
    var note: String?
    /// The program's words, as they are, in a box under the title.
    var output: String?
    /// The first is the primary button, the others links.
    var actions: [Action] = []
}

/// The body of the Scratch window: the agent's terminal, the empty terminal before it, or a message.
final class ScratchWindowBody: FlippedView {
    /// What the body shows.
    enum Shown {
        /// An empty terminal: nothing runs yet.
        case caret
        case terminal(TerminalView)
        /// A message, over the last screen of `terminal` when there is one to read.
        case message(ScratchMessage, terminal: TerminalView?)
    }

    var onAction: ((ScratchMessage.Action) -> Void)?

    private let caret = Surface(background: Theme.Color.termForeground)
    private let lastScreenFrame = Surface(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.sm)
    private let scroller = TerminalScroller()
    private var messageView: ScratchMessageView?
    private weak var terminal: TerminalView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        lastScreenFrame.isHidden = true
        caret.isHidden = true
        scroller.isHidden = true
        [caret, lastScreenFrame, scroller].forEach(addSubview)
        scroller.onScrollToRow = { [weak self] row in self?.terminal?.scroll(toRow: row) }
        scroller.onWheel = { [weak self] event in self?.terminal?.scrollWheel(with: event) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The terminal that takes the keyboard: the running agent's, not one kept to read its last screen.
    var shownTerminal: TerminalView? {
        guard messageView == nil, let terminal, terminal.superview === self else { return nil }
        return terminal
    }

    func show(_ shown: Shown) {
        switch shown {
        case .caret:
            showMessage(nil)
            adopt(nil)
        case .terminal(let view):
            showMessage(nil)
            adopt(view)
        case .message(let message, let view):
            showMessage(message)
            adopt(view)
        }
        caret.isHidden = {
            if case .caret = shown { return false }
            return true
        }()
        needsLayout = true
    }

    /// Takes `view` in as the terminal shown, or lets go of the one shown; one that went to another window stays
    /// there.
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

    private func showMessage(_ message: ScratchMessage?) {
        if messageView?.message == message { return }
        messageView?.removeFromSuperview()
        messageView = nil
        guard let message else { return }
        let view = ScratchMessageView(message) { [weak self] action in self?.onAction?(action) }
        addSubview(view)
        messageView = view
    }

    override func layout() {
        super.layout()
        typealias Dims = ScratchWindowMetrics
        caret.frame = NSRect(origin: NSPoint(x: Dims.caretX, y: Dims.caretY), size: Dims.caretSize)
        let ownsTerminal = terminal?.superview === self
        scroller.isHidden = !ownsTerminal || messageView != nil
        lastScreenFrame.isHidden = messageView == nil || !ownsTerminal
        guard let messageView else {
            if ownsTerminal { terminal?.frame = bounds }
            let width = TerminalScrollerMetrics.width
            scroller.frame = NSRect(x: bounds.maxX - width, y: 0, width: width, height: bounds.height)
            return
        }
        let height = messageView.fittingHeight(width: bounds.width)
        guard ownsTerminal else {
            // Centred up and down when it has the body to itself.
            let top = ((bounds.height - height) / 2).rounded()
            messageView.frame = NSRect(x: 0, y: top, width: bounds.width, height: height)
            return
        }
        messageView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        lastScreenFrame.frame = NSRect(
            x: Dims.messageInsetX,
            y: height,
            width: max(0, bounds.width - Dims.messageInsetX * 2),
            height: max(0, bounds.height - height - Dims.messageInsetY)
        )
        let border = lastScreenFrame.borderWidth
        terminal?.frame = lastScreenFrame.frame.insetBy(dx: border, dy: border)
    }

    // Under a message the last screen is for reading: only the body takes clicks there.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if messageView != nil, let terminal, hit === terminal { return self }
        return hit
    }
}

/// A message of the Scratch window: a title, a line under it and what can be done about it.
final class ScratchMessageView: FlippedView {
    let message: ScratchMessage
    private let title: TextLabel
    private let note: TextLabel?
    private let box: Surface?
    private let output: TextLabel?
    private let buttons: [ChromeButton]

    init(_ message: ScratchMessage, run: @escaping (ScratchMessage.Action) -> Void) {
        typealias Dims = ScratchWindowMetrics
        self.message = message
        title = TextLabel(message.title, style: DesignTokens.Text.heading, color: Theme.Color.textPrimary)
        note = message.note.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps() }
        output = message.output.map {
            TextLabel($0, font: Dims.messageBoxFont, color: Theme.Color.termForeground).wraps()
        }
        box = message.output.map { _ in
            Surface(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.sm)
        }
        buttons = message.actions.enumerated().map { index, action in
            let button = ChromeButton(action.title, style: index == 0 ? .primary : .link) { run(action) }
            if index == 0 {
                button.leadingPadding = Dims.primaryPadding
            } else {
                button.textFont = DesignTokens.Text.small.nsFont
            }
            return button
        }
        super.init(frame: .zero)
        [title, note, box].compactMap(\.self).forEach(addSubview)
        if let output { box?.addSubview(output) }
        buttons.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func outputHeight(width: CGFloat) -> CGFloat {
        typealias Dims = ScratchWindowMetrics
        guard let output else { return 0 }
        return output.fittingHeight(width: width - Dims.messageBoxInsetX * 2 - 2) + Dims.messageBoxInsetY * 2 + 2
    }

    private func noteWidth(in width: CGFloat) -> CGFloat {
        min(ScratchWindowMetrics.messageNoteWidth, width)
    }

    /// The height of the message when it is `width` wide.
    func fittingHeight(width: CGFloat) -> CGFloat {
        typealias Dims = ScratchWindowMetrics
        let inner = max(0, width - Dims.messageInsetX * 2)
        var height = Dims.messageInsetY * 2 + DesignTokens.Text.heading.lineHeight
        if let note { height += Dims.messageGap + note.fittingHeight(width: noteWidth(in: inner)) }
        if box != nil { height += Dims.messageGap + outputHeight(width: inner) }
        if !buttons.isEmpty { height += Dims.messageGap + Dims.messageActionsExtraGap + Metrics.dialogButtonHeight }
        return height
    }

    override func layout() {
        super.layout()
        typealias Dims = ScratchWindowMetrics
        let inner = max(0, bounds.width - Dims.messageInsetX * 2)
        var y = Dims.messageInsetY
        let titleHeight = DesignTokens.Text.heading.lineHeight
        place(title, x: Dims.messageInsetX, top: y, height: titleHeight, width: inner)
        y += titleHeight
        if let note {
            let height = note.fittingHeight(width: noteWidth(in: inner))
            y += Dims.messageGap
            note.frame = NSRect(x: Dims.messageInsetX, y: y, width: noteWidth(in: inner), height: height)
            y += height
        }
        if let box, let output {
            let height = outputHeight(width: inner)
            y += Dims.messageGap
            box.frame = NSRect(x: Dims.messageInsetX, y: y, width: inner, height: height)
            output.frame = box.bounds.insetBy(dx: Dims.messageBoxInsetX + 1, dy: Dims.messageBoxInsetY + 1)
            y += height
        }
        y += Dims.messageGap + Dims.messageActionsExtraGap
        var x = Dims.messageInsetX
        for button in buttons {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: x, y: y, width: width, height: Metrics.dialogButtonHeight)
            x += width + Dims.actionGap
        }
    }
}
