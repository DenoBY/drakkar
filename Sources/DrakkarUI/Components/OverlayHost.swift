import AppKit

/// A menu shown in an ``OverlayHost``, closed when another menu opens.
@MainActor
package protocol OverlayMenu: NSView {
    /// Closes the menu without choosing, running what its owner asked for on close.
    func close()
}

/// The topmost layer of a window: menus, dialogs and the stack of notices are shown in it.
///
/// It fills the window's content view and lets clicks through wherever nothing is shown. Each
/// presented overlay brings its own dismissal: a menu closes on a click outside, a dialog stays
/// until it is answered. Like a native menu, every menu also closes on a ⌘ or ⌃ shortcut, which
/// then runs, and when the window stops being key or closes. The notices lie under every menu and
/// dialog. Controls that open menus of their own can stay live under a menu (``keepLive(_:)``).
package final class OverlayHost: FlippedView {
    private var stack: [Presented] = []
    /// Controls the pointer and clicks reach through a menu's catcher.
    private let liveControls = NSHashTable<ChromeButton>.weakObjects()
    /// Watches keys while a menu is open: a ⌘ or ⌃ key closes it before it runs as a shortcut.
    private var keyMonitor: Any?
    /// The notices of the window's stack, oldest first: the newest sits in the corner.
    private var notices: [NSView] = []
    /// One area over the whole stack, gaps included, so the pointer moving from one notice to the next
    /// does not let the stack go.
    private var noticeArea: NSTrackingArea?
    /// True while the pointer is over the stack.
    private var isOverNotices = false
    /// Hears the pointer come over the stack (true) and leave it (false); it works in a window that is
    /// not key too.
    package var onNoticeHover: ((Bool) -> Void)?
    /// What posts to this window's stack; set by the stack itself.
    package weak var noticeStack: NoticeStack?

    /// Distance from the bottom edge to the lowest notice: above the status bar.
    package var noticeBase = Metrics.statusBarHeight + Metrics.noticeInset {
        didSet { layoutNotices(animated: false) }
    }
    /// Extra room under the notices for a footer of the work area, such as Review's actions.
    package var noticeLift: CGFloat = 0 {
        didSet { if noticeLift != oldValue { layoutNotices(animated: true) } }
    }
    /// Where resizable dialogs shown here keep the sizes they were dragged to; without it a size lasts
    /// only while its dialog is open.
    package weak var dialogSizes: (any DialogSizeMemory)?

    /// The host of `window`, created on first use.
    package static func of(_ window: NSWindow) -> OverlayHost? {
        guard let content = window.contentView else { return nil }
        if let host = content.subviews.last(where: { $0 is OverlayHost }) as? OverlayHost {
            if content.subviews.last !== host { content.addSubview(host, positioned: .above, relativeTo: nil) }
            return host
        }
        let host = OverlayHost(frame: content.bounds)
        host.autoresizingMask = [.width, .height]
        content.addSubview(host, positioned: .above, relativeTo: nil)
        return host
    }

    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    package static func covers(_ window: NSWindow) -> Bool {
        of(window)?.isPresenting == true || window.attachedSheet != nil
    }

    /// True while a menu or dialog is shown.
    package var isPresenting: Bool {
        !stack.isEmpty
    }

    /// The menu or dialog shown last, over the others.
    package var topmost: NSView? {
        stack.last?.view
    }

    /// Keeps `controls` live while a menu is shown, as they are without one.
    ///
    /// The hand shows over them, and a click on one opens its own menu, which closes the shown one. The control of
    /// the shown menu takes the arrow. A control is on (``ChromeButton/isOn``) while its own menu is shown: a click on
    /// it then only closes that menu. Under a dialog no control is live.
    package func keepLive(_ controls: [ChromeButton]) {
        for control in controls where !liveControls.contains(control) {
            liveControls.add(control)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(liveControlMoved),
                name: NSView.frameDidChangeNotification,
                object: control
            )
        }
    }

    /// The live control at `point` of this host; none while a dialog is shown.
    fileprivate func liveControl(at point: NSPoint) -> ChromeButton? {
        liveRects.first { $0.rect.contains(point) }?.control
    }

    /// The live controls that can take the pointer now and where they are in this host.
    fileprivate var liveRects: [(control: ChromeButton, rect: NSRect)] {
        guard !stack.contains(where: { $0.kind == .dialog }) else { return [] }
        return liveControls.allObjects.compactMap { control in
            guard control.window === window, control.isEnabled, !control.isHiddenOrHasHiddenAncestor else {
                return nil
            }
            return (control, convert(control.bounds, from: control))
        }
    }

    /// A live control that moved or resized, such as the bell narrowing as its history opens, takes its hole in
    /// the catchers' arrow along.
    @objc private func liveControlMoved() {
        invalidateCatcherCursors()
    }

    private func invalidateCatcherCursors() {
        for presented in stack {
            if let catcher = presented.catcher { window?.invalidateCursorRects(for: catcher) }
        }
        updateLiveControlCursor()
    }

    /// A mouse resting on a live control as its menu opens or closes gets no cursor update: the control's arrow
    /// or hand is set here at once.
    private func updateLiveControlCursor() {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard let control = liveControl(at: point) else { return }
        let caught = stack.contains { $0.catcher != nil }
        (control.isOn && caught ? NSCursor.arrow : NSCursor.pointingHand).set()
    }

    /// Shows `view` as a modal layer: a scrim (or a transparent click catcher) under it.
    ///
    /// - Parameters:
    ///   - view: The overlay; its frame is in this host's coordinates.
    ///   - scrim: Dims the window, as under a dialog.
    ///   - dismissOnOutsideClick: Called when the user clicks outside `view`; `nil` keeps it open.
    ///   - focus: Becomes first responder; the previous one gets focus back on dismissal.
    ///   - isPanel: A panel with menus of its own, such as Find in files; those menus open over it
    ///     without closing it (``dismissMenus(keepingPanels:)``).
    ///   - catchesClicks: False lets clicks and the pointer through around a menu, as around help shown for the
    ///     pointer, until ``catchClicks(outside:onClick:)``.
    package func present(
        _ view: NSView,
        scrim: Bool,
        dismissOnOutsideClick: (() -> Void)?,
        focus: NSView? = nil,
        isPanel: Bool = false,
        catchesClicks: Bool = true
    ) {
        if let window, OverlayHost.of(window) !== self { return }
        let catcher =
            scrim || catchesClicks ? makeCatcher(scrim: scrim, under: view, onClick: dismissOnOutsideClick) : nil
        if let catcher { addSubview(catcher) }
        addSubview(view)
        let previous = window?.firstResponder
        stack.append(
            Presented(
                view: view,
                catcher: catcher,
                previousResponder: previous,
                kind: scrim ? .dialog : .menu,
                isPanel: isPanel
            )
        )
        updateScrims()
        updateKeyMonitor()
        invalidateCatcherCursors()
        if let focus { window?.makeFirstResponder(focus) }
    }

    /// Starts catching clicks around `view`, a menu presented without catching them: `onClick` runs on a click
    /// outside it.
    package func catchClicks(outside view: NSView, onClick: @escaping () -> Void) {
        guard let index = stack.firstIndex(where: { $0.view === view }), stack[index].catcher == nil else { return }
        let catcher = makeCatcher(scrim: false, under: view, onClick: onClick)
        addSubview(catcher, positioned: .below, relativeTo: view)
        stack[index].catcher = catcher
        invalidateCatcherCursors()
    }

    private func makeCatcher(scrim: Bool, under view: NSView, onClick: (() -> Void)?) -> ClickCatcher {
        let catcher = ClickCatcher(frame: bounds, scrim: scrim)
        catcher.autoresizingMask = [.width, .height]
        catcher.onClick = onClick
        catcher.overlay = view
        return catcher
    }

    // MARK: - Closing menus like native ones

    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard let window else { return }
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        center.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateKeyMonitor()
        guard let window else { return }
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(windowResignedKey),
            name: NSWindow.didResignKeyNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification,
            object: window
        )
    }

    /// ⌘Tab or a click in another window closes the menus; a panel such as Find in files stays.
    @objc private func windowResignedKey() {
        dismissMenus(keepingPanels: true)
    }

    @objc private func windowWillClose() {
        dismissMenus()
    }

    /// Installs the key monitor while a menu is shown in a window and removes it otherwise.
    private func updateKeyMonitor() {
        let needed = window != nil && stack.contains { $0.kind == .menu }
        if needed, keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return routeKey(event)
            }
        } else if !needed, let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    /// Closes the menus on a ⌘ or ⌃ key and lets the key go on, so the shortcut runs with the
    /// focus where it was before the menu opened.
    ///
    /// The menu's own ⌘ keys (⌘↩ in Find in files) and editing keys in its search field stay with it.
    /// A dialog on top keeps every key.
    private func routeKey(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window,
            let top = stack.last, top.kind == .menu
        else { return event }
        let responder = window.firstResponder
        let editingText = responder is NSText && (responder as? NSView)?.isDescendant(of: top.view) == true
        let route = OverlayKeyRoute.of(
            modifiers: event.modifierFlags,
            key: event.shortcutCharacters,
            editingText: editingText,
            // Help shown for the pointer is in nobody's way: the key is for the tab.
            closesPane: top.catcher != nil && Keymap.pressesClosePane(event, in: NSApp.mainMenu)
        )
        guard route != .keep else { return event }
        if top.view.performKeyEquivalent(with: event) { return nil }
        // Menus under a dialog stay: the key goes on to that dialog.
        let firstAbove = (stack.lastIndex { $0.kind == .dialog } ?? -1) + 1
        for presented in stack[firstAbove...].reversed() where presented.kind == .menu {
            close(presented.view)
        }
        return route == .close ? nil : event
    }

    /// Dims the window once, under the topmost dialog.
    ///
    /// A dialog over a dialog does not darken the window twice; the one below is dimmed with the
    /// window. Catchers without the scrim still catch clicks.
    private func updateScrims() {
        let top = stack.last { $0.kind == .dialog }?.catcher
        for presented in stack where presented.kind == .dialog {
            presented.catcher?.showsScrim = presented.catcher === top
        }
    }

    // MARK: - Notices

    /// Shows `views` as the window's stack of notices, oldest first; a view left out goes.
    ///
    /// A new notice goes under every menu and dialog shown, so one that comes while a popover is open does
    /// not cover it. Clicks around the notices go through.
    package func showNotices(_ views: [NSView]) {
        let kept = Set(views.map(ObjectIdentifier.init))
        for view in notices where !kept.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        for view in views where view.superview !== self {
            view.autoresizingMask = [.minXMargin, .minYMargin]
            let lowest: NSView? = stack.first.map { $0.catcher ?? $0.view }
            if let lowest {
                addSubview(view, positioned: .below, relativeTo: lowest)
            } else {
                addSubview(view)
            }
        }
        let placed = Set(notices.map(ObjectIdentifier.init))
        notices = views
        layoutNotices(animated: views.contains { placed.contains(ObjectIdentifier($0)) })
    }

    /// Lays the notices out again, such as after one grew.
    package func relayoutNotices() {
        layoutNotices(animated: true)
    }

    /// Stacks the notices up the window's right edge: the newest in the corner, older ones above it.
    private func layoutNotices(animated: Bool) {
        var bottom = noticeBase + noticeLift
        var covered = NSRect.null
        for view in notices.reversed() {
            let origin = NSPoint(
                x: bounds.width - view.frame.width - Metrics.noticeInset,
                y: bounds.height - bottom - view.frame.height
            )
            bottom += view.frame.height + Metrics.noticeGap
            covered = covered.union(NSRect(origin: origin, size: view.frame.size))
            guard view.frame.origin != origin else { continue }
            if animated, view.superview != nil {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    view.animator().setFrameOrigin(origin)
                }
            } else {
                view.setFrameOrigin(origin)
            }
        }
        trackNotices(over: covered)
    }

    /// Puts the one tracking area over `rect`, where the notices end up, and checks where the pointer is now:
    /// a notice that slid away from under a resting pointer sends no exit.
    private func trackNotices(over rect: NSRect) {
        if let noticeArea { removeTrackingArea(noticeArea) }
        noticeArea = nil
        if !rect.isNull {
            let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
            addTrackingArea(area)
            noticeArea = area
        }
        updateNoticeHover()
    }

    /// The pointer is over the notices only where this window is the one it points at: under another window, its
    /// own or another app's, the place of the notices holds nothing.
    private func updateNoticeHover() {
        var over = false
        if let window, let noticeArea {
            let atPointer = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
            over =
                atPointer == window.windowNumber
                && noticeArea.rect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
        guard over != isOverNotices else { return }
        isOverNotices = over
        onNoticeHover?(over)
    }

    override package func mouseEntered(with event: NSEvent) {
        guard event.trackingArea === noticeArea else { return super.mouseEntered(with: event) }
        updateNoticeHover()
    }

    override package func mouseExited(with event: NSEvent) {
        guard event.trackingArea === noticeArea else { return super.mouseExited(with: event) }
        updateNoticeHover()
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutNotices(animated: false)
    }

    /// Removes an overlay and gives focus back to what had it before.
    ///
    /// When something outside the overlay took the focus while it was open (a shortcut opened a
    /// tab, a dialog came up over a menu), the focus stays there: the view that had it before may
    /// be hidden or gone by now.
    package func dismiss(_ view: NSView) {
        guard let index = stack.firstIndex(where: { $0.view === view }) else { return }
        let presented = stack.remove(at: index)
        let focused = window?.firstResponder as? NSView
        let focusMovedAway = focused.map { $0.window === window && !$0.isDescendant(of: presented.view) } ?? false
        presented.view.removeFromSuperview()
        presented.catcher?.removeFromSuperview()
        updateScrims()
        updateKeyMonitor()
        invalidateCatcherCursors()
        guard let window, !focusMovedAway else { return }
        if let previous = presented.previousResponder as? NSView, previous.window === window,
            !previous.isHiddenOrHasHiddenAncestor
        {
            window.makeFirstResponder(previous)
        } else {
            window.makeFirstResponder(nil)
        }
    }

    /// Removes every menu but `kept`, keeping dialogs, and panels when `keepingPanels`.
    package func dismissMenus(keepingPanels: Bool = false, keeping kept: NSView? = nil) {
        for presented in stack.reversed() where presented.kind == .menu {
            if keepingPanels && presented.isPanel { continue }
            if presented.view === kept { continue }
            close(presented.view)
        }
    }

    /// Closes a menu through its own `close()`, so its owner's clean-up runs.
    private func close(_ view: NSView) {
        (view as? any OverlayMenu)?.close() ?? dismiss(view)
    }

    private struct Presented {
        enum Kind { case menu, dialog }
        let view: NSView
        var catcher: ClickCatcher?
        let previousResponder: NSResponder?
        let kind: Kind
        let isPanel: Bool
    }
}

