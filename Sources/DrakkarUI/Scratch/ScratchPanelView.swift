import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal

/// The Scratch panel of one project window: over the project, under the window's menus and dialogs.
///
/// While it is open the keyboard stays with it and with what is over it, whatever the project asks for, and the
/// project's views get no key equivalents: the window's content asks only the panel and the overlays, the menu
/// comes after. It hides on a click outside, which also lands on what is under it.
///
/// Its frame reaches past the card by the resize strips. Every project window has one; the terminal goes to the
/// one that shows the agent, and a view whose terminal left leaves it alone.
final class ScratchPanelView: FlippedView {
    /// Marks the control that shows and hides the panel.
    ///
    /// Set it as the control's `identifier`: a press on it is no click outside, or the panel would hide on the press
    /// and show again on the release.
    static let toggleIdentifier = NSUserInterfaceItemIdentifier("scratchToggle")

    /// Gives the keyboard to the project when what had it before the panel is gone.
    var onFocusProject: (() -> Void)?

    private let store: AppStore
    private let windowID: UUID
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let card = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.lg
    )
    /// Rounds the header and the terminal inside the card: the card's shadow keeps it from clipping them itself.
    private let clip = Surface(cornerRadius: DesignTokens.Radius.lg - 1)
    private let header = ScratchPanelHeader()
    private let content = ScratchPanelBody()
    private let grips: [DialogResizeZone]
    private var loop: ObservationLoop?
    private var moveMonitor: Any?
    /// The panel in the last render.
    private var wasOpen = false
    /// True while this view was the last to show the panel: a start asked for just before hiding it comes up here.
    private var showedLast = false
    /// Where the keyboard goes back to: what had it, or what the project asked it for since.
    private weak var focusToReturn: NSView?
    /// The card's frame in the window, kept inside the limits on every layout.
    private var cardFrame = NSRect.zero
    /// The frame a drag has reached; saved when it ends.
    private var draggedFrame: NSRect?
    private var dragStart = NSRect.zero
    /// The title the agent's history gives the current session, and which session that is.
    private var historyTitle: (session: String, title: String)?

    /// Creates the panel of a window, hidden until the store shows it there.
    init(store: AppStore, windowID: UUID, pool: TerminalPool, hooks: WindowHooks) {
        self.store = store
        self.windowID = windowID
        self.pool = pool
        self.hooks = hooks
        grips = [
            .top, .bottom, .left, .right, [.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right],
        ].map { DialogResizeZone($0) }
        super.init(frame: .zero)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(ScratchStore.name)
        card.dropShadow = DesignTokens.Shadow.menu
        addSubview(card)
        card.addSubview(clip)
        clip.addSubview(header)
        clip.addSubview(content)
        grips.forEach(addSubview)
        wire()
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor) }
    }

    /// True while the store shows the panel in this window.
    var isOpen: Bool {
        store.scratch.windowID == windowID
    }

    private func wire() {
        header.onNew = { [weak self] in self?.askForNew() }
        header.onHide = { [weak self] in self?.store.scratch.hide() }
        header.onHistory = { [weak self] in self?.showHistory() }
        header.onDragBegan = { [weak self] in
            guard let self else { return }
            dragStart = cardFrame
        }
        header.onDrag = { [weak self] offset in
            guard let self else { return }
            drag(to: geometry.moved(dragStart, by: offset))
        }
        header.onDragEnded = { [weak self] in self?.endDrag() }
        header.onReset = { [weak self] in
            guard let self else { return }
            draggedFrame = nil
            store.moveScratchPanel(to: nil)
            superview?.needsLayout = true
        }
        for grip in grips {
            grip.onBegin = { [weak self] in
                guard let self else { return }
                dragStart = cardFrame
            }
            grip.onDrag = { [weak self, edges = grip.edges] offset in
                guard let self else { return }
                drag(to: geometry.resized(dragStart, edges: edges, by: offset))
            }
            grip.onEnd = { [weak self] in self?.endDrag() }
        }
        content.onAction = { [weak self] action in self?.run(action) }
    }

    // MARK: - Render

    private func render() {
        let scratch = store.scratch
        let open = isOpen
        if open != wasOpen {
            wasOpen = open
            if open { didOpen() } else { didClose() }
        }
        if !open, scratch.windowID != nil { showedLast = false }
        // Other windows follow a drag that ended in one of them.
        _ = store.scratchPanelFrame
        superview?.needsLayout = true
        showHeader()
        updateBody()
        settleFocus()
    }

    private func showHeader() {
        let scratch = store.scratch
        header.show(
            ScratchPanelHeader.Content(
                kind: scratch.pane?.kind ?? .defaultAgent,
                status: scratch.status,
                word: scratch.statusWord,
                isStarting: isStarting,
                title: currentTitle,
                canStartNew: scratch.canStartNew,
                hideTip: Keymap.tip("Hide \(ScratchStore.name)", command: "scratch", in: store.settings.keymap)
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
        guard let session = scratch.currentSession, historyTitle?.session != session, isOpen else { return }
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
        let ownsTerminal = isOpen || (scratch.windowID == nil && showedLast)
        switch scratch.screen {
        case .starting:
            content.show(.caret)
        case .running:
            guard ownsTerminal, let pane = scratch.pane, let terminal = pool.scratchTerminal(for: pane) else { return }
            content.show(.terminal(terminal))
        case .agentMissing:
            content.show(.message(notFoundMessage(of: scratch.pane?.kind ?? .defaultAgent), terminal: nil))
        case .didNotStart(let failure):
            content.show(.message(didNotStartMessage(failure), terminal: lastScreen(after: failure)))
        case .ended:
            content.show(.message(ScratchMessage(title: ScratchStore.endedTitle), terminal: nil))
        }
    }

    /// The terminal with the last screen of a program that ended before it started; only one the store keeps.
    private func lastScreen(after failure: ScratchStartFailure) -> TerminalView? {
        guard case .exited = failure, isOpen, let pane = store.scratch.pane else { return nil }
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

    // MARK: - Showing and hiding

    private func didOpen() {
        isHidden = false
        showedLast = true
        startWatchingMouse()
        if let window {
            let first = Self.viewWithKeyboard(in: window)
            focusToReturn = first?.isDescendant(of: self) == true ? focusToReturn : first
        }
        // Whether the program was installed meanwhile is looked at again each time the panel opens.
        if case .agentMissing = store.scratch.screen { store.scratch.retry() }
    }

    /// The view that has the keyboard in `window`: a text field, not its field editor, which leaves the field once
    /// the keyboard goes elsewhere.
    private static func viewWithKeyboard(in window: NSWindow) -> NSView? {
        let first = window.firstResponder
        if let editor = first as? NSText, editor.isFieldEditor { return editor.delegate as? NSView }
        return first as? NSView
    }

    private func didClose() {
        stopWatchingMouse()
        let first = window?.firstResponder
        // A click outside that gave the keyboard to what it landed on keeps it there.
        let keyboardIsHere = first === window || (first as? NSView)?.isDescendant(of: self) == true
        isHidden = true
        guard let window, keyboardIsHere else { return }
        if let view = focusToReturn, view.window === window, !view.isHiddenOrHasHiddenAncestor {
            window.makeFirstResponder(view)
        } else {
            window.makeFirstResponder(nil)
            onFocusProject?()
        }
    }

    // MARK: - Keyboard

    override var acceptsFirstResponder: Bool { true }

    // The panel has the keyboard while no terminal does: what is typed goes nowhere, least of all to the project.
    override func keyDown(with event: NSEvent) {}

    /// Puts the keyboard in the terminal, or in the panel while there is none, unless something is over the panel.
    private func settleFocus() {
        guard isOpen, let window, OverlayHost.of(window)?.isPresenting != true else { return }
        let target: NSView = content.shownTerminal ?? self
        if window.firstResponder !== target { window.makeFirstResponder(target) }
    }

    /// Whether `responder` may take the keyboard: while the panel is open, only the panel and what is over it.
    ///
    /// What the project asks for meanwhile is where the keyboard goes when the panel hides.
    func allowsKeyboard(for responder: NSResponder?) -> Bool {
        guard isOpen, let window else { return true }
        if let view = responder as? NSView {
            let overlay = OverlayHost.of(window)
            if view.isDescendant(of: self) || overlay.map(view.isDescendant(of:)) == true { return true }
            // Only a field the gate let through takes its editor, which may be in no view yet.
            if (view as? NSText)?.isFieldEditor == true { return true }
            // A view asks late, from a mode it is no longer on screen in.
            if !view.isHiddenOrHasHiddenAncestor { focusToReturn = view }
        }
        settleFocus()
        return false
    }

    /// Sends a ⌘W that presses Close pane to the panel, and every key equivalent on to the terminal.
    ///
    /// Under a dialog or a menu the keys are theirs; ⌘W does not hide the panel behind them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isOpen, let window, OverlayHost.of(window)?.isPresenting != true else { return false }
        if Keymap.command("closep", isPressedBy: event, in: store.settings.keymap) {
            store.scratch.hide()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - Mouse

    /// Hides the panel when `event` presses outside it, and outside the menus and dialogs over it and its toggle.
    func mousePressed(_ event: NSEvent) {
        guard isOpen, let window, let hit = TerminalView.view(at: event.locationInWindow, in: window) else { return }
        if hit.isDescendant(of: self) { return }
        if let overlay = OverlayHost.of(window), hit.isDescendant(of: overlay) { return }
        if sequence(first: hit, next: \.superview).contains(where: { $0.identifier == Self.toggleIdentifier }) {
            return
        }
        store.scratch.hide()
    }

    private func startWatchingMouse() {
        guard moveMonitor == nil else { return }
        // Views under the panel keep their cursor rects, which AppKit applies after the tracking areas ran; set
        // the cursor again once it is done.
        moveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            DispatchQueue.main.async { self?.updateCursor() }
            return event
        }
    }

    private func stopWatchingMouse() {
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor) }
        moveMonitor = nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }
    override func mouseEntered(with event: NSEvent) { updateCursor() }
    override func mouseMoved(with event: NSEvent) { updateCursor() }

    private func updateCursor() {
        guard isOpen, let window, window.isKeyWindow else { return }
        let point = window.mouseLocationOutsideOfEventStream
        // A menu over the panel sets its own.
        guard let hit = TerminalView.view(at: point, in: window), hit.isDescendant(of: self) else { return }
        Self.cursor(over: hit).set()
    }

    private static func cursor(over hit: NSView) -> NSCursor {
        for view in sequence(first: hit, next: \.superview) {
            switch view {
            case let grip as DialogResizeZone: return grip.cursor
            case let terminal as TerminalView: return terminal.cursor
            case let button as ChromeButton: return button.isEnabled ? .pointingHand : .arrow
            case is ScratchPanelHeader: return .openHand
            case is ScratchPanelView: return .arrow
            default: continue
            }
        }
        return .arrow
    }

    // A drag over the card must not move the window behind it.
    override var mouseDownCanMoveWindow: Bool { false }

    // A click on the card's empty parts stays on the panel.
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}

    // The wheel over the header and the messages must not scroll what is under the panel.
    override func scrollWheel(with event: NSEvent) {}

    // MARK: - Place

    private var geometry: ScratchPanelGeometry {
        ScratchPanelGeometry(
            windowSize: superview?.bounds.size ?? bounds.size,
            titleBar: DesignTokens.Size.titlebar,
            rail: DesignTokens.Size.rail,
            statusBar: Metrics.statusBarHeight
        )
    }

    /// Puts the panel where the user left it in a window of the size it has now; a shrunk window moves and
    /// shrinks only what is shown, so a larger one gets the old place back.
    ///
    /// - Parameter workAreaLeft: Where the work area of the shown project starts across the window.
    func place(workAreaLeft: CGFloat) {
        let limits = geometry
        cardFrame =
            draggedFrame.map(limits.fit)
            ?? store.scratchPanelFrame.map { limits.fit(NSRect($0)) }
            ?? limits.defaultFrame(workAreaLeft: workAreaLeft)
        let overhang = ScratchPanelMetrics.gripOverhang
        frame = cardFrame.insetBy(dx: -overhang, dy: -overhang)
    }

    private func drag(to frame: NSRect) {
        draggedFrame = frame
        superview?.needsLayout = true
    }

    private func endDrag() {
        guard let draggedFrame else { return }
        store.moveScratchPanel(to: draggedFrame.scratchPanelFrame)
        self.draggedFrame = nil
    }

    override func layout() {
        super.layout()
        typealias Dims = ScratchPanelMetrics
        let overhang = Dims.gripOverhang
        card.frame = bounds.insetBy(dx: overhang, dy: overhang)
        clip.frame = card.bounds.insetBy(dx: card.borderWidth, dy: card.borderWidth)
        header.frame = NSRect(x: 0, y: 0, width: clip.bounds.width, height: Dims.headerHeight)
        content.frame = NSRect(
            x: 0,
            y: Dims.headerHeight,
            width: clip.bounds.width,
            height: max(0, clip.bounds.height - Dims.headerHeight)
        )
        layoutGrips()
    }

    private func layoutGrips() {
        typealias Dims = ScratchPanelMetrics
        let thick = Dims.gripOverhang * 2
        let inset = Dims.gripOverhang + Dims.gripInset
        let corner = Dims.gripCorner
        let wide = max(0, bounds.width - inset * 2)
        let tall = max(0, bounds.height - inset * 2)
        for grip in grips {
            let left = grip.edges.contains(.left)
            let top = grip.edges.contains(.top)
            let right = grip.edges.contains(.right)
            let bottom = grip.edges.contains(.bottom)
            grip.frame =
                switch (left || right, top || bottom) {
                case (true, true):
                    NSRect(
                        x: left ? 0 : bounds.width - corner,
                        y: top ? 0 : bounds.height - corner,
                        width: corner,
                        height: corner
                    )
                case (true, false):
                    NSRect(x: left ? 0 : bounds.width - thick, y: inset, width: thick, height: tall)
                default:
                    NSRect(x: inset, y: top ? 0 : bounds.height - thick, width: wide, height: thick)
                }
        }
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
            // Re-check after await: the panel may have hidden meanwhile.
            guard isOpen, let window else { return }
            let button = header.history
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
