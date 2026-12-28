import AppKit
import DrakkarModel
import GhosttyKit

/// An NSView hosting one libghostty surface: a live terminal.
///
/// The surface (and the process in it) starts the first time the view has a window
/// and a non-zero size, or with ``start(grid:)``, and stops when the view is deallocated.
package final class TerminalView: NSView {
    /// Receives what the program in the terminal does; capture the owner weakly.
    package var onEvent: ((TerminalEvent) -> Void)?
    /// The latest title set by the program.
    package private(set) var title = ""
    /// The latest working directory reported by the shell.
    package private(set) var workingDirectory: String?
    /// The link under the mouse, if any.
    package private(set) var hoveredLink: String?
    /// Columns and rows of the terminal; `nil` until the surface exists.
    package private(set) var gridSize: TerminalGridSize?
    /// Where the screen is in the scrollback; `nil` until libghostty reports it.
    package private(set) var scrollbar: TerminalScrollbar?
    /// Runs when the user scrolls or ``scrollbar`` changes; `byUser` is true for the wheel, the scroll keys,
    /// find and ``scroll(toRow:)``, false for output that moved the screen.
    package var onScroll: ((_ byUser: Bool) -> Void)?
    /// Takes the image or files pasted or dropped on the terminal in its place.
    ///
    /// For a program that can read neither this Mac's clipboard nor its paths, as one on another machine; `nil`
    /// pastes them here. Capture the owner weakly.
    package var onTransfer: ((TerminalTransfer) -> Void)?
    /// Offered each key before the program gets it, except while an input method composes; true keeps it from it.
    ///
    /// Capture the owner weakly.
    package var takesKey: ((NSEvent) -> Bool)?
    /// The clipboard copy and paste use; scenarios give their own, so the user's stays as it was.
    package var pasteboard = NSPasteboard.general

    let app: TerminalApp
    private let launch: TerminalLaunch
    private let token: SurfaceToken
    private(set) var surface: ghostty_surface_t?
    // Kept until the surface is freed (TERM-4), although libghostty copies them today.
    private var launchStrings: LaunchStrings?
    private var pendingText: [(text: String, submit: Bool)] = []
    /// Set when libghostty refused the surface; the view tries once more on ``retryStart()`` or when it is
    /// put in a window again.
    private(set) var surfaceFailed = false
    private static let pendingTextLimit = 16
    private var eventMonitor: Any?
    private var cursor = NSCursor.iBeam
    private var reportedVisible: Bool?
    private var suppressNextLeftMouseUp = false
    /// True between a left press sent to libghostty and its release.
    private var leftPressSent = false

    /// When the user last scrolled; a move of the screen soon after counts as theirs.
    private var userScrolledAt: ContinuousClock.Instant?
    /// How long after a scroll key or a find move the screen's move is still the user's.
    private static let userScrollWindow = Duration.milliseconds(500)
    lazy var searchDriver = TerminalSearchDriver { [weak self] action in
        self?.performSearchBinding(action) ?? false
    }
    var elsewhere = TerminalElsewhere()
    var searchJump = TerminalSearchJump()
    private var jumpCorrection: Task<Void, Never>?
    /// How far from the top a match find jumps to must stay below, in points: the find card over the text.
    package var searchCover: CGFloat = 0

    private(set) var focused = false
    /// Whether the program waits for a password; typing it then uses Secure Keyboard Entry.
    private var passwordPrompt = false
    /// The size of one cell in points, for placing the input method window.
    var cellSize = NSSize.zero

    var markedText = NSMutableAttributedString()
    var keyTextAccumulator: [String]?
    var lastPerformKeyEvent: TimeInterval?
    var leadSurrogate: UTF16.CodeUnit?

    static let log = DrakkarLog(.terminal)

    /// Creates a terminal for `launch`; nothing runs until the view is on screen.
    package init(app: TerminalApp, launch: TerminalLaunch = TerminalLaunch()) {
        self.app = app
        self.launch = launch
        token = SurfaceToken(handlesChildExit: launch.exitNotice == .app)
        super.init(frame: .zero)
        wantsLayer = true
        token.view = self
        registerForDraggedTypes([.string, .fileURL])
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .leftMouseDown]) { [weak self] event in
            self?.handleLocalEvent(event) ?? event
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        app.secureInput.remove(ObjectIdentifier(self))
        if let surface {
            ghostty_surface_free(surface)
        }
        elsewhere.redrawing?.cancel()
        tap?.finish()
    }

    // MARK: - Public API

    /// Whether the program in the terminal has exited.
    package var processExited: Bool {
        guard let surface else { return false }
        return ghostty_surface_process_exited(surface)
    }

    /// Whether closing the pane would interrupt a running program.
    ///
    /// True while the cursor is away from the prompt the shell marks (OSC 133, with
    /// `confirm-close-surface = true`); a shell that marks no prompt always counts as running.
    package var needsConfirmQuit: Bool {
        guard let surface else { return false }
        return ghostty_surface_needs_confirm_quit(surface)
    }

    /// The pid of the program in front of the terminal's shell; `nil` when libghostty does not know it.
    package var foregroundProcessID: Int32? {
        guard let surface else { return nil }
        let pid = ghostty_surface_foreground_pid(surface)
        return pid > 0 && pid <= UInt64(Int32.max) ? Int32(pid) : nil
    }

    /// The process session of the terminal, which every program started in it shares and no other process can
    /// join; `nil` once its shell is gone.
    ///
    /// The program in front is a process group, whose id stays after its leader exits and may then be another
    /// process's pid: the session counts only while its leader is a child of Drakkar, as the terminal's own is.
    package var processSession: Int32? {
        guard !processExited, let pid = foregroundProcessID else { return nil }
        return Self.session(inFront: pid)
    }

    /// Returns the session of the process group `pid` when the session's leader is a child of this process.
    static func session(inFront pid: pid_t) -> Int32? {
        let session = getsid(pid)
        guard session > 0, parent(of: session) == getpid() else { return nil }
        return session
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(bitPattern: info.pbsi_ppid)
    }

    /// How long the program may take to end after SIGHUP before its process group gets SIGKILL.
    static let hangUpGrace = Duration.seconds(5)

    /// Ends what runs in the terminal as closing the terminal would, SIGHUP to the program in front and to
    /// the session around it (a shell a `claude` was typed in), and keeps the surface: its last screen
    /// stays and the exit comes as usual.
    ///
    /// Groups still there after ``hangUpGrace`` get SIGKILL, even when the view is gone by then. Drakkar's own
    /// session is never signalled.
    package func hangUp() {
        guard !processExited, let pid = foregroundProcessID else { return }
        ProcessHangUp.hangUp(pid, grace: Self.hangUpGrace)
    }

    /// Sends text as a paste: bracketed when the program asked for bracketed paste.
    ///
    /// - Parameters:
    ///   - text: Text to insert at the prompt.
    ///   - submit: Press Return after the text, e.g. to send a prompt to claude.
    package func sendText(_ text: String, submit: Bool = false) {
        guard let surface else {
            // Kept across a refused surface, which is tried again on Retry or in the next window; the cap
            // keeps a pane that never gets one from collecting every prompt sent to it.
            if pendingText.count < Self.pendingTextLimit {
                pendingText.append((text, submit))
            } else {
                Self.log.error("Text for a terminal without a surface dropped")
            }
            return
        }
        if !text.isEmpty {
            text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
        }
        if submit { pressReturn(surface) } else if !text.isEmpty { onEvent?(.textEntered) }
    }

    /// Reads the text currently visible on screen, without the scrollback.
    ///
    /// - Returns: The visible lines joined with newlines, or `nil` before the surface
    ///   exists or when libghostty cannot read the screen.
    package func readVisibleText() -> String? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(
                tag: GHOSTTY_POINT_VIEWPORT,
                coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT,
                x: 0,
                y: 0
            ),
            rectangle: false
        )
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let bytes = text.text, text.text_len > 0 else { return "" }
        return String(bytes: UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len)), encoding: .utf8)
    }

    /// Makes the text one step larger (⌘+).
    @objc package func increaseFontSize(_ sender: Any?) {
        performBinding("increase_font_size:1")
    }

    /// Makes the text one step smaller (⌘−).
    @objc package func decreaseFontSize(_ sender: Any?) {
        performBinding("decrease_font_size:1")
    }

    /// Returns the text to the configured size (⌘0).
    @objc package func resetFontSize(_ sender: Any?) {
        performBinding("reset_font_size")
    }

    @discardableResult
    func performBinding(_ action: String) -> Bool {
        guard let surface else { return false }
        let done = action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
        if !done { Self.log.error("Terminal action failed: \(action)") }
        return done
    }

    private func pressReturn(_ surface: ghostty_surface_t) {
        // kVK_Return; libghostty encodes Return from the key, so no text is attached.
        let returnKeyCode: UInt32 = 0x24
        var key = ghostty_input_key_s()
        key.keycode = returnKeyCode
        key.mods = GHOSTTY_MODS_NONE
        key.consumed_mods = GHOSTTY_MODS_NONE
        key.action = GHOSTTY_ACTION_PRESS
        _ = ghostty_surface_key(surface, key)
        key.action = GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, key)
    }

    /// Tries again to create a terminal libghostty refused; does nothing while one runs.
    ///
    /// Text sent meanwhile is typed once the terminal is up; a new refusal sends
    /// ``TerminalEvent/startFailed`` again.
    package func retryStart() {
        guard surface == nil else { return }
        surfaceFailed = false
        updateSurfaceSize()
    }

    // MARK: - Surface lifecycle

    /// Creates the surface on the first non-zero size: a zero-sized surface renders blank (TERM-3).
    func updateSurfaceSize() {
        let fits = window != nil && bounds.width > 0 && bounds.height > 0
        if fits, let window, surface == nil, !surfaceFailed { createSurface(scale: window.backingScaleFactor) }
        if let heldGrid {
            setSurfaceSize(pixels(of: heldGrid))
        } else if fits {
            setSurfaceSize(convertToBacking(bounds).size)
        }
    }

    func setSurfaceSize(_ pixels: NSSize) {
        guard let surface else { return }
        ghostty_surface_set_size(surface, UInt32(pixels.width), UInt32(pixels.height))
        updateGridSize()
        placeHeldSurface()
    }

    /// Reads the grid libghostty derived from the size and the font, and reports a change.
    private func updateGridSize() {
        guard let surface else { return }
        let size = ghostty_surface_size(surface)
        let grid = TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows))
        guard grid != gridSize else { return }
        gridSize = grid
        onEvent?(.gridSizeChanged(grid))
    }

    private func cellSizeChanged(_ pixels: NSSize) {
        cellSize = NSSize(width: pixels.width / surfaceScale, height: pixels.height / surfaceScale)
        // A new font size changes the grid without a resize, and a held grid keeps its own with one.
        if heldGrid == nil { updateGridSize() } else { updateSurfaceSize() }
    }

    func createSurface(scale: CGFloat) {
        let strings = LaunchStrings(launch)
        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(
            macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque())
        )
        config.userdata = Unmanaged.passUnretained(token).toOpaque()
        config.scale_factor = scale
        config.working_directory = strings.workingDirectory
        config.command = strings.command
        config.initial_input = strings.initialInput
        config.env_vars = strings.environment
        config.env_var_count = strings.environmentCount
        guard let surface = ghostty_surface_new(app.handle, &config) else {
            // Retrying on every resize would only repeat the failure.
            Self.log.error("ghostty_surface_new failed")
            surfaceFailed = true
            onEvent?(.startFailed)
            return
        }
        self.surface = surface
        launchStrings = strings
        onEvent?(.started)

        updateContentScale()
        updateDisplay()
        ghostty_surface_set_color_scheme(surface, GHOSTTY_COLOR_SCHEME_DARK)
        ghostty_surface_set_focus(surface, focused)
        updateOcclusion()

        let queued = pendingText
        pendingText = []
        for item in queued { sendText(item.text, submit: item.submit) }
    }

    private func updateContentScale() {
        guard let surface, let window else { return }
        ghostty_surface_set_content_scale(surface, window.backingScaleFactor, window.backingScaleFactor)
    }

    // The renderer syncs to the display's refresh rate, so it must follow the window
    // between screens.
    private func updateDisplay() {
        guard let surface, let screen = window?.screen else { return }
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        ghostty_surface_set_display_id(surface, number?.uint32Value ?? 0)
    }

    /// Tells the renderer whether anyone can see the terminal, so hidden panes stop drawing.
    private func updateOcclusion() {
        guard let surface else { return }
        let uncovered = window.map { $0.occlusionState.contains(.visible) || app.drawsCoveredWindows } ?? false
        let visible = uncovered && !isHiddenOrHasHiddenAncestor
        guard visible != reportedVisible else { return }
        reportedVisible = visible
        ghostty_surface_set_occlusion(surface, visible)
    }

    // MARK: - NSView

    override package var acceptsFirstResponder: Bool { true }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSurfaceSize()
    }

    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard let window else { return }
        // AppKit does not call resignFirstResponder when a focused view leaves its
        // window (e.g. moved into a new split), so libghostty would keep it focused.
        focusDidChange(false)
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        center.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: window)
        center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        surfaceFailed = false
        if let window {
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(windowOcclusionChanged),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: window
            )
            center.addObserver(
                self,
                selector: #selector(windowScreenChanged),
                name: NSWindow.didChangeScreenNotification,
                object: window
            )
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                center.addObserver(self, selector: #selector(windowKeyChanged), name: name, object: window)
            }
        }
        updateSurfaceSize()
        updateDisplay()
        updateOcclusion()
    }

    override package func viewDidHide() {
        super.viewDidHide()
        updateOcclusion()
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        updateOcclusion()
    }

    override package func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window {
            // The renderer draws at the backing scale itself; the compositor must not scale again.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surfaceLayer?.contentsScale = window.backingScaleFactor
            CATransaction.commit()
        }
        updateContentScale()
        updateSurfaceSize()
    }

    @objc private func windowOcclusionChanged() {
        updateOcclusion()
    }

    @objc private func windowScreenChanged() {
        updateDisplay()
        // The new screen may have another scale factor.
        viewDidChangeBackingProperties()
    }

    @objc private func windowKeyChanged() {
        updateSecureInput()
    }

    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusDidChange(true) }
        return accepted
    }

    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { focusDidChange(false) }
        return resigned
    }

    private func focusDidChange(_ focused: Bool) {
        guard self.focused != focused else { return }
        self.focused = focused
        if !focused {
            suppressNextLeftMouseUp = false
            releaseLostLeftPress()
        }
        if let surface { ghostty_surface_set_focus(surface, focused) }
        updateSecureInput()
        onEvent?(.focusChanged(focused))
    }

    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: - Actions from libghostty

    func handle(_ action: SurfaceAction) {
        switch action {
        case .event(let event):
            remember(event)
            onEvent?(event)
        case .mouseShape(let shape):
            cursor = TerminalInput.cursor(shape)
            window?.invalidateCursorRects(for: self)
        case .mouseVisible(let visible):
            if !visible { NSCursor.setHiddenUntilMouseMoves(true) }
        case .hoverLink(let link):
            hoveredLink = link
        case .cellSize(let width, let height):
            cellSizeChanged(NSSize(width: Double(width), height: Double(height)))
        case .rendererHealthy(let healthy):
            if !healthy { Self.log.error("Terminal renderer is unhealthy") }
        case .passwordPrompt(let prompting):
            passwordPrompt = prompting
            updateSecureInput()
        case .searchTotal, .searchSelected, .scrollbar:
            handleScreenAction(action)
        }
    }

    /// Find's matches and where the screen is in the scrollback.
    private func handleScreenAction(_ action: SurfaceAction) {
        switch action {
        case .searchTotal(let total):
            searchDriver.received(total: total)
        case .searchSelected(let selected):
            searchDriver.received(selectedFromNewest: selected)
        case .scrollbar(let new):
            let old = scrollbar
            let moved = new.offset != old?.offset
            scrollbar = new
            if searchJump.screenMoved(from: old, to: new, at: .now) { scheduleJumpCorrection() }
            let recent = userScrolledAt.map { ContinuousClock.now - $0 < Self.userScrollWindow } ?? false
            onScroll?(moved && recent)
        default:
            break
        }
    }

    /// Moves a match find jumped to below the find card, once the screen stays put.
    private func scheduleJumpCorrection() {
        jumpCorrection?.cancel()
        jumpCorrection = Task { [weak self] in
            try? await Task.sleep(for: TerminalSearchJump.settleDelay)
            guard !Task.isCancelled, let self, let screen = self.scrollbar else { return }
            let height = self.cellSize.height
            if let row = self.searchJump.correction(of: screen, cover: self.searchCover, rowHeight: height) {
                self.performSearchBinding("scroll_to_row:\(row)")
            }
        }
    }

    /// Notes a bound key that scrolls (⌘Home, ⌘PgUp, ⌘↑…): the screen moves as the user asked.
    func noteScrollKey(_ event: NSEvent) {
        if TerminalInput.isScrollKey(keyCode: event.keyCode) { markUserScroll() }
    }

    /// Notes that the user scrolled, so the screen's next move is shown as theirs and a find jump's correction still
    /// to come does not move it again.
    func markUserScroll() {
        userScrolledAt = .now
        cancelJumpCorrection()
    }

    /// Drops the correction of a find jump that has not run yet.
    func cancelJumpCorrection() {
        jumpCorrection?.cancel()
        jumpCorrection = nil
        searchJump.cancel()
    }

    // `focused` is first responder in its own window, which may not be the one typed into.
    private func updateSecureInput() {
        let typedInto = focused && window?.isKeyWindow == true
        app.secureInput.update(ObjectIdentifier(self), prompting: passwordPrompt, focused: typedInto)
    }

    private func remember(_ event: TerminalEvent) {
        switch event {
        case .titleChanged(let newTitle): title = newTitle
        case .workingDirectoryChanged(let directory): workingDirectory = directory
        case .childExited, .closeRequested(processAlive: false): endTapAfterExit()
        default: break
        }
    }

    // MARK: - Mouse

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyUp: localKeyUp(event)
        case .leftMouseDown: localLeftMouseDown(event)
        default: event
        }
    }

    // Command-modified keyUp events never reach the responder chain.
    private func localKeyUp(_ event: NSEvent) -> NSEvent? {
        // Every terminal view of every window monitors the app's events; only the window's own
        // focused terminal takes the release.
        guard event.modifierFlags.contains(.command), focused, let window, event.window === window else {
            return event
        }
        keyUp(with: event)
        return nil
    }

    // A click on an unfocused pane only moves focus: it must not reach the program as a
    // click. Handled here rather than with `acceptsFirstMouse`, which would deliver it.
    private func localLeftMouseDown(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window, Self.view(at: event.locationInWindow, in: window) === self
        else { return event }
        suppressNextLeftMouseUp = false
        guard window.firstResponder !== self else { return event }
        if NSApp.isActive && window.isKeyWindow {
            window.makeFirstResponder(self)
            suppressNextLeftMouseUp = true
            return nil
        }
        // The window is being activated by this click: AppKit still needs the event.
        window.makeFirstResponder(self)
        return event
    }

    /// The deepest view of `window` under `windowPoint`, as a click there would reach it.
    ///
    /// `hitTest(_:)` takes a point in the superview's space; the content view's own space is flipped
    /// in Drakkar, so converting to it would mirror the point vertically.
    package static func view(at windowPoint: NSPoint, in window: NSWindow) -> NSView? {
        guard let contentView = window.contentView else { return nil }
        let point = contentView.superview?.convert(windowPoint, from: nil) ?? windowPoint
        return contentView.hitTest(point)
    }

    override package func updateTrackingAreas() {
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
                owner: self,
                userInfo: nil
            )
        )
        super.updateTrackingAreas()
    }

    override package func mouseDown(with event: NSEvent) {
        // The app's monitor focuses a clicked terminal first; a press handed straight to the view still does.
        if let window, window.firstResponder !== self { window.makeFirstResponder(self) }
        if let onCoveredPress {
            suppressNextLeftMouseUp = true
            return onCoveredPress()
        }
        // AppKit can still deliver a press the monitor swallowed to focus the pane; its release
        // is dropped, so the press must not reach libghostty either or it stays held.
        guard let surface, !suppressNextLeftMouseUp else { return }
        // libghostty starts the selection at the last reported position; no mouseMoved
        // arrives when the pointer is still since a menu or another window covered it.
        sendMousePosition(event)
        leftPressSent = true
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, mods(event))
    }

    override package func mouseUp(with event: NSEvent) {
        if suppressNextLeftMouseUp {
            suppressNextLeftMouseUp = false
            return
        }
        guard let surface else { return }
        leftPressSent = false
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, mods(event))
        ghostty_surface_mouse_pressure(surface, 0, 0)
    }

    /// Releases a left press whose mouse-up never arrived, so a selection does not follow the pointer.
    ///
    /// A press still marked as sent while the left button is up lost its release somewhere on the
    /// way. Held on, it would turn the next position outside the view into a selection scrolling up.
    private func releaseLostLeftPress() {
        guard leftPressSent, NSEvent.pressedMouseButtons & 1 == 0, let surface else { return }
        leftPressSent = false
        Self.log.notice("Released a left press whose mouse-up was lost")
        let mods = TerminalInput.mods(NSEvent.modifierFlags)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, mods)
        ghostty_surface_mouse_pressure(surface, 0, 0)
    }

    override package func rightMouseDown(with event: NSEvent) {
        guard let surface,
            ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, mods(event))
        else { return super.rightMouseDown(with: event) }
    }

    override package func rightMouseUp(with event: NSEvent) {
        guard let surface,
            ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, mods(event))
        else { return super.rightMouseUp(with: event) }
    }

    override package func otherMouseDown(with event: NSEvent) {
        guard let surface else { return }
        let button = TerminalInput.mouseButton(event.buttonNumber)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, button, mods(event))
    }

    override package func otherMouseUp(with event: NSEvent) {
        guard let surface else { return }
        let button = TerminalInput.mouseButton(event.buttonNumber)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, button, mods(event))
    }

    override package func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        releaseLostLeftPress()
        // The position was reset to -1 on exit; mouse reporting depends on it being inside.
        sendMousePosition(event)
    }

    override package func mouseExited(with event: NSEvent) {
        // A drag keeps reporting positions outside the view.
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        releaseLostLeftPress()
        ghostty_surface_mouse_pos(surface, -1, -1, mods(event))
    }

    override package func mouseMoved(with event: NSEvent) {
        releaseLostLeftPress()
        // Under a dialog or menu over the terminal the mouse is outside: no link lights up and
        // libghostty asks for no cursor shape there.
        guard let window, Self.view(at: event.locationInWindow, in: window)?.isDescendant(of: self) == true else {
            if let surface { ghostty_surface_mouse_pos(surface, -1, -1, mods(event)) }
            return
        }
        sendMousePosition(event)
    }

    override package func mouseDragged(with event: NSEvent) {
        sendMousePosition(event)
    }

    override package func rightMouseDragged(with event: NSEvent) {
        sendMousePosition(event)
    }

    override package func otherMouseDragged(with event: NSEvent) {
        sendMousePosition(event)
    }

    override package func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        markUserScroll()
        onScroll?(true)
        var deltaX = event.scrollingDeltaX
        var deltaY = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            // Trackpad deltas are small; Ghostty doubles them for a natural speed.
            deltaX *= 2
            deltaY *= 2
        }
        ghostty_surface_mouse_scroll(surface, deltaX, deltaY, TerminalInput.scrollMods(event))
    }

    override package func pressureChange(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_pressure(surface, UInt32(event.stage), Double(event.pressure))
    }

    private func sendMousePosition(_ event: NSEvent) {
        guard let surface, !isCovered else { return }
        let point = convert(event.locationInWindow, from: nil)
        // libghostty's origin is the top-left corner.
        ghostty_surface_mouse_pos(surface, point.x - surfaceFrame.minX, surfaceFrame.maxY - point.y, mods(event))
    }

    private func mods(_ event: NSEvent) -> ghostty_input_mods_e {
        TerminalInput.mods(event.modifierFlags)
    }

    // MARK: - Drag and drop

    override package func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !isCovered else { return [] }
        let types = Set(sender.draggingPasteboard.types ?? [])
        return types.isDisjoint(with: [.string, .fileURL]) ? [] : .copy
    }

    override package func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard !isCovered else { return false }
        if let onTransfer, let transfer = sender.draggingPasteboard.terminalTransfer {
            onTransfer(transfer)
            return true
        }
        guard let text = sender.draggingPasteboard.terminalText else { return false }
        sendText(text)
        return true
    }
}

