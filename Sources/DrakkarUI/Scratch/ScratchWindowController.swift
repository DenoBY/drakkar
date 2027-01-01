import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Scratch window, one for the whole app.
///
/// An ordinary window: a project window clicked comes in front of it, ⌘J brings it back. Red and ⌘J only hide it: its
/// tabs go on, and it comes back where the user left it. It is in the responder chain of its own window, and it can be
/// main, so the commands of a project do not reach a project behind it.
package final class ScratchWindowController: NSWindowController, NSWindowDelegate, ScratchWindowDelegate,
    NSMenuItemValidation
{
    private let store: AppStore
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let content = ScratchWindowContent()
    private var loop: ObservationLoop?
    private let strip: ScratchTabStrip
    private var presentedDialog: (asked: ScratchDialog, view: DialogView)?
    /// True while the window moves to where it opens: that is not where the user left it.
    private var isPlacing = false

    /// Creates the window, hidden until the store shows it.
    package init(store: AppStore, pool: TerminalPool, hooks: WindowHooks) {
        self.store = store
        self.pool = pool
        self.hooks = hooks
        strip = ScratchTabStrip(row: content.header.tabs, scratch: store.scratch, foregrounds: pool.foregrounds)
        let window = ScratchWindow(
            contentRect: NSRect(origin: .zero, size: ScratchWindowFrame.defaultSize),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = ScratchStore.name
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = ScratchWindowFrame.minimumSize
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        super.init(window: window)
        window.delegate = self
        window.contentView = content
        OverlayHost.of(window)?.dialogSizes = store.panels
        content.header.history.onPress = { [weak self] in self?.showHistory() }
        content.body.exitStrip.onPrimary = { [weak store] in store?.scratch.activeTab?.startNewSession() }
        content.body.exitStrip.onSecondary = { [weak store] in store?.scratch.activeTab?.resumeEnded() }
        content.body.lostStrip.onPrimary = { [weak store] in store?.scratch.activeTab?.resumeEnded() }
        content.body.updateStrip.onPrimary = { [weak self] in self?.machine?.machines.perform(.updateDrakkar) }
        window.takesKey = { [weak self] event in self?.takeKeyAfterExit(event) ?? false }
        store.scratch.windowDelegate = self
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(desktopChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - ScratchWindowDelegate

    package var holdsWindow: Bool {
        window.map(OverlayHost.covers) == true
    }

    package var isOnActiveDesktop: Bool {
        window?.isOnActiveSpace ?? false
    }

    // MARK: - Render

    /// The machines of the tabs, of "+" and of the history; `nil` keeps Scratch on this Mac.
    package var machine: ScratchMachineModel? {
        didSet {
            strip.machine = machine
            loop = ObservationLoop { [weak self] in self?.render() }
        }
    }

    private func render() {
        strip.render()
        updateBody()
        updateStatusBar()
        updateDialog()
        settleFocus()
        updateShown()
    }

    private func updateShown() {
        guard let window else { return }
        let scratch = store.scratch
        if !scratch.isShown {
            if window.isVisible { window.orderOut(nil) }
        } else if scratch.wantsKeyboard {
            comeForward()
            scratch.keyboardRequestHandled()
        }
    }

    private func comeForward() {
        guard let window else { return }
        if !window.isVisible { place() }
        hooks.activateApp()
        window.makeKeyAndOrderFront(nil)
        settleFocus()
    }

    /// Puts the hidden window where the user left it, or back on a screen when that one is gone.
    private func place() {
        guard let window else { return }
        isPlacing = true
        defer { isPlacing = false }
        let screens = NSScreen.screens.map(\.visibleFrame)
        let preferred = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame
        let saved = store.panels.scratchWindowFrame.map(NSRect.init)
        let frame = ScratchWindowFrame.opening(saved: saved, screens: screens, preferred: preferred)
        window.setFrame(frame, display: false)
    }

    private func updateBody() {
        guard let tab = store.scratch.activeTab else {
            content.show(empty: noTabMessage())
            return
        }
        content.show(empty: nil)
        let server = machine?.tabs[tab.id]
        switch tab.screen {
        case .starting:
            content.body.show(.caret)
        case .running:
            guard let pane = tab.pane, let terminal = pool.scratchTerminal(for: pane) else { return }
            let link = server.flatMap { server in
                server.link.map { ExitStrip.Shown.scratchLink($0, on: server.name, agent: pane.kind) }
            }
            content.body.show(.terminal(terminal, link: link))
            content.body.showCover(of: pane, in: pool)
            if let text = store.scratch.takeUnsentText(of: tab) { pool.typeAtAgentPrompt(text, in: pane) }
        case .agentUnready(let unready):
            content.body.show(.message(id: MessageID(tab: tab)) { self.unreadyMessage(unready, of: tab) })
        case .didNotStart(let failure):
            content.body.show(
                .message(id: MessageID(tab: tab, server: server?.name)) {
                    self.didNotStartMessage(failure, of: tab, on: server?.name)
                }
            )
        case .ended:
            guard let pane = tab.pane, let exit = pane.exit, let terminal = pool.scratchTerminal(for: pane) else {
                return
            }
            if let server, let link = server.link, case .lost = link {
                content.body.show(.lost(terminal, .link(link, on: server.name)))
            } else {
                content.body.show(.ended(terminal, kind: pane.kind, exit: exit))
            }
        }
    }

    private struct MessageID: Hashable {
        var tab: UUID
        var screen: ScratchScreen
        var server: String?

        init(tab: ScratchTab, server: String? = nil) {
            self.tab = tab.id
            screen = tab.screen
            self.server = server
        }
    }

    private func noTabMessage() -> NoTabMessage {
        let newTab = Keymap.keys(ofCommand: "newTab", in: store.settings.keymap).map { " or \($0)" } ?? ""
        return NoTabMessage(
            text: "Open a tab with +\(newTab), or resume an earlier session.",
            agent: store.scratch.mainAgent(on: store.scratch.lastMachine),
            open: { [weak strip] kind in strip?.openTab(kind) }
        )
    }

    private func updateStatusBar() {
        guard let tab = store.scratch.activeTab else {
            content.show(status: nil)
            return
        }
        let settings = store.settings
        let isAgent = tab.agent.isAgent
        content.show(
            status: ScratchStatusBar.Content(
                folder: store.scratch.shownFolder(of: tab),
                server: machine?.tabs[tab.id],
                machines: machine?.machines,
                usage: isAgent ? tab.pane?.usage.map { ($0, settings.statusBarParts) } : nil,
                shell: isAgent ? nil : shellName(of: tab)
            )
        )
    }

    /// `zsh`; `shell` while the server of `tab` does not tell its own.
    private func shellName(of tab: ScratchTab) -> String {
        let shell = store.scratch.shell(of: tab)
        return shell == nil && tab.machine != nil ? AgentKind.shell.name : PaneView.shellName(shell)
    }

    private func updateDialog() {
        let asked = store.scratch.dialog
        if presentedDialog?.asked == asked { return }
        presentedDialog?.view.close()
        presentedDialog = nil
        guard let asked, let window,
            let dialog = ScratchDialogs.make(asked, scratch: store.scratch, hooks: hooks)
        else { return }
        dialog.show(in: window)
        presentedDialog = (asked, dialog)
    }

    private func unreadyMessage(_ unready: AgentUnready, of tab: ScratchTab) -> EmptyStateView {
        EmptyStateView.agentUnready(
            tab.agent,
            unready,
            actions: .withoutOther(for: tab.agent, app: store, hooks: hooks) { [weak self] in self?.window }
        )
    }

    private func didNotStartMessage(_ failure: ScratchStartFailure, of tab: ScratchTab, on server: String?)
        -> EmptyStateView
    {
        let kind = tab.agent
        if let server, kind.isAgent, failure.isServersRefusal {
            let reason =
                failure == .signInExpired
                ? "\(MachineFailure.signInExpiredTitle(of: [kind], on: server))." : failure.reason
            return EmptyStateView(
                glyph: (kind.mark, kind.markColor),
                dot: .error,
                title: "\(kind.displayName) can't start on \(server)",
                detail: reason,
                actions: [
                    ChromeButton("Sign in again…", style: .primary) { [weak machine, weak tab] in
                        if let tab { machine?.signIn(for: tab) }
                    },
                    ChromeButton("Use This Mac", style: .secondary) { [weak tab] in tab?.startOnThisMac() },
                ]
            )
        }
        var actions = [ChromeButton("Try again", style: .primary) { [weak tab] in tab?.retry() }]
        if failure.isAboutSettings {
            let settings = ChromeButton("Open Settings › Scratch", style: .link) { [weak hooks] in
                hooks?.perform(.openSettings(page: "scratch"))
            }
            actions.append(settings)
        }
        return EmptyStateView(
            glyph: (kind.mark, kind.markColor),
            dot: .error,
            title: tab.didNotStartTitle,
            detail: failure.reason,
            actions: actions
        )
    }

    // MARK: - Keyboard

    /// Puts the keyboard in the terminal, or in the window's content while there is none, unless something is over
    /// them or the user names a tab.
    private func settleFocus() {
        guard let window, window.isVisible, OverlayHost.of(window)?.isPresenting != true,
            !content.header.tabs.isRenaming
        else { return }
        let target: NSView = content.body.shownTerminal ?? content
        if window.firstResponder !== target { window.makeFirstResponder(target) }
    }

    // MARK: - Commands from the app menu

    @objc package func newTab(_ sender: Any?) {
        strip.showNewTabMenu()
    }

    @objc package func newShellTab(_ sender: Any?) {
        strip.openTab(.shell)
    }

    @objc package func newAgentTab(_ sender: Any?) {
        strip.openTab(.agent)
    }

    /// Closes the tab in front (⌘W); without tabs, hides the window.
    @objc package func closePane(_ sender: Any?) {
        guard !holdsWindow, !NSApp.isRepeatingKey else { return }
        if let tab = store.scratch.activeTab { strip.close([tab], origin: .tab) } else { store.scratch.hide() }
    }

    /// Opens the last closed tab again (⇧⌘T).
    @objc package func reopenClosedTab(_ sender: Any?) {
        store.scratch.reopenClosedTab()
    }

    @objc package func nextTab(_ sender: Any?) {
        store.scratch.selectTab(by: 1)
    }

    @objc package func previousTab(_ sender: Any?) {
        store.scratch.selectTab(by: -1)
    }

    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(nextTab(_:)), #selector(previousTab(_:)): store.scratch.tabs.count > 1
        case #selector(reopenClosedTab(_:)): store.scratch.canReopenClosedTab
        case #selector(closePane(_:)): !holdsWindow
        default: true
        }
    }

    /// Answers a key under the strip of the agent that exited: ↵ starts a new session, or resumes one that ended with
    /// its server, as the strip says, and the others go nowhere, since the terminal of a program that ended takes any
    /// key as a wish to close.
    ///
    /// - Returns: True when the key is dealt with here.
    private func takeKeyAfterExit(_ event: NSEvent) -> Bool {
        guard let tab = store.scratch.activeTab, case .ended = tab.screen, let window,
            OverlayHost.of(window)?.isPresenting != true, !content.header.tabs.isRenaming
        else { return false }
        let isReturn = [ScratchWindowKeys.returnKey, ScratchWindowKeys.keypadEnter].contains(event.keyCode)
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard isReturn, modifiers.isEmpty, !event.isARepeat else { return true }
        if case .lost? = machine?.tabs[tab.id]?.link { tab.resumeEnded() } else { tab.startNewSession() }
        return true
    }

    @objc private func desktopChanged() {
        store.scratch.desktopChanged()
    }

    // MARK: - Window delegate

    package func windowDidBecomeKey(_ notification: Notification) {
        store.scratch.windowKeyChanged(true)
        settleFocus()
    }

    package func windowDidResignKey(_ notification: Notification) {
        store.scratch.windowKeyChanged(false)
    }

    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        store.scratch.hide()
        return false
    }

    package func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        false
    }

    package func windowDidResize(_ notification: Notification) {
        rememberFrame()
        content.positionTrafficLights()
    }

    package func windowDidMove(_ notification: Notification) {
        rememberFrame()
    }

    private func rememberFrame() {
        guard !isPlacing, let window, window.isVisible else { return }
        store.panels.moveScratchWindow(to: window.frame.savedFrame)
    }

    // MARK: - Previewed drags

    /// Previews a drag of `tab` moved `offset` points along the title bar, for scenarios.
    package func previewTabDrag(of tab: ScratchTab, by offset: CGFloat) {
        store.scratch.activate(tab)
        loop?.renderNow()
        window?.contentView?.layoutSubtreeIfNeeded()
        content.header.tabs.previewDrag(of: tab.id, by: offset)
    }

    /// Lets go of a previewed drag: the tab drops where it is, or slides back to its place as on Esc.
    package func endTabDrag(dropping: Bool) {
        content.header.tabs.endPreviewedDrag(dropping: dropping)
    }

    // MARK: - History

    private func showHistory() {
        let known = store.scratch.knownHistory
        let shown = known.flatMap(showHistoryMenu)
        Task { [weak self] in
            guard let rows = await self?.store.scratch.history(), rows != known else { return }
            if let shown {
                if let entries = self?.historyEntries(rows) { shown.refresh(entries) }
            } else {
                self?.showHistoryMenu(rows)
            }
        }
    }

    @discardableResult
    private func showHistoryMenu(_ rows: [ScratchHistoryRow]) -> PopupMenu? {
        guard store.scratch.isShown, let window else { return nil }
        let button = content.header.history
        button.isOn = true
        let menu = PopupMenu(historyEntries(rows), width: ScratchWindowMetrics.menuWidth)
        let anchor = button.convert(button.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowTrailing) { [weak button] in button?.isOn = false }
        return menu
    }

    private func historyEntries(_ rows: [ScratchHistoryRow]) -> [MenuEntry] {
        ScratchHistoryMenu.entries(
            rows: rows,
            now: Date(),
            calendar: .current,
            server: { [weak self] row in self?.machine?.server(of: row) },
            pick: { [weak self] row in self?.store.scratch.open(session: row.id, title: row.title) }
        )
    }
}

