import AppKit
import DrakkarState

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
        content.header.onMachine = { [weak self] in self?.showMachines() }
        content.body.exitStrip.onPrimary = { [weak store] in store?.scratch.new() }
        content.body.exitStrip.onSecondary = { [weak self] in self?.resumeEnded() }
        content.body.lostStrip.onPrimary = { [weak self] in self?.resumeEnded() }
        window.takesKey = { [weak self] event in self?.takeKeyAfterExit(event) ?? false }
        store.scratch.holdsWindow = { [weak window] in
            guard let window else { return false }
            return OverlayHost.of(window)?.isPresenting == true || window.attachedSheet != nil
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

    /// The machine of the session: the header's button, the confirmation, a start that failed there; `nil`
    /// keeps Scratch on this Mac without a button.
    package var machine: ScratchMachineModel? {
        didSet {
            machine?.isTalking = { [weak self] in self?.store.scratch.isBusy ?? false }
            loop = ObservationLoop { [weak self] in self?.render() }
        }
    }

    /// The machine whose confirmation is up.
    private var askedMachine: String?

    private func render() {
        showHeader()
        showMachine()
        updateBody()
        settleFocus()
        updateShown()
    }

    /// The machine's button, and the confirmation while another machine waits for it.
    private func showMachine() {
        let header = content.header
        guard let machine, machine.showsButton else {
            header.machine.isHidden = true
            return
        }
        header.machine.isHidden = false
        header.machine.show(machine.shown)
        header.needsLayout = true
        // Each machine asked about shows once; one asked again after its confirmation went shows anew.
        if let asked = machine.asking, asked != askedMachine {
            askedMachine = asked
            confirm(
                title: "Start a new session on \(asked)?",
                consequence: "This agent stops. Its session stays in the history, and you can resume it on "
                    + "\(machine.current).",
                action: "Start on \(asked)",
                cancel: { [weak self] in
                    self?.askedMachine = nil
                    machine.cancelAsk()
                },
                run: { [weak self] in
                    self?.askedMachine = nil
                    machine.confirm()
                }
            )
        }
    }

    /// The machine menu: this Mac, then the servers; one that does not answer greyed with since when.
    private func showMachines() {
        guard let machine, let window else { return }
        let button = content.header.machine
        let entries: [MenuEntry] = machine.machines.all.map { summary in
            var item = MenuItem(summary.name, icon: summary.icon) { machine.pick(summary.name) }
            item.iconColor = Theme.Color.textMuted
            item.tick = summary.name == machine.current
            item.note = ScratchMachineModel.note(of: summary)
            if case .failed = summary.health { item.noteColor = Theme.Color.statusError }
            item.isEnabled = summary.health.isReachable
            item.disabledColor = Theme.Color.textMuted
            return .item(item)
        }
        button.isOn = true
        PopupMenu(entries, width: MachineMetrics.filterMenuWidth).show(
            in: window,
            anchor: button.convert(button.bounds, to: nil),
            placement: .belowLeading
        ) { [weak button] in button?.isOn = false }
    }

    /// Why claude did not start on a server, with Sign in again… and Use This Mac.
    private func machineProblem(_ reason: String, machine: ScratchMachineModel) -> EmptyStateView {
        let kind = store.scratch.pane?.kind ?? .defaultAgent
        return EmptyStateView(
            glyph: (kind.mark, kind.markColor),
            dot: .error,
            title: "\(kind.name) can't start on \(machine.current)",
            detail: reason,
            actions: [
                ChromeButton("Sign in again…", style: .primary) { machine.signIn() },
                ChromeButton("Use This Mac", style: .secondary) { machine.useThisMac() },
            ]
        )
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
                link: machine?.link,
                roundTrip: machine.flatMap { $0.machines.roundTrip(to: $0.current) },
                machine: machine?.current ?? "",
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
        if let machine, let reason = machine.startProblem {
            content.body.show(
                .message(id: "machine \(machine.current) \(reason)") {
                    self.machineProblem(reason, machine: machine)
                }
            )
            return
        }
        switch scratch.screen {
        case .starting:
            content.body.show(.caret)
        case .running:
            guard let pane = scratch.pane, let terminal = pool.scratchTerminal(for: pane) else { return }
            let link = machine.flatMap { machine in
                machine.link.map { ExitStrip.Shown.scratchLink($0, on: machine.current, agent: pane.kind) }
            }
            content.body.show(.terminal(terminal, link: link))
        case .agentMissing(let missing):
            content.body.show(.message(id: scratch.screen) { self.notFoundMessage(missing) })
        case .didNotStart(let failure):
            content.body.show(.message(id: scratch.screen) { self.didNotStartMessage(failure) })
        case .ended:
            guard let pane = scratch.pane, let exit = pane.exit, let terminal = pool.scratchTerminal(for: pane) else {
                return
            }
            if let machine, let link = machine.link, case .lost = link {
                content.body.show(.lost(terminal, .link(link, on: machine.current)))
            } else {
                content.body.show(.ended(terminal, kind: pane.kind, exit: exit))
            }
        }
    }

    private func notFoundMessage(_ missing: AgentMissing) -> EmptyStateView {
        let kind = store.scratch.pane?.kind ?? .defaultAgent
        return EmptyStateView.agentNotFound(
            kind,
            missing: missing,
            choose: { [weak self] in
                guard let self, let window else { return }
                AgentProgramPanel.ask(for: kind, over: window, app: store)
            },
            openSettings: { [weak hooks] in hooks?.openSettings?("agents") }
        )
    }

    private func didNotStartMessage(_ failure: ScratchStartFailure) -> EmptyStateView {
        let scratch = store.scratch
        var actions = [ChromeButton("Try again", style: .primary) { [weak scratch] in scratch?.retry() }]
        if failure.isAboutSettings {
            let settings = ChromeButton("Open Settings › Scratch", style: .link) { [weak hooks] in
                hooks?.openSettings?("scratch")
            }
            actions.append(settings)
        }
        let kind = scratch.pane?.kind ?? .defaultAgent
        return EmptyStateView(
            glyph: (kind.mark, kind.markColor),
            dot: .error,
            title: scratch.didNotStartTitle,
            detail: failure.reason,
            actions: actions
        )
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

    /// Answers a key under the strip of the agent that exited: ↵ starts a new session, or resumes one that ended with
    /// its server, as the strip says, and the others go nowhere, since the terminal of a program that ended takes any
    /// key as a wish to close.
    ///
    /// - Returns: True when the key is dealt with here.
    private func takeKeyAfterExit(_ event: NSEvent) -> Bool {
        guard case .ended = store.scratch.screen, let window, OverlayHost.of(window)?.isPresenting != true else {
            return false
        }
        let isReturn = [ScratchWindowKeys.returnKey, ScratchWindowKeys.keypadEnter].contains(event.keyCode)
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard isReturn, modifiers.isEmpty, !event.isARepeat else { return true }
        if case .lost? = machine?.link { resumeEnded() } else { store.scratch.new() }
        return true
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
        confirm(
            title: "Start a new session?",
            consequence: "This agent stops. Its session stays in the history, and you can resume it.",
            action: "Start new"
        ) { [weak self] in self?.store.scratch.new() }
    }

    private func ask(toResume row: ScratchHistoryRow) {
        guard !row.isCurrent else { return }
        guard store.scratch.isBusy else {
            resume(row)
            return
        }
        confirm(
            title: "Resume another session?",
            consequence: "This agent stops. Its session stays in the history, and you can resume it.",
            action: "Resume"
        ) { [weak self] in self?.resume(row) }
    }

    private func resume(_ row: ScratchHistoryRow) {
        // Its agent has told no title yet: the header names the conversation from the start.
        historyTitle = (row.id, row.title)
        store.scratch.resume(row.id)
    }

    private func resumeEnded() {
        // The next agent has told no title yet: the header keeps the one of this conversation.
        if let session = store.scratch.currentSession { historyTitle = (session, currentTitle) }
        store.scratch.resumeEnded()
    }

    /// Asks before `run` stops the agent, which has work going.
    private func confirm(
        title: String,
        consequence: String,
        action: String,
        cancel cancelled: @escaping () -> Void = {},
        run: @escaping () -> Void
    ) {
        guard let window else { return }
        let scratch = store.scratch
        let confirmation = BusyAgentsDialog(
            title: title,
            consequence: consequence,
            places: [],
            action: action,
            extra: [
                PlaceLine(
                    agent: scratch.pane?.kind ?? .defaultAgent,
                    name: currentTitle,
                    kind: .scratch,
                    status: scratch.status,
                    word: scratch.statusWord
                )
            ]
        )
        let dialog = confirmation.dialog
        let cancel: () -> Void = { [weak dialog] in
            dialog?.close()
            cancelled()
        }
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
                calendar: .current,
                machine: { [weak self] row in self?.machine?.machine(ofSession: row.id) },
                pick: { [weak self] row in self?.ask(toResume: row) }
            )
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
    /// Looks at a key before the window's views do; true when that is the end of it.
    var takesKey: ((NSEvent) -> Bool)?

    override func toggleFullScreen(_ sender: Any?) {}

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, takesKey?(event) == true { return }
        super.sendEvent(event)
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
