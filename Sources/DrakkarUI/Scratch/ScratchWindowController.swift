import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal

/// The window of the Scratch agent, one for the whole app.
///
/// It stands over the windows of Drakkar and behaves as an ordinary window for other apps (``ScratchWindowLevel``).
/// Red and ⌘W only hide it: the agent goes on, and it comes back where the user left it. It is in the responder
/// chain of its own window, and it can be main, so the commands of a project do not reach a project behind it.
package final class ScratchWindowController: NSWindowController, NSWindowDelegate {
    private let store: AppStore
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let content = ScratchWindowContent()
    private var loop: ObservationLoop?
    /// The title the agent's history gives the current session, and which session that is.
    private var historyTitle: (session: String, title: String)?
    private var appliedLevel = NSWindow.Level.normal
    /// True while the window moves to where it opens: that is not where the user left it.
    private var isPlacing = false

    /// Creates the window, hidden until the store shows it.
    package init(store: AppStore, pool: TerminalPool, hooks: WindowHooks) {
        self.store = store
        self.pool = pool
        self.hooks = hooks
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
        OverlayHost.of(window)?.dialogSizes = store
        content.header.onNew = { [weak self] in self?.askForNew() }
        content.header.onHistory = { [weak self] in self?.showHistory() }
        content.body.onAction = { [weak self] action in self?.run(action) }
        store.scratch.holdsWindow = { [weak window] in
            guard let window else { return false }
            return OverlayHost.of(window)?.isPresenting == true
        }
        store.scratch.isOnActiveDesktop = { [weak window] in window?.isOnActiveSpace ?? false }
        followKeyWindowAndActivity()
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

    // MARK: - Render

    private func render() {
        showHeader()
        updateBody()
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
        updateLevel()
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
        let saved = store.scratchWindowFrame.map(NSRect.init)
        let frame = ScratchWindowFrame.opening(saved: saved, screens: screens, preferred: preferred)
        window.setFrame(frame, display: false)
    }

    private func showHeader() {
        let scratch = store.scratch
        content.header.show(
            ScratchWindowHeader.Content(
                kind: scratch.pane?.kind ?? .defaultAgent,
                status: scratch.status,
                word: scratch.statusWord,
                isStarting: isStarting,
                title: currentTitle,
                canStartNew: scratch.canStartNew
            )
        )
        loadHistoryTitle()
    }

    /// True until the agent reports in, unless the start already failed: a pane that found no program stays marked
    /// as starting.
    private var isStarting: Bool {
        switch store.scratch.screen {
        case .starting: true
        case .running: store.scratch.pane?.isStarting == true
        case .agentMissing, .didNotStart, .ended: false
        }
    }

    /// The name of the current session: as the agent calls it now, else as its history does.
    private var currentTitle: String {
        let scratch = store.scratch
        if let title = scratch.pane?.sessionTitle { return title }
        if let historyTitle, historyTitle.session == scratch.currentSession { return historyTitle.title }
        return ScratchStore.newSessionTitle
    }

    /// Reads the title of a session the agent has not named again yet, such as one just resumed.
    private func loadHistoryTitle() {
        let scratch = store.scratch
        guard let session = scratch.currentSession, historyTitle?.session != session, scratch.isShown else { return }
        historyTitle = (session, ScratchStore.newSessionTitle)
        Task { [weak self] in
            guard let self else { return }
            let rows = await scratch.history()
            // Re-check after await: another session may be the current one by now.
            guard let row = rows.first(where: \.isCurrent), row.id == session, scratch.currentSession == session
            else { return }
            historyTitle = (session, row.title)
            showHeader()
        }
    }

    private func updateBody() {
        let scratch = store.scratch
        switch scratch.screen {
        case .starting:
            content.body.show(.caret)
        case .running:
            guard let pane = scratch.pane, let terminal = pool.scratchTerminal(for: pane) else { return }
            content.body.show(.terminal(terminal))
        case .agentMissing:
            content.body.show(.message(notFoundMessage(of: scratch.pane?.kind ?? .defaultAgent), terminal: nil))
        case .didNotStart(let failure):
            content.body.show(.message(didNotStartMessage(failure), terminal: lastScreen(after: failure)))
        case .ended:
            content.body.show(.message(ScratchMessage(title: ScratchStore.endedTitle), terminal: nil))
        }
    }

    /// The terminal with the last screen of a program that ended before it started; only one the store keeps.
    private func lastScreen(after failure: ScratchStartFailure) -> TerminalView? {
        guard case .exited = failure, let pane = store.scratch.pane else { return nil }
        return pool.existingTerminal(for: pane.id)
    }

    private func notFoundMessage(of kind: AgentKind) -> ScratchMessage {
        ScratchMessage(
            title: "\(kind.name) not found",
            note: "Drakkar looks for it on your login shell PATH. Install it, or choose the program in Settings.",
            actions: [.openAgentSettings, .howToInstall(kind)]
        )
    }

    private func didNotStartMessage(_ failure: ScratchStartFailure) -> ScratchMessage {
        ScratchMessage(
            title: store.scratch.didNotStartTitle,
            output: failure.reason,
            actions: [.tryAgain, .openScratchSettings]
        )
    }

    private func run(_ action: ScratchMessage.Action) {
        switch action {
        case .tryAgain: store.scratch.retry()
        case .openScratchSettings: hooks.openSettings?("scratch")
        case .openAgentSettings: hooks.openSettings?("agents")
        case .howToInstall(let kind):
            if let url = kind.installGuide { NSWorkspace.shared.open(url) }
        }
    }

    // MARK: - Keyboard

    /// Puts the keyboard in the terminal, or in the window's content while there is none, unless something is over
    /// them.
    private func settleFocus() {
        guard let window, window.isVisible, OverlayHost.of(window)?.isPresenting != true else { return }
        let target: NSView = content.body.shownTerminal ?? content
        if window.firstResponder !== target { window.makeFirstResponder(target) }
    }

    /// Hides the window (⌘W): the command that closes a pane elsewhere.
    @objc package func closePane(_ sender: Any?) {
        store.scratch.hide()
    }

    // MARK: - Level

    private func followKeyWindowAndActivity() {
        let center = NotificationCenter.default
        let names = [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
        ]
        for name in names {
            center.addObserver(self, selector: #selector(keyWindowOrActivityChanged), name: name, object: nil)
        }
    }

    @objc private func keyWindowOrActivityChanged() {
        updateLevel()
    }

    @objc private func desktopChanged() {
        store.scratch.desktopChanged()
    }

    private func updateLevel() {
        guard let window else { return }
        let level = ScratchWindowLevel.wanted(isAppActive: NSApp.isActive, keyWindow: keyWindowKind)
        guard level != appliedLevel else { return }
        appliedLevel = level
        window.level = level
        // Coming down to the normal level puts the window on top of it, over what has just taken the keyboard.
        if level == .normal, NSApp.isActive, window.isVisible, let key = NSApp.keyWindow, key !== window {
            key.orderFront(nil)
        }
    }

    private var keyWindowKind: ScratchWindowLevel.KeyWindow {
        guard let key = NSApp.keyWindow else { return .nothing }
        switch key.windowController {
        case is ProjectWindowController, is WelcomeWindowController, is ScratchWindowController: return .workingWindow
        default: return .other
        }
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
        store.moveScratchWindow(to: window.frame.savedFrame)
    }

    // MARK: - Sessions

    private func askForNew() {
        guard store.scratch.isBusy else {
            store.scratch.new()
            return
        }
        confirm(title: "Start a new session?", action: "Start new") { [weak self] in self?.store.scratch.new() }
    }

    private func ask(toResume row: ScratchHistoryRow) {
        guard !row.isCurrent else { return }
        guard store.scratch.isBusy else {
            store.scratch.resume(row.id)
            return
        }
        confirm(title: "Resume another session?", action: "Resume") { [weak self] in
            self?.store.scratch.resume(row.id)
        }
    }

    /// Asks before `run` stops the agent, which has work going.
    private func confirm(title: String, action: String, run: @escaping () -> Void) {
        guard let window else { return }
        let scratch = store.scratch
        let confirmation = BusyAgentsDialog(
            title: title,
            consequence: "This agent stops. Its session stays in the history, and you can resume it.",
            places: [],
            action: action,
            extra: [
                ScratchAgentRow(
                    kind: scratch.pane?.kind ?? .defaultAgent,
                    title: currentTitle,
                    status: scratch.status,
                    word: scratch.statusWord
                )
            ]
        )
        let dialog = confirmation.dialog
        let cancel: () -> Void = { [weak dialog] in dialog?.close() }
        let accept: () -> Void = { [weak dialog] in
            dialog?.close()
            run()
        }
        confirmation.cancel.onPress = cancel
        dialog.onCancel = cancel
        confirmation.confirm.onPress = accept
        dialog.onDefault = accept
        dialog.show(in: window)
    }

    private func showHistory() {
        Task { [weak self] in
            guard let self else { return }
            let rows = await store.scratch.history()
            // Re-check after await: the window may have hidden meanwhile.
            guard store.scratch.isShown, let window else { return }
            let button = content.header.history
            let menu = ScratchHistoryMenu.make(
                rows: rows,
                currentTitle: currentTitle,
                now: Date(),
                calendar: .current
            ) { [weak self] row in self?.ask(toResume: row) }
            button.isOn = true
            menu.show(
                in: window,
                anchor: button.convert(button.bounds, to: nil),
                placement: .belowTrailing
            ) { [weak button] in button?.isOn = false }
        }
    }
}

/// The window itself, which does not go full screen, zoom or minimize: red hides it, and over the windows of Drakkar
/// a window on the whole screen would cover them all.
final class ScratchWindow: NSWindow {
    override func toggleFullScreen(_ sender: Any?) {}

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleFullScreen(_:)), #selector(performZoom(_:)), #selector(performMiniaturize(_:)): false
        default: super.validateMenuItem(menuItem)
        }
    }
}

/// The content of the Scratch window: the header over the body.
final class ScratchWindowContent: FlippedView {
    let header = ScratchWindowHeader()
    let body = ScratchWindowBody()

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(ScratchStore.name)
        addSubview(header)
        addSubview(body)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    // The content has the keyboard while no terminal does: what is typed goes nowhere, and does not beep.
    override func keyDown(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let top = ScratchWindowMetrics.headerHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        body.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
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