/// The window itself, which does not go full screen, zoom or minimize: red hides it, and over the windows of Drakkar
/// a window on the whole screen would cover them all.
final class ScratchWindow: NSWindow {
    /// Looks at a key before the window's views do; true when that is the end of it.
    var takesKey: ((NSEvent) -> Bool)?

    override func toggleFullScreen(_ sender: Any?) {}

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, takesKey?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .command, event.shortcutCharacters == "q" else {
            return super.performKeyEquivalent(with: event)
        }
        performClose(nil)
        return true
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleFullScreen(_:)), #selector(performZoom(_:)), #selector(performMiniaturize(_:)): false
        default: super.validateMenuItem(menuItem)
        }
    }
}

private enum ScratchWindowKeys {
    static let returnKey: UInt16 = 0x24
    static let keypadEnter: UInt16 = 0x4C
}

struct NoTabMessage {
    var text: String
    var agent: AgentKind
    var open: (ScratchTabKind) -> Void

    fileprivate func makeView() -> EmptyStateView {
        let shell = ChromeButton("New shell tab", style: .secondary) { open(.shell) }
        let agentTab = ChromeButton("New \(agent.displayName) tab", style: .primary) { open(.agent) }
        return EmptyStateView(icon: .terminal, title: "No tab open", message: text, actions: [shell, agentTab])
    }
}

