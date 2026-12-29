import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTerminal

/// The real terminal on the right of the Inbox, in place of the card: the header of a pane with ×, over the body the
/// Scratch window has.
final class InboxTerminalPane: Surface {
    private let store: AppStore
    private let pool: TerminalPool
    private let hooks: WindowHooks
    /// × or Esc: the session goes on behind the card.
    var onBackToCard: ((UUID) -> Void)?
    private let header = Surface(background: Theme.Color.surfaceSidebar)
    private let mark = TextLabel("", font: DesignTokens.Text.small.nsFont, color: Theme.Color.accent)
    private let name = TextLabel("", font: DesignTokens.Text.small.nsFont, color: Theme.Color.textPrimary)
    private let path = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let status = StatusWordView(diameter: Metrics.dotSmall)
    private let back = ChromeButton(icon: .close, style: .icon)
    private let body = ScratchWindowBody()
    private var item: UUID?

    init(store: AppStore, pool: TerminalPool, hooks: WindowHooks) {
        self.store = store
        self.pool = pool
        self.hooks = hooks
        super.init(background: Theme.Color.surfaceTerminal)
        back.iconSize = InboxMetrics.terminalClose
        back.toolTip = "Back to the card (Esc). The session keeps running"
        back.onPress = { [weak self] in
            guard let self, let item else { return }
            onBackToCard?(item)
        }
        [mark, name, path, status, back].forEach(header.addSubview)
        addSubview(header)
        addSubview(body)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The terminal on show, which takes the keyboard.
    var shownTerminal: NSView? { body.shownTerminal }

    /// Shows the session of `id`.
    func show(_ pane: PaneModel, ofItem id: UUID) {
        item = id
        mark.showMark(of: pane.kind)
        name.stringValue = pane.kind.displayName
        path.stringValue = store.inboxPanes.shownFolder(of: pane)
        let session = pane.displayStatus
        status.show(
            session,
            word: pane.statusWord,
            color: session == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted
        )
        status.showsHalo = session == .working
        border = store.inboxPanes.focusedPane == pane.id ? Theme.Color.accent : nil
        showBody(of: pane, item: id)
        needsLayout = true
    }

    private func showBody(of pane: PaneModel, item id: UUID) {
        if let unready = pane.launch.unready {
            body.show(
                .message(id: unready) { [weak self] in
                    self?.unreadyMessage(pane, unready) ?? EmptyStateView(title: "")
                }
            )
        } else if pane.launch.failure != nil || (pane.command == nil && pane.status == .error) {
            body.show(
                .message(id: "didNotStart") { [weak store] in
                    EmptyStateView(
                        title: "\(pane.kind.displayName) didn't start",
                        message: "The terminal could not start, or Drakkar can't follow the agent's status.",
                        actions: [
                            ChromeButton("Try again", style: .primary) { [weak store] in
                                store?.inboxPanes.retry(id)
                            }
                        ]
                    )
                }
            )
        } else if let terminal = pool.inboxTerminal(for: pane) {
            terminal.takesKey = { [weak self] event in self?.takeEscape(event) ?? false }
            body.show(.terminal(terminal))
            body.showCover(of: pane, in: pool)
        } else {
            body.show(.caret)
        }
    }

    private func takeEscape(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.keyCode == BacklogKey.escape, modifiers.isEmpty, !event.isARepeat, let item,
            store.inboxPanes.escapeShowsCard(ofItem: item)
        else { return false }
        onBackToCard?(item)
        return true
    }

    private func unreadyMessage(_ pane: PaneModel, _ unready: AgentUnready) -> EmptyStateView {
        EmptyStateView.agentUnready(
            pane.kind,
            unready,
            actions: .withoutOther(for: pane.kind, app: store, hooks: hooks) { [weak self] in self?.window }
        )
    }

    /// Lets go of the terminal: the card takes this place.
    func letGo() {
        item = nil
        body.show(.caret)
    }

    override func layout() {
        super.layout()
        let height = Metrics.paneHeaderHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        body.frame = NSRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
        var x = DesignTokens.Space.s12
        let markWidth = mark.fittingWidth
        header.place(mark, x: x, height: height, width: markWidth)
        x += markWidth + DesignTokens.Space.s8 - PaneMetrics.headerSlack
        let nameWidth = name.fittingWidth
        header.place(name, x: x, height: height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s8 - PaneMetrics.headerSlack
        var right = bounds.width - DesignTokens.Space.s6
        let backSize = back.intrinsicContentSize
        back.frame = NSRect(
            x: right - backSize.width,
            y: (height - backSize.height) / 2,
            width: backSize.width,
            height: backSize.height
        )
        right -= backSize.width + DesignTokens.Space.s8
        let statusWidth = status.intrinsicContentSize.width
        status.frame = NSRect(x: right - statusWidth, y: 0, width: statusWidth, height: height)
        right -= statusWidth + DesignTokens.Space.s8
        header.place(path, x: x, height: height, width: max(0, right - x))
    }
}
