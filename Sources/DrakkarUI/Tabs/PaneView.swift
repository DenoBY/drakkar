import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal

/// Sizes of a pane: the header (`gap: 8px; padding: 0 12px`) and the exit and start strips
/// (`min-height: 44px`, buttons 28 tall).
enum PaneMetrics {
    /// The terminal icon of a shell's header: 12 points.
    static let shellIconSize: CGFloat = 12
    static let exitStripHeight = Scale.length(44)
    static let buttonHeight = Scale.length(28)
    /// Labels carry a little slack on the right; the gaps take it back.
    static let headerSlack: CGFloat = 4
    static let stripSlack: CGFloat = 2
    /// A dragged pane fades to 45 %.
    static let liftedAlpha: CGFloat = 0.45
}

/// What a pane's header shows: the agent's mark or the terminal icon, program name and folder.
struct PaneHeaderParts {
    var kind: AgentKind
    var name: String
    var path: String

    /// The mark before the name: the agent's mark in its colour, the muted terminal icon for a shell.
    func mark() -> NSView {
        kind.isAgent
            ? TextLabel(kind.mark, font: DesignTokens.Text.small.nsFont, color: kind.markColor)
            : IconView(.terminal, size: PaneMetrics.shellIconSize, color: Theme.Color.textMuted)
    }
}

/// What a pane's header does besides focusing the pane: its menu, and dragging the pane to a tab.
@MainActor
protocol PaneHeaderDelegate: AnyObject {
    /// A right click on the header at `point`, in window coordinates.
    func showMenu(for pane: PaneModel, at point: NSPoint)
    /// A press on the header: follows the mouse until it is released, dragging past a few points.
    func trackHeader(of pane: PaneModel, in view: PaneView, from event: NSEvent)
}