final class ScratchWindowContent: FlippedView {
    let header = ScratchWindowHeader()
    let body = ScratchWindowBody()
    let statusBar = ScratchStatusBar()
    private var empty: (message: NoTabMessage, view: EmptyStateView)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(ScratchStore.name)
        [header, body, statusBar].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(empty message: NoTabMessage?) {
        body.isHidden = message != nil
        guard empty?.message.text != message?.text || empty?.message.agent != message?.agent else { return }
        empty?.view.removeFromSuperview()
        empty = message.map { ($0, $0.makeView()) }
        if let view = empty?.view { addSubview(view) }
        // The terminal of the last tab closed is let go.
        if message != nil { body.show(.caret) }
        needsLayout = true
    }

    func show(status: ScratchStatusBar.Content?) {
        if statusBar.isHidden != (status == nil) {
            statusBar.isHidden = status == nil
            needsLayout = true
        }
        if let status { statusBar.show(status) }
    }

    override var acceptsFirstResponder: Bool { true }

    // The content has the keyboard while no terminal does: what is typed goes nowhere, and does not beep.
    override func keyDown(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let top = ScratchWindowMetrics.headerHeight
        let bottom = statusBar.isHidden ? 0 : Metrics.statusBarHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        body.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - bottom))
        empty?.view.frame = body.frame
        statusBar.frame = NSRect(x: 0, y: bounds.height - bottom, width: bounds.width, height: bottom)
        positionTrafficLights()
    }

    /// Puts the window's buttons in the header.
    func positionTrafficLights() {
        AppWindow.positionTrafficLights(
            of: window,
            barHeight: ScratchWindowMetrics.headerHeight,
            inset: ScratchWindowMetrics.lightsInset
        )
    }
}