/// Covers the window under a menu or dialog: dims it, swallows clicks, closes menus; lets the pointer and
/// clicks through to the host's live controls (``OverlayHost/keepLive(_:)``).
final class ClickCatcher: NSView {
    var onClick: (() -> Void)?
    /// The menu or dialog shown over this catcher.
    weak var overlay: NSView?
    /// Dims the window; a catcher under a menu, or over another dialog, stays clear.
    var showsScrim: Bool {
        didSet { needsDisplay = true }
    }

    init(frame: NSRect, scrim: Bool) {
        showsScrim = scrim
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = showsScrim ? Theme.Color.scrim.nsColor.cgColor : NSColor.clear.cgColor
    }

    private var host: OverlayHost? { superview as? OverlayHost }

    /// Where the catcher shows the arrow: everywhere but over the live controls.
    var arrowRects: [NSRect] {
        let holes = host.map { host in host.liveRects.map { convert($0.rect, from: host) } } ?? []
        return bounds.subtracting(holes)
    }

    // A live control takes the click itself, unless its own menu is shown: then the click only closes that menu.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let control = host?.liveControl(at: point), !control.isOn { return nil }
        return super.hitTest(point)
    }

    // Hides the hand and I-beam of the covered window; the menu or dialog on top sets its own.
    override func resetCursorRects() {
        for rect in arrowRects { addCursorRect(rect, cursor: .arrow) }
    }

    // The control whose menu is shown takes the arrow, as the rest of the covered window: its click lands
    // here and only closes the menu.
    override func cursorUpdate(with event: NSEvent) {
        if let host, let control = host.liveControl(at: host.convert(event.locationInWindow, from: nil)) {
            (control.isOn ? NSCursor.arrow : NSCursor.pointingHand).set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if !isOnOverlay(event) { onClick?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        if !isOnOverlay(event) { onClick?() }
    }

    // AppKit hands a click that a view leaves unhandled to the sibling under it: a click on an empty
    // spot of the overlay arrives here and is not a click outside.
    private func isOnOverlay(_ event: NSEvent) -> Bool {
        guard let overlay, overlay.superview != nil else { return false }
        return overlay.bounds.contains(overlay.convert(event.locationInWindow, from: nil))
    }

    // The window's drag area must not move the window through a menu's catcher.
    override var mouseDownCanMoveWindow: Bool { false }

    override func scrollWheel(with event: NSEvent) {}
}

extension NSRect {
    /// What is left of the rect without `holes`, as rects that do not overlap.
    fileprivate func subtracting(_ holes: [NSRect]) -> [NSRect] {
        holes.reduce([self]) { pieces, hole in pieces.flatMap { $0.subtracting(hole) } }
    }

    /// What is left of the rect without `hole`: the bands above and below it and the pieces beside it.
    private func subtracting(_ hole: NSRect) -> [NSRect] {
        let hole = intersection(hole)
        guard !hole.isEmpty else { return [self] }
        return [
            NSRect(x: minX, y: minY, width: width, height: hole.minY - minY),
            NSRect(x: minX, y: hole.maxY, width: width, height: maxY - hole.maxY),
            NSRect(x: minX, y: hole.minY, width: hole.minX - minX, height: hole.height),
            NSRect(x: hole.maxX, y: hole.minY, width: maxX - hole.maxX, height: hole.height),
        ].filter { !$0.isEmpty }
    }
}