/// One pane of a tab: header, terminal, and Drakkar's strip after an agent exited or when the terminal
/// did not start.
///
/// A pane whose agent program is missing shows the "claude not found" message instead of a terminal.
package final class PaneView: Surface {
    let pane: PaneModel
    weak var delegate: PaneHeaderDelegate?
    private weak var project: ProjectStore?
    private weak var tab: TabModel?
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let header = PaneHeader()
    private let glyph = TextLabel("", font: DesignTokens.Text.small.nsFont, color: Theme.Color.accent)
    private let shellIcon = IconView(.terminal, size: PaneMetrics.shellIconSize, color: Theme.Color.textMuted)
    private let name = TextLabel("", font: DesignTokens.Text.small.nsFont, color: Theme.Color.textPrimary)
    private let path = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let status = StatusWordView(diameter: Metrics.dotSmall)
    private let content = FlippedView()
    private let exitStrip = ExitStrip()
    private let retiredStrip = RetiredStrip()
    private let startStrip = StartFailedStrip()
    private let setupStrip = SetupStrip()
    private var notFound: EmptyStateView?
    private weak var terminal: TerminalView?
    private let findCard = TerminalFindCard()
    private let scroller = TerminalScroller()
    private var loop: ObservationLoop?

    init(pane: PaneModel, tab: TabModel, project: ProjectStore, pool: TerminalPool, hooks: WindowHooks) {
        self.pane = pane
        self.tab = tab
        self.project = project
        self.pool = pool
        self.hooks = hooks
        super.init(background: Theme.Color.surfaceTerminal)
        header.addSubview(glyph)
        header.addSubview(shellIcon)
        header.addSubview(name)
        header.addSubview(path)
        header.addSubview(status)
        addSubview(header)
        addSubview(content)
        addSubview(exitStrip)
        addSubview(retiredStrip)
        addSubview(startStrip)
        addSubview(setupStrip)
        setupStrip.isHidden = true
        setupStrip.actions = makeSetupActions()
        header.onPress = { [weak self] event in
            guard let self else { return }
            if let delegate = self.delegate {
                delegate.trackHeader(of: self.pane, in: self, from: event)
            } else {
                self.focusTerminal()
            }
        }
        header.onMenu = { [weak self] point in
            guard let self else { return }
            self.focusTerminal()
            self.delegate?.showMenu(for: self.pane, at: point)
        }
        exitStrip.onRestart = { [weak self] in
            guard let self else { return }
            self.project?.restart(self.pane)
        }
        exitStrip.onShell = { [weak self] in
            guard let self else { return }
            self.project?.openShell(in: self.pane)
        }
        retiredStrip.onClose = { [weak self] in
            guard let self, let tab = self.tab else { return }
            self.project?.requestClose(tab, foregrounds: self.pool.foregrounds(in: [tab]))
        }
        retiredStrip.onResume = { [weak self] in
            guard let self, let project = self.project else { return }
            let pane = self.pane
            Task { await project.resumeRetired(pane) }
        }
        startStrip.onRetry = { [weak self] in self?.terminal?.retryStart() }
        setUpFind()
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The terminal inside, for focus.
    var terminalView: TerminalView? { terminal }

    /// The header in window coordinates, for the list that opens under it.
    var headerFrameInWindow: NSRect {
        header.convert(header.bounds, to: nil)
    }

    /// True while the header is dragged: the header lifts and the pane fades.
    var isLifted = false {
        didSet {
            header.background = isLifted ? Theme.Color.surfaceSelected : Theme.Color.surfaceSidebar
            alphaValue = isLifted ? PaneMetrics.liftedAlpha : 1
            updateFrameMark()
        }
    }

    /// The header's mark, name and path, for the copy that follows the mouse while dragging.
    var headerParts: PaneHeaderParts {
        PaneHeaderParts(kind: pane.kind, name: name.stringValue, path: path.stringValue)
    }

    /// Gives keyboard focus to the pane's terminal.
    func focusTerminal() {
        if let terminal { window?.makeFirstResponder(terminal) }
    }

    private var isFocused: Bool {
        guard let tab else { return false }
        return tab.focusedPane === pane
    }

    private func render() {
        // A pane that moved to another tab has a new view there, which owns the terminal now.
        guard let project, tab?.panes[pane.id] === pane else { return }
        let isAgent = pane.kind.isAgent
        glyph.isHidden = !isAgent
        glyph.stringValue = pane.kind.mark
        glyph.color = pane.kind.markColor
        shellIcon.isHidden = isAgent
        name.stringValue = isAgent ? pane.kind.name : Self.shellName(project.app?.settings.shell)
        name.color = isAgent ? Theme.Color.textPrimary : Theme.Color.textMuted
        path.stringValue = displayPath(in: project)
        let status = pane.displayStatus
        if pane.startFailure != nil, !isAgent {
            // Shells show no status otherwise; a pane where nothing runs says so either way.
            self.status.isHidden = false
            self.status.show(.idle, word: "not started", color: Theme.Color.textMuted)
        } else if isAgent {
            self.status.isHidden = false
            let wordColor = status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted
            self.status.show(status, word: pane.statusWord, color: wordColor)
        } else {
            self.status.isHidden = true
        }
        // The frame marks the focused split; a lone pane needs none (the 1pt inset stays, so nothing shifts).
        updateFrameMark()
        // A retired agent's strip stands in for the exit strip: its folder is gone, so it resumes elsewhere.
        exitStrip.isHidden = pane.exit == nil || pane.retirement != nil
        if let exit = pane.exit { exitStrip.show(exit, of: pane.kind) }
        retiredStrip.isHidden = pane.retirement == nil
        if let retirement = pane.retirement { retiredStrip.show(retirement) }
        startStrip.isHidden = pane.startFailure == nil
        if let failure = pane.startFailure { startStrip.show(failure) }
        let setup = tab.flatMap { project.setupStrip(in: $0) }.flatMap { $0.pane === pane ? $0.status : nil }
        setupStrip.isHidden = setup == nil
        if let setup { setupStrip.show(setup) }
        updateContent(project)
        needsLayout = true
    }

    /// While the pane is dragged the drop overlay's dashed frame stands in for this one.
    private func updateFrameMark() {
        border = isFocused && !isLifted && (tab?.orderedPanes.count ?? 0) > 1 ? Theme.Color.accent : nil
    }

    private func updateContent(_ project: ProjectStore) {
        if let missing = pane.agentMissing {
            terminal?.endSearch()
            terminal?.removeFromSuperview()
            terminal = nil
            showFind()
            scroller.update(nil, byUser: false)
            if notFound == nil {
                let view = makeNotFound(missing)
                content.addSubview(view)
                notFound = view
            }
            header.isHidden = (tab?.orderedPanes.count ?? 1) == 1
            return
        }
        header.isHidden = false
        notFound?.removeFromSuperview()
        notFound = nil
        guard let view = pool.terminal(for: pane, in: project) else { return }
        if terminal !== view {
            // The terminal of a process before Restart or Open shell here: its find goes with it.
            terminal?.endSearch()
            terminal?.removeFromSuperview()
            // Under the scroller and the find card.
            content.addSubview(view, positioned: .below, relativeTo: nil)
            terminal = view
            attach(view)
            // Terminals of background tabs come up too; only a shown pane may take the keyboard.
            if isFocused, window != nil, !isHiddenOrHasHiddenAncestor { window?.makeFirstResponder(view) }
        }
    }

    private func makeSetupActions() -> SetupStripActions {
        let path = { [weak self] in self?.tab?.workspacePath }
        return SetupStripActions(
            runSkipped: { [weak self] in
                guard let project = self?.project, let path = path() else { return }
                Task { await project.runSkippedSetup(in: path) }
            },
            runAgain: { [weak self] in
                guard let project = self?.project, let path = path() else { return }
                Task { await project.runFailedSetupAgain(in: path) }
            },
            startAnyway: { [weak self] in
                guard let path = path() else { return }
                self?.project?.startAgentDespiteSetup(in: path)
            },
            editSettings: { [weak self] in
                guard let self, let project = self.project else { return }
                // In a workspace of several repositories, the first project whose setup failed.
                var failed: String?
                if let path = path(), case .failed(let failure) = project.setupStatus(at: path) {
                    failed = failure.projects.first
                }
                let shown = failed.flatMap { name in project.members.first { $0.project.name == name } }
                self.hooks.openWorkspaceSettings?(shown ?? project)
            },
            showOutput: { [weak self] failure, command in
                guard let self, let window = self.window, let project = self.project, let path = path() else { return }
                let name = project.workspace(at: path)?.name ?? path.lastPathComponent
                RunSetupDialog.output(failure, of: command, workspace: name).show(in: window)
            },
            dismiss: { [weak self] in
                guard let path = path() else { return }
                self?.project?.dismissSetupStatus(at: path)
            },
            askAgent: { [weak self] in
                guard let project = self?.project else { return }
                SetupAssistant.ask(in: project)
            },
            askToFix: { [weak self] in
                guard let project = self?.project, let path = path() else { return }
                SetupAssistant.askToFix(in: project, workspace: path)
            },
            dontShowAgain: { [weak self] in self?.project?.dismissSharedDatabaseWarning() }
        )
    }

    private func makeNotFound(_ missing: AgentMissing) -> EmptyStateView {
        let kind = pane.kind
        let choose = ChromeButton("Choose \(kind.name)…", style: .primary) { [weak self] in self?.chooseAgent(kind) }
        let install = ChromeButton("How to install", style: .link) {
            if let url = kind.installGuide { NSWorkspace.shared.open(url) }
        }
        let settings = ChromeButton("Open Settings › Agents", style: .link) { [weak self] in
            self?.hooks.openSettings?("agents")
        }
        let detail =
            missing.configuredPath.map { "\($0) → not an executable" } ?? "\(missing.lookup) → nothing"
        return EmptyStateView(
            glyph: (kind.mark, kind.markColor),
            dot: .error,
            title: "\(kind.name) not found",
            message: "Drakkar looks in your login shell PATH. Install it, or choose where it is.",
            detail: detail,
            actions: [choose, install, settings]
        )
    }

    private func chooseAgent(_ kind: AgentKind) {
        guard let window, let app = project?.app else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the \(kind.name) program"
        panel.prompt = "Choose"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await app.useAgent(kind, at: url.path(percentEncoded: false)) }
        }
    }

    private func displayPath(in project: ProjectStore) -> String {
        StatusBarView.locationPath(of: pane.directory, root: project.project.root, name: project.project.name)
    }

    /// `zsh` for `/bin/zsh`; the login shell when Settings has none.
    static func shellName(_ path: String?) -> String {
        let shell = path ?? ProcessInfo.processInfo.environment["SHELL"] ?? "zsh"
        return (shell as NSString).lastPathComponent
    }

    override package func layout() {
        super.layout()
        let headerHeight = header.isHidden ? 0 : Metrics.paneHeaderHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        layoutHeader()
        // A pane whose terminal did not start has no process to exit, so the two strips share the bottom.
        let noStrip = exitStrip.isHidden && startStrip.isHidden && retiredStrip.isHidden
        let exitHeight: CGFloat = noStrip ? 0 : PaneMetrics.exitStripHeight
        let bottom = NSRect(x: 0, y: bounds.height - exitHeight, width: bounds.width, height: exitHeight)
        exitStrip.frame = bottom
        retiredStrip.frame = bottom
        startStrip.frame = bottom
        let setupHeight: CGFloat = setupStrip.isHidden ? 0 : SetupStrip.height
        setupStrip.frame = NSRect(
            x: 0,
            y: bounds.height - exitHeight - setupHeight,
            width: bounds.width,
            height: setupHeight
        )
        let stripHeight = exitHeight + setupHeight
        let inset: CGFloat = 1
        content.frame = NSRect(
            x: inset,
            y: headerHeight,
            width: bounds.width - inset * 2,
            height: max(0, bounds.height - headerHeight - stripHeight - inset)
        )
        if terminal?.superview === content { terminal?.frame = content.bounds }
        notFound?.frame = content.bounds
        layoutOverlays()
    }

    /// The scroller in the terminal's right padding, and the find card over the top right of the text.
    private func layoutOverlays() {
        let area = content.bounds
        let scrollerWidth = TerminalScrollerMetrics.width
        scroller.frame = NSRect(x: area.maxX - scrollerWidth, y: 0, width: scrollerWidth, height: area.height)
        typealias Dims = TerminalFindMetrics
        let width = findCard.width(fitting: area.width - Dims.trailing * 2)
        findCard.frame = NSRect(x: area.maxX - Dims.trailing - width, y: Dims.top, width: width, height: Dims.height)
    }

    private func layoutHeader() {
        let height = Metrics.paneHeaderHeight
        var x = DesignTokens.Space.s12
        if shellIcon.isHidden {
            let width = glyph.fittingWidth
            header.place(glyph, x: x, height: height, width: width)
            x += width + DesignTokens.Space.s8 - PaneMetrics.headerSlack
        } else {
            let side = PaneMetrics.shellIconSize
            shellIcon.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
            x += side + DesignTokens.Space.s8
        }
        let nameWidth = name.fittingWidth
        header.place(name, x: x, height: height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s8 - PaneMetrics.headerSlack
        let pathX = x + PaneMetrics.headerSlack
        var right = bounds.width - DesignTokens.Space.s12
        if !status.isHidden {
            let width = status.intrinsicContentSize.width
            status.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + DesignTokens.Space.s12
        }
        header.place(path, x: pathX, height: height, width: max(0, right - pathX))
    }

    override package func mouseDown(with event: NSEvent) {
        focusTerminal()
    }

    // MARK: - Find and the scroller

    private func setUpFind() {
        findCard.isHidden = true
        content.addSubview(scroller)
        content.addSubview(findCard)
        findCard.onQueryChange = { [weak self] query in self?.terminal?.setSearchNeedle(query) }
        findCard.onMove = { [weak self] direction in self?.terminal?.moveSearch(direction) }
        findCard.onClose = { [weak self] in self?.closeFind() }
        scroller.onScrollToRow = { [weak self] row in self?.terminal?.scroll(toRow: row) }
        scroller.onWheel = { [weak self] event in self?.terminal?.scrollWheel(with: event) }
    }

    /// Follows the find and the scrollback of the terminal this pane now shows.
    private func attach(_ view: TerminalView) {
        view.onSearchChange = { [weak self, weak view] in
            guard let self, self.terminal === view else { return }
            self.showFind()
        }
        view.onScroll = { [weak self, weak view] byUser in
            guard let self, let view, self.terminal === view else { return }
            self.scroller.update(view.scrollbar, byUser: byUser)
        }
        scroller.update(view.scrollbar, byUser: false)
        findCard.setQuery(view.search?.needle ?? "")
        showFind()
    }

    private func showFind() {
        let search = terminal?.search
        findCard.isHidden = search == nil
        // A match find jumps to lands below the card.
        terminal?.searchCover = search == nil ? 0 : TerminalFindMetrics.top + TerminalFindMetrics.height
        findCard.show(search)
        needsLayout = true
    }

    /// Edit › Find… (⌘F) in the terminal: opens find, a one-line selection becoming the query; while open,
    /// puts the keyboard in its field.
    @objc func findInFile(_ sender: Any?) {
        guard let terminal else { return }
        // Read before the field takes the keyboard: the terminal drops its selection when it loses it.
        let selection = terminal.singleLineSelection
        guard terminal.beginSearch() else { return }
        if let selection {
            findCard.setQuery(selection)
            terminal.setSearchNeedle(selection)
        }
        showFind()
        layoutSubtreeIfNeeded()
        findCard.focusField()
    }

    private func closeFind() {
        terminal?.endSearch()
        findCard.setQuery("")
        focusTerminal()
    }

    /// ⌘G and ⇧⌘G while find is open, from its field or the terminal; Esc from its field.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let terminal, terminal.search != nil else { return super.performKeyEquivalent(with: event) }
        let inField = findCard.hasFocus
        guard inField || window?.firstResponder === terminal,
            let key = TerminalFindKey(
                characters: event.shortcutCharacters,
                keyCode: event.keyCode,
                flags: event.modifierFlags,
                inField: inField
            )
        else { return super.performKeyEquivalent(with: event) }
        switch key {
        case .move(let direction): terminal.moveSearch(direction)
        case .close: closeFind()
        }
        return true
    }
}

