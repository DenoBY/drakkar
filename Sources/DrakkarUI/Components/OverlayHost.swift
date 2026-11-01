import AppKit
import DrakkarCore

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
/// dialog.
package final class OverlayHost: FlippedView {
    private var stack: [Presented] = []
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

    /// True while a menu or dialog is shown.
    package var isPresenting: Bool {
        !stack.isEmpty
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
    package func present(
        _ view: NSView,
        scrim: Bool,
        dismissOnOutsideClick: (() -> Void)?,
        focus: NSView? = nil,
        isPanel: Bool = false
    ) {
        if let window, OverlayHost.of(window) !== self { return }
        let catcher = ClickCatcher(frame: bounds, scrim: scrim)
        catcher.autoresizingMask = [.width, .height]
        catcher.onClick = dismissOnOutsideClick
        catcher.overlay = view
        addSubview(catcher)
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
        if let focus { window?.makeFirstResponder(focus) }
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
            editingText: editingText
        )
        guard route == .closeAndPass else { return event }
        if top.view.performKeyEquivalent(with: event) { return nil }
        // Menus under a dialog stay: the key goes on to that dialog.
        let firstAbove = (stack.lastIndex { $0.kind == .dialog } ?? -1) + 1
        for presented in stack[firstAbove...].reversed() where presented.kind == .menu {
            close(presented.view)
        }
        return event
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

    private func updateNoticeHover() {
        var over = false
        if let window, let noticeArea {
            over = noticeArea.rect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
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
        guard let window, !focusMovedAway else { return }
        if let previous = presented.previousResponder as? NSView, previous.window === window,
            !previous.isHiddenOrHasHiddenAncestor
        {
            window.makeFirstResponder(previous)
        } else {
            window.makeFirstResponder(nil)
        }
    }

    /// Removes every menu, keeping dialogs, and panels when `keepingPanels`.
    package func dismissMenus(keepingPanels: Bool = false) {
        for presented in stack.reversed() where presented.kind == .menu {
            if keepingPanels && presented.isPanel { continue }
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
        let catcher: ClickCatcher?
        let previousResponder: NSResponder?
        let kind: Kind
        let isPanel: Bool
    }
}

/// Covers the window under a menu or dialog: dims it, swallows clicks, closes menus.
private final class ClickCatcher: NSView {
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

    // Hides the hand and I-beam of the covered window; the menu or dialog on top sets its own.
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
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