/// The surface's userdata for libghostty: a stable object that outlives the surface.
///
/// The view owns it, and it is released only after `ghostty_surface_free` returns, so a
/// callback in flight can always dereference it; `view` is `nil` once the view is gone.
final class SurfaceToken {
    weak var view: TerminalView?
    /// True when the app shows its own notice after the command exits, so libghostty prints none.
    nonisolated let handlesChildExit: Bool

    init(handlesChildExit: Bool) {
        self.handlesChildExit = handlesChildExit
    }

    nonisolated static func from(_ userdata: UnsafeMutableRawPointer?) -> SurfaceToken? {
        userdata.map { Unmanaged<SurfaceToken>.fromOpaque($0).takeUnretainedValue() }
    }
}

/// C copies of a launch's strings, alive as long as the surface that uses them.
nonisolated final class LaunchStrings {
    let workingDirectory: UnsafePointer<CChar>?
    let command: UnsafePointer<CChar>?
    let initialInput: UnsafePointer<CChar>?
    let environment: UnsafeMutablePointer<ghostty_env_var_s>?
    let environmentCount: Int
    private let allocated: [UnsafeMutablePointer<CChar>]

    init(_ launch: TerminalLaunch) {
        var allocated: [UnsafeMutablePointer<CChar>] = []
        func copy(_ string: String?) -> UnsafePointer<CChar>? {
            guard let string, let pointer = strdup(string) else { return nil }
            allocated.append(pointer)
            return UnsafePointer(pointer)
        }
        workingDirectory = copy(launch.workingDirectory?.path)
        command = copy(launch.command)
        initialInput = copy(launch.initialInput)
        let variables = launch.environment.sorted { $0.key < $1.key }.compactMap { variable -> ghostty_env_var_s? in
            guard let key = copy(variable.key), let value = copy(variable.value) else { return nil }
            return ghostty_env_var_s(key: key, value: value)
        }
        environmentCount = variables.count
        if variables.isEmpty {
            environment = nil
        } else {
            let buffer = UnsafeMutablePointer<ghostty_env_var_s>.allocate(capacity: variables.count)
            buffer.initialize(from: variables, count: variables.count)
            environment = buffer
        }
        self.allocated = allocated
    }

    deinit {
        allocated.forEach { free($0) }
        environment?.deinitialize(count: environmentCount)
        environment?.deallocate()
    }
}

extension NSPasteboard {
    /// The pasteboard as terminal input: shell-escaped paths for files, else the string.
    var terminalText: String? {
        let parts = (pasteboardItems ?? []).compactMap { item -> String? in
            if let plist = item.propertyList(forType: .fileURL),
                let url = NSURL(pasteboardPropertyList: plist, ofType: .fileURL) as URL?,
                url.isFileURL
            {
                return url.path.shellEscaped
            }
            return item.string(forType: .string)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
