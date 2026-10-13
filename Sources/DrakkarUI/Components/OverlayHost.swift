import AppKit
import DrakkarCore

/// A menu shown in an ``OverlayHost``, closed when another menu opens.
@MainActor
package protocol OverlayMenu: NSView {
    /// Closes the menu without choosing, running what its owner asked for on close.
    func close()
}

/// The topmost layer of a window: menus, dialogs and notices are shown in it.
///
/// It fills the window's content view and lets clicks through wherever nothing is shown. Each
/// presented overlay brings its own dismissal: a menu closes on a click outside, a dialog stays
/// until it is answered.
package final class OverlayHost: FlippedView {
    private var stack: [Presented] = []

    /// Distance from the bottom edge to the lowest notice: above the status bar.
    package var noticeBase = Metrics.statusBarHeight + Metrics.noticeInset {
        didSet { layoutNotices(animated: false) }
    }
    /// Extra room under the notices for a footer of the work area, such as Review's actions.
    package var noticeLift: CGFloat = 0 {
        didSet { if noticeLift != oldValue { layoutNotices(animated: true) } }
    }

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
        stack.contains { $0.kind != .notice }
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
        if let focus { window?.makeFirstResponder(focus) }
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

    /// Shows a non-modal view, such as a notice; clicks around it go through.
    package func presentNotice(_ view: NSView) {
        addSubview(view)
        stack.append(Presented(view: view, catcher: nil, previousResponder: nil, kind: .notice, isPanel: false))
        layoutNotices(animated: false)
    }

    /// Stacks the notices up the window's right edge: the newest in the corner, older ones above it.
    private func layoutNotices(animated: Bool) {
        var bottom = noticeBase + noticeLift
        for presented in stack.reversed() where presented.kind == .notice {
            let view = presented.view
            let origin = NSPoint(
                x: bounds.width - view.frame.width - Metrics.noticeInset,
                y: bounds.height - bottom - view.frame.height
            )
            bottom += view.frame.height + Metrics.noticeGap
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
    }

    /// Removes an overlay and gives focus back to what had it before.
    package func dismiss(_ view: NSView) {
        guard let index = stack.firstIndex(where: { $0.view === view }) else { return }
        let presented = stack.remove(at: index)
        presented.view.removeFromSuperview()
        presented.catcher?.removeFromSuperview()
        updateScrims()
        if presented.kind == .notice { layoutNotices(animated: true) }
        if let previous = presented.previousResponder as? NSView, previous.window === window {
            window?.makeFirstResponder(previous)
        } else if presented.kind != .notice {
            window?.makeFirstResponder(nil)
        }
    }

    /// Removes every menu, keeping dialogs and notices, and panels when `keepingPanels`.
    package func dismissMenus(keepingPanels: Bool = false) {
        for presented in stack.reversed() where presented.kind == .menu {
            if keepingPanels && presented.isPanel { continue }
            (presented.view as? any OverlayMenu)?.close() ?? dismiss(presented.view)
        }
    }

    private struct Presented {
        enum Kind { case menu, dialog, notice }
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
        onClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onClick?()
    }

    // The window's drag area must not move the window through a menu's catcher.
    override var mouseDownCanMoveWindow: Bool { false }

    override func scrollWheel(with event: NSEvent) {}
}