/// The header of a pane: an open hand over it, since it drags the pane to a tab; a right click opens
/// the pane's menu.
private final class PaneHeader: Surface {
    var onPress: ((NSEvent) -> Void)?
    var onMenu: ((NSPoint) -> Void)?

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        onPress?(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event.locationInWindow)
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// The strip under an exited agent's last screen: Restart and Open shell here.
private final class ExitStrip: Surface {
    var onRestart: (() -> Void)?
    var onShell: (() -> Void)?
    private let glyph = TextLabel("", font: Typography.glyph, color: Theme.Color.accent)
    private let title = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let detail = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let note = TextLabel(
        "Its last output is above.",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let key = TextLabel("↵ restart", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let shell = ChromeButton("Open shell here", style: .secondary)
    private let restart = ChromeButton("Restart", style: .primary)

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        shell.onPress = { [weak self] in self?.onShell?() }
        restart.onPress = { [weak self] in self?.onRestart?() }
        [glyph, title, detail, note, key, shell, restart].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ exit: PaneExit, of agent: AgentKind) {
        glyph.stringValue = agent.mark
        glyph.color = agent.markColor
        title.stringValue = "\(agent.name) exited"
        let time = exit.date.formatted(date: .omitted, time: .shortened)
        detail.stringValue = "(code \(exit.code)) · \(time)"
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x = DesignTokens.Space.s16
        for label in [glyph, title, detail, note] {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + DesignTokens.Space.s10 - PaneMetrics.stripSlack
        }
        var right = bounds.width - DesignTokens.Space.s12
        for button in [restart, shell] {
            let width = button.intrinsicContentSize.width
            let buttonHeight = PaneMetrics.buttonHeight
            button.frame = NSRect(x: right - width, y: (height - buttonHeight) / 2, width: width, height: buttonHeight)
            right -= width + DesignTokens.Space.s10
        }
        let keyWidth = key.fittingWidth
        place(key, x: right - keyWidth, height: height, width: keyWidth)
        note.isHidden = x > right - keyWidth
    }
}

/// The strip under the last answer of an agent whose workspace was deleted, merged first or not: Resume
/// carries the conversation on in another folder, Close tab closes the tab.
private final class RetiredStrip: Surface {
    var onClose: (() -> Void)?
    var onResume: (() -> Void)?
    private let dot = StatusDotView(.done, diameter: Metrics.dotLarge)
    private let title = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let time = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let note = TextLabel(
        "Its last answer is above.",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let key = TextLabel("↵ resume", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let close = ChromeButton("Close tab", style: .secondary)
    private let resume = ChromeButton("Resume", style: .primary)

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        close.onPress = { [weak self] in self?.onClose?() }
        resume.onPress = { [weak self] in self?.onResume?() }
        [dot, title, time, note, key, close, resume].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ retirement: PaneRetirement) {
        // Green after a merge, the idle ring after a Delete without one.
        dot.style = retirement.mergedInto == nil ? .idle : .done
        title.stringValue = retirement.title
        time.stringValue = retirement.date.formatted(date: .omitted, time: .shortened)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x = DesignTokens.Space.s16
        let side = Metrics.dotLarge
        dot.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
        x += side + DesignTokens.Space.s10
        var right = bounds.width - DesignTokens.Space.s12
        for button in [resume, close] {
            let width = button.intrinsicContentSize.width
            let buttonHeight = PaneMetrics.buttonHeight
            button.frame = NSRect(x: right - width, y: (height - buttonHeight) / 2, width: width, height: buttonHeight)
            right -= width + DesignTokens.Space.s10
        }
        let keyWidth = key.fittingWidth
        place(key, x: right - keyWidth, height: height, width: keyWidth)
        for label in [title, time, note] {
            let labelWidth = label.fittingWidth
            place(label, x: x, height: height, width: labelWidth)
            x += labelWidth + DesignTokens.Space.s10 - PaneMetrics.stripSlack
        }
        note.isHidden = x > right - keyWidth
    }
}

/// The strip under a pane whose terminal libghostty refused: Retry tries again in place.
private final class StartFailedStrip: Surface {
    var onRetry: (() -> Void)?
    private let dot = StatusDotView(.error, diameter: Metrics.dotLarge)
    private let title = TextLabel(
        "Terminal didn’t start",
        style: DesignTokens.Text.bodyStrong,
        color: Theme.Color.textPrimary
    )
    private let time = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let key = TextLabel("↵ retry", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let retry = ChromeButton("Retry", style: .primary)

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        retry.onPress = { [weak self] in self?.onRetry?() }
        [dot, title, time, key, retry].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows when the last attempt failed.
    func show(_ failure: Date) {
        time.stringValue = failure.formatted(date: .omitted, time: .shortened)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x = DesignTokens.Space.s16
        let side = Metrics.dotLarge
        dot.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
        x += side + DesignTokens.Space.s10
        for label in [title, time] {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + DesignTokens.Space.s10 - PaneMetrics.stripSlack
        }
        let width = retry.intrinsicContentSize.width
        let buttonHeight = PaneMetrics.buttonHeight
        let right = bounds.width - DesignTokens.Space.s12 - width
        retry.frame = NSRect(x: right, y: (height - buttonHeight) / 2, width: width, height: buttonHeight)
        let keyWidth = key.fittingWidth
        place(key, x: right - DesignTokens.Space.s10 - keyWidth, height: height, width: keyWidth)
        key.isHidden = x > right - DesignTokens.Space.s10 - keyWidth
    }
}
