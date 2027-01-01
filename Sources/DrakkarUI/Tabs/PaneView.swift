import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTerminal

/// Sizes of a pane: the header (`gap: 8px; padding: 0 12px`) and the exit and start strips
/// (`min-height: 44px`, buttons 28 tall).
enum PaneMetrics {
    /// The terminal icon of a shell's header: 12 points.
    static let shellIconSize: CGFloat = 12
    static let exitStripHeight: CGFloat = DesignTokens.Size.s44
    static let buttonHeight: CGFloat = DesignTokens.Size.s28
    /// Labels carry a little slack on the right; the gaps take it back.
    static let headerSlack: CGFloat = 4
    static let stripSlack: CGFloat = 2
    /// A dragged pane fades to 45 %.
    static let liftedAlpha = CGFloat(DesignTokens.Opacity.lifted)
}

/// What a pane's header shows: the agent's mark or the terminal icon, program name and folder.
struct PaneHeaderParts {
    var kind: AgentKind
    var name: String
    var path: String

    /// The mark before the name: the agent's mark in its colour, the muted terminal icon for a shell.
    func mark() -> NSView {
        kind.isAgent
            ? TextLabel(mark: kind, font: DesignTokens.Text.small.nsFont)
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
/// A pane whose agent program is missing shows the "… not found" message instead of a terminal.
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
    private let status = PaneView.makeStatus()
    /// The round trip to the pane's server, before the status; none on this Mac and while the link is down.
    private let roundTrip = RoundTripWatch()
    private let content = FlippedView()
    private let exitStrip = ExitStrip(.paneExited)
    private let startStrip = ExitStrip(.startFailed)
    /// A server's agent that did not start: why, as the server told, with Retry and the way to fix it.
    private let serverStartStrips: [ExitStrip.Kind: ExitStrip] = [
        .serverStartFailed: ExitStrip(.serverStartFailed), .serverSetUp: ExitStrip(.serverSetUp),
    ]
    /// How the pane reaches its agent on a server, when not plainly: one strip of each kind, at most one shown.
    private let linkStrips: [ExitStrip.Kind: ExitStrip] = [
        .linkLost: ExitStrip(.linkLost), .linkSignIn: ExitStrip(.linkSignIn), .linkUpdate: ExitStrip(.linkUpdate),
        .linkQuiet: ExitStrip(.linkQuiet),
    ]
    private let setupStrip = SetupStrip()
    /// What the running agent works without: one strip of each kind, at most one shown, over a live terminal.
    private let cautionStrips: [ExitStrip.Kind: ExitStrip] = [
        .hooksRefused: ExitStrip(.hooksRefused), .flowRefused: ExitStrip(.flowRefused),
    ]
    private var unreadyMessage: (shown: UnreadyShown, view: EmptyStateView)?

    private struct UnreadyShown: Equatable {
        var agent: AgentKind
        var reason: AgentUnready
        var choices: [AgentKind]
    }
    private weak var terminal: TerminalView?
    private let findCard = TerminalFindCard()
    private let scroller = TerminalScroller()
    private let cover = TerminalCoverView()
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
        header.addSubview(roundTrip.label)
        header.addSubview(status)
        addSubview(header)
        addSubview(content)
        addSubview(exitStrip)
        addSubview(startStrip)
        serverStartStrips.values.forEach { strip in
            strip.isHidden = true
            strip.onPrimary = { [weak self] in self?.fixServerStart() }
            strip.onSecondary = { [weak self] in
                guard let self else { return }
                self.project?.panePrograms.restart(self.pane)
            }
            addSubview(strip)
        }
        cautionStrips.values.forEach { strip in
            strip.isHidden = true
            strip.onPrimary = { [weak self] in
                guard let self else { return }
                self.project?.panePrograms.restartRunning(self.pane) { self.terminal?.hangUp() }
            }
            addSubview(strip)
        }
        linkStrips.values.forEach { strip in
            strip.isHidden = true
            addSubview(strip)
        }
        linkStrips[.linkLost]?.onSecondary = { [weak self] in
            guard let self else { return }
            self.project?.panePrograms.openShell(in: self.pane)
        }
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
        exitStrip.onPrimary = { [weak self] in
            guard let self else { return }
            self.project?.panePrograms.restart(self.pane)
        }
        exitStrip.onSecondary = { [weak self] in
            guard let self else { return }
            self.project?.panePrograms.openShell(in: self.pane)
        }
        startStrip.onPrimary = { [weak self] in self?.terminal?.retryStart() }
        setUpFind()
        roundTrip.onChange = { [weak self] in self?.needsLayout = true }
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
        glyph.showMark(of: pane.kind)
        shellIcon.isHidden = isAgent
        name.stringValue = isAgent ? pane.kind.displayName : Self.shellName(project.paneShell)
        name.color = isAgent ? Theme.Color.textPrimary : Theme.Color.textMuted
        path.stringValue = displayPath(in: project)
        let status = pane.displayStatus
        if pane.launch.failure != nil, !isAgent {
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
        // A session that ended with its server tells Lost in the link's strip instead.
        exitStrip.isHidden = pane.exit == nil || pane.launch.endedWithMachine != nil
        if let exit = pane.exit { exitStrip.show(.exited(exit, of: pane.kind, keepsSession: pane.hasTranscript)) }
        showStartFailure(in: project)
        showLink(in: project)
        showCaution()
        let setup = tab.flatMap { project.setups.setupStrip(in: $0) }.flatMap { $0.pane === pane ? $0.status : nil }
        setupStrip.isHidden = setup == nil
        if let setup { setupStrip.show(setup, mainAgent: project.mainAgent) }
        updateContent(project)
        updateCover()
        needsLayout = true
    }

    /// While the pane is dragged the drop overlay's dashed frame stands in for this one.
    private func updateFrameMark() {
        border = isFocused && !isLifted && (tab?.orderedPanes.count ?? 0) > 1 ? Theme.Color.accent : nil
    }

    private func updateContent(_ project: ProjectStore) {
        if let unready = pane.launch.unready {
            terminal?.endSearch()
            terminal?.removeFromSuperview()
            terminal = nil
            showFind()
            scroller.update(nil, byUser: false)
            let shown = UnreadyShown(agent: pane.kind, reason: unready, choices: project.agentChoices)
            if unreadyMessage?.shown != shown {
                unreadyMessage?.view.removeFromSuperview()
                let view = makeUnready(unready, in: project)
                content.addSubview(view)
                unreadyMessage = (shown, view)
            }
            header.isHidden = (tab?.orderedPanes.count ?? 1) == 1
            return
        }
        header.isHidden = false
        unreadyMessage?.view.removeFromSuperview()
        unreadyMessage = nil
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

    private func updateCover() {
        cover.show(terminal == nil ? nil : pool.cover(of: pane))
        if !cover.isHidden, findCard.hasFocus { focusTerminal() }
    }

    private func makeSetupActions() -> SetupStripActions {
        let path = { [weak self] in self?.tab?.workspacePath }
        return SetupStripActions(
            runSkipped: { [weak self] in
                guard let project = self?.project, let path = path() else { return }
                Task { await project.setups.runSkippedSetup(in: path) }
            },
            runAgain: { [weak self] in
                guard let project = self?.project, let path = path() else { return }
                Task { await project.setups.runFailedSetupAgain(in: path) }
            },
            startAnyway: { [weak self] in
                guard let path = path() else { return }
                self?.project?.setups.startAgentDespiteSetup(in: path)
            },
            editSettings: { [weak self] in
                guard let self, let project = self.project else { return }
                var firstFailedProject: String?
                if let path = path(), case .failed(let failure) = project.setups.status(at: path) {
                    firstFailedProject = failure.projects.first
                }
                let shown = firstFailedProject.flatMap { name in project.members.first { $0.project.name == name } }
                self.hooks.perform(.openWorkspaceSettings(shown ?? project))
            },
            showOutput: { [weak self] failure, command in
                guard let self, let window = self.window, let project = self.project, let path = path() else { return }
                let name = project.workspace(at: path)?.name ?? path.lastPathComponent
                RunSetupDialog.output(failure, of: command, workspace: name).show(in: window)
            },
            dismiss: { [weak self] in
                guard let path = path() else { return }
                self?.project?.setups.dismissSetupStatus(at: path)
            },
            askAgent: { [weak self] in
                guard let project = self?.project else { return }
                SetupAssistant.ask(in: project)
            },
            askToFix: { [weak self] in
                guard let project = self?.project, let path = path() else { return }
                SetupAssistant.askToFix(in: project, workspace: path)
            },
            dontShowAgain: { [weak self] in self?.project?.setups.dismissSharedDatabaseWarning() }
        )
    }

    private func makeUnready(_ unready: AgentUnready, in project: ProjectStore) -> EmptyStateView {
        let kind = pane.kind
        let other = project.agentChoices.first { $0 != kind }
        return EmptyStateView.agentUnready(
            kind,
            unready,
            actions: AgentUnreadyActions(
                choose: { [weak self] in
                    guard let self, let window, let app = self.project?.windowApp else { return }
                    AgentProgramPanel.ask(for: kind, over: window, app: app)
                },
                openSettings: { [weak self] in self?.hooks.perform(.openSettings(page: "agents")) },
                tryAgain: { [weak self] in
                    guard let app = self?.project?.windowApp else { return }
                    Task { await app.retryUnready(kind) }
                },
                run: { [weak self] in self?.hooks.perform(.remedy($0, kind)) },
                other: other.map { other in
                    (
                        other,
                        { [weak self] in
                            guard let self else { return }
                            self.project?.panePrograms.open(other, inPlaceOfUnready: pane)
                        }
                    )
                }
            )
        )
    }

    private func displayPath(in project: ProjectStore) -> String {
        StatusBarView.locationPath(
            of: pane.directory,
            root: project.project.root,
            name: project.project.name,
            home: project.machineHome
        )
    }

    /// `zsh` for `/bin/zsh`; the login shell when Settings has none.
    package static func shellName(_ path: String?) -> String {
        let shell = path ?? ProcessInfo.processInfo.environment["SHELL"] ?? "zsh"
        return (shell as NSString).lastPathComponent
    }

    override package func layout() {
        super.layout()
        let headerHeight = header.isHidden ? 0 : Metrics.paneHeaderHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        layoutHeader()
        // A pane whose terminal did not start has no process to exit, so the two strips share the bottom.
        let noStrip =
            exitStrip.isHidden && startStrip.isHidden
            && linkStrips.values.allSatisfy(\.isHidden) && serverStartStrips.values.allSatisfy(\.isHidden)
            && cautionStrips.values.allSatisfy(\.isHidden)
        let exitHeight: CGFloat = noStrip ? 0 : PaneMetrics.exitStripHeight
        let bottom = NSRect(x: 0, y: bounds.height - exitHeight, width: bounds.width, height: exitHeight)
        exitStrip.frame = bottom
        startStrip.frame = bottom
        serverStartStrips.values.forEach { $0.frame = bottom }
        linkStrips.values.forEach { $0.frame = bottom }
        cautionStrips.values.forEach { $0.frame = bottom }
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
        unreadyMessage?.view.frame = content.bounds
        layoutOverlays()
    }

    /// The scroller in the terminal's right padding, and the find card over the top right of the text.
    private func layoutOverlays() {
        let area = content.bounds
        let scrollerWidth = TerminalScrollerMetrics.width
        scroller.frame = NSRect(x: area.maxX - scrollerWidth, y: 0, width: scrollerWidth, height: area.height)
        typealias Dims = TerminalFindMetrics
        let width = findCard.width(fitting: area.width - Dims.trailing * 2)
        cover.frame = area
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
        // The folder shrinks to its ellipsis before the round trip goes.
        let trip = roundTrip.label
        if roundTrip.shown == nil {
            trip.isHidden = true
        } else {
            let width = trip.fittingWidth
            let minimum = min(path.fittingWidth, path.ellipsisWidth)
            trip.isHidden = !RoundTrip.fits(
                room: right - pathX,
                width: width + DesignTokens.Space.s12,
                minimum: minimum
            )
            if !trip.isHidden {
                header.place(trip, x: right - width, height: height, width: width)
                right -= width + DesignTokens.Space.s12
            }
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
        content.addSubview(cover)
        cover.onPress = { [weak self] in
            guard let self else { return }
            focusTerminal()
            pool.takeBack(pane)
        }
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
        guard let terminal, cover.isHidden else { return }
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

extension PaneView {
    /// The strip of a terminal that did not start: for a server's agent, why, with Retry and, when the setup installs
    /// what was missing, Set up….
    private func showStartFailure(in project: ProjectStore) {
        let failure = pane.launch.failure
        let server = failure == nil ? nil : pane.launch.serverFailure
        startStrip.isHidden = failure == nil || server != nil
        let kind: ExitStrip.Kind? =
            switch server {
            case nil: nil
            case .agentNotInstalled: .serverSetUp
            case .refused: .serverStartFailed
            }
        for (strip, view) in serverStartStrips { view.isHidden = strip != kind }
        guard let failure else { return }
        guard let server, let kind, let strip = serverStartStrips[kind] else {
            startStrip.show(.startFailed(at: failure))
            return
        }
        let machine = hooks.machines?.machineName(of: .branch(project.project.root.path)) ?? ""
        let reason =
            switch server {
            case .agentNotInstalled: "\(pane.kind.productName) isn't installed on \(machine)."
            case .refused(let words): "\(machine): \(words)"
            }
        strip.show(.startFailed(at: failure, because: reason))
        strip.toolTip = reason
    }

    private func showCaution() {
        let caution = pane.exit == nil && pane.launch.failure == nil && !pane.isInShell ? pane.launch.caution : nil
        for (kind, strip) in cautionStrips { strip.isHidden = caution.map(ExitStrip.Kind.init) != kind }
        guard let caution else { return }
        let shown = ExitStrip.Shown.caution(caution, of: pane.kind)
        let strip = cautionStrips[ExitStrip.Kind(caution)]
        strip?.show(shown)
        strip?.toolTip = shown.note
    }

    /// Set up… of a server whose agent's program is missing: its setup, at the install; Retry otherwise.
    private func fixServerStart() {
        guard let project else { return }
        guard pane.launch.serverFailure == .agentNotInstalled,
            let machine = hooks.machines?.machine(of: .branch(project.project.root.path))
        else {
            project.panePrograms.restart(pane)
            return
        }
        hooks.machines?.machines.perform(.installAgent(machine.name, pane.kind))
    }

    /// The header's status: a calm status says its word here too, as the header has the room the rows lack.
    static func makeStatus() -> StatusWordView {
        StatusWordView(diameter: Metrics.dotSmall, showsCalmWords: true)
    }

    /// Shows a link's red `word` in the header's `status` with the error dot: the agent's own dot beside it would
    /// say a second, contrary status.
    static func showLink(_ word: String, in status: StatusWordView) {
        status.show(DotStyle.error, word: word, color: Theme.Color.statusError)
    }

    /// `3 notes wait for dev-1`, `1 note waits for dev-1`.
    static func waitingWords(_ count: Int, for machine: String) -> String {
        plural(count, "note") + (count == 1 ? " waits" : " wait") + " for \(machine)"
    }

    /// When a server restarted, as the Lost strip says it: `03:12` today, `3 Sep 03:12` before.
    static func lostTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm"
        return formatter.string(from: date)
    }

    /// The strip of the pane's link to its server, the same for every copy of a server's place: a lost session, an
    /// expired sign-in, or the grey words of a link that comes back by itself; none on this Mac.
    fileprivate func showLink(in project: ProjectStore) {
        let marks = hooks.machines
        let path = tab.map { project.workspace(of: $0).path.path } ?? project.main.path.path
        let root = project.project.root.path
        let onServer = project.isServerPlace
        let machine = marks?.machine(ofCopy: path, place: root, onServer: onServer)
        var link = marks?.link(ofCopy: path, place: root, onServer: onServer, running: pane.kind)
        // The agent's own session ended with its server: Lost, whatever the server does now.
        if let ended = pane.launch.endedWithMachine, pane.exit != nil {
            link = .lost(at: Self.lostTime(ended))
        }
        roundTrip.follow(machine?.name, in: marks?.machines, link: link)
        let look = machine.flatMap { PaneLinkLook(link, on: $0.name, kind: pane.kind) }
        // An exit of its own comes first: the agent ended, whatever its machine does.
        let started = startStrip.isHidden && serverStartStrips.values.allSatisfy(\.isHidden)
        let shown = exitStrip.isHidden && started ? look : nil
        for (strip, view) in linkStrips {
            view.isHidden = strip != shown?.strip
        }
        guard let shown, let link, let machine, let strip = linkStrips[shown.strip] else { return }
        strip.show(shown.shown)
        // Review's notes Send gave the agent while its server does not answer wait here.
        let waiting = [.linkQuiet, .linkUpdate].contains(shown.strip) ? project.places.waitingNoteCount(in: pane) : 0
        strip.showWaiting(waiting > 0 ? Self.waitingWords(waiting, for: machine.name) : nil)
        strip.onCancelWaiting = { [weak self] in
            guard let self else { return }
            self.project?.places.cancelWaitingNotes(in: self.pane)
        }
        // A quiet link's words are the strip's alone: the header keeps the agent's status.
        if let word = shown.headerWord { Self.showLink(word, in: status) }
        strip.onPrimary = { [weak self] in
            guard let self else { return }
            switch link {
            case .signInExpired: marks?.machines.perform(.signIn(machine.name, self.pane.kind))
            case .serverIsNewer: marks?.machines.perform(.updateDrakkar)
            case .lost, .reconnecting, .detached, .updating: self.project?.panePrograms.restart(self.pane)
            }
        }
    }
}
