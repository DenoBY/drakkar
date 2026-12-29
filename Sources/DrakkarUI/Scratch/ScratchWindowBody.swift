import AppKit
import DrakkarModel
import DrakkarState
import DrakkarTerminal

/// The body of the Scratch window: the agent's terminal, the empty terminal before it, or a message.
final class ScratchWindowBody: FlippedView {
    /// What the body shows.
    enum Shown {
        /// An empty terminal: nothing runs yet.
        case caret
        /// The agent's terminal, over the strip of the link to its server, if any: grey while it comes back by itself,
        /// else the one that asks for the update of this Mac's Drakkar.
        case terminal(TerminalView, link: ExitStrip.Shown? = nil)
        /// The last screen of `terminal` over the strip of the agent that exited.
        case ended(TerminalView, kind: AgentKind, exit: PaneExit)
        /// The last screen of `terminal` over the strip of a session that ended with its server.
        case lost(TerminalView, ExitStrip.Shown)
        /// A message in place of the terminal; `id` changes when the message does.
        case message(id: AnyHashable, make: () -> EmptyStateView)
    }

    let exitStrip = ExitStrip(.scratchExited)
    let lostStrip = ExitStrip(.scratchLost)
    let updateStrip = ExitStrip(.linkUpdate)
    private let linkStrip = ExitStrip(.linkQuiet)

    private let caret = Surface(background: Theme.Color.termForeground)
    private let scroller = TerminalScroller()
    private let cover = TerminalCoverView()
    private var messageView: EmptyStateView?
    private var messageID: AnyHashable?
    private weak var terminal: TerminalView?
    /// The strip under the terminal, if any.
    private var shownStrip: ExitStrip?

    override init(frame: NSRect) {
        super.init(frame: frame)
        caret.isHidden = true
        scroller.isHidden = true
        exitStrip.isHidden = true
        lostStrip.isHidden = true
        updateStrip.isHidden = true
        linkStrip.isHidden = true
        [caret, scroller, cover, exitStrip, lostStrip, updateStrip, linkStrip].forEach(addSubview)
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
        var strip: ExitStrip?
        if case .terminal = shown {} else { cover.show(nil) }
        switch shown {
        case .caret:
            showMessage(nil, make: nil)
            adopt(nil)
            showsCaret = true
        case .terminal(let view, let link):
            showMessage(nil, make: nil)
            adopt(view)
            if let link {
                let shown = link.isQuiet ? linkStrip : updateStrip
                shown.show(link)
                strip = shown
            }
        case .ended(let view, let kind, let exit):
            showMessage(nil, make: nil)
            adopt(view)
            exitStrip.show(.exited(exit, of: kind))
            strip = exitStrip
        case .lost(let view, let lost):
            showMessage(nil, make: nil)
            adopt(view)
            lostStrip.show(lost)
            strip = lostStrip
        case .message(let id, let make):
            adopt(nil)
            showMessage(id, make: make)
        }
        caret.isHidden = !showsCaret
        for view in [exitStrip, lostStrip, updateStrip, linkStrip] { view.isHidden = view !== strip }
        shownStrip = strip
        needsLayout = true
    }

    func showCover(of pane: PaneModel, in pool: TerminalPool) {
        cover.show(shownTerminal == nil ? nil : pool.cover(of: pane))
        cover.onPress = { [weak self, weak pool, weak pane] in
            guard let self, let pool, let pane else { return }
            window?.makeFirstResponder(shownTerminal)
            pool.takeBack(pane)
        }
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
        let stripHeight = shownStrip == nil ? 0 : PaneMetrics.exitStripHeight
        let height = max(0, bounds.height - stripHeight)
        shownStrip?.frame = NSRect(x: 0, y: height, width: bounds.width, height: stripHeight)
        let ownsTerminal = terminal?.superview === self
        scroller.isHidden = !ownsTerminal
        if ownsTerminal { terminal?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height) }
        let width = TerminalScrollerMetrics.width
        scroller.frame = NSRect(x: bounds.maxX - width, y: 0, width: width, height: height)
        cover.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
    }
}
