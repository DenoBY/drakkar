import AppKit
import Observation
import SwiftUI

/// When the help behind an ⓘ opens and closes.
///
/// The pointer resting on the ⓘ opens it; it stays while the pointer is on the ⓘ or on the help, the way between
/// them included, and closes once the pointer has left both. A click on the ⓘ, or a press in the help, keeps it until
/// Esc, a click outside or another click on the ⓘ.
package struct InfoHover: Equatable {
    /// Where the pointer can be.
    package enum Zone: Hashable {
        case anchor
        case help
    }

    /// What the owner does next.
    package enum Effect: Equatable {
        case none
        /// Shows the help once the pointer has rested a while, cancelling a wait under way.
        case openLater
        /// Closes the help once the pointer has been away a while, cancelling a wait under way.
        case closeLater
        /// Cancels a wait under way.
        case cancelWait
        /// Shows the help now, kept when `kept`.
        case open(kept: Bool)
        /// Keeps the help shown, which then outlasts the pointer.
        case keep
        case close
    }

    private enum Wait: Equatable {
        case open
        case close
    }

    /// True while the help is shown.
    package private(set) var isOpen = false
    /// True while the help is shown and outlasts the pointer.
    package private(set) var isKept = false
    private var inside: Set<Zone> = []
    private var wait: Wait?

    package init() {}

    /// The pointer came onto `zone`.
    package mutating func entered(_ zone: Zone) -> Effect {
        inside.insert(zone)
        if isOpen {
            guard wait == .close else { return .none }
            wait = nil
            return .cancelWait
        }
        guard zone == .anchor, wait != .open else { return .none }
        wait = .open
        return .openLater
    }

    /// The pointer left `zone`.
    package mutating func exited(_ zone: Zone) -> Effect {
        inside.remove(zone)
        guard inside.isEmpty else { return .none }
        if !isOpen {
            guard wait == .open else { return .none }
            wait = nil
            return .cancelWait
        }
        guard !isKept, wait != .close else { return .none }
        wait = .close
        return .closeLater
    }

    /// The wait the last ``Effect/openLater`` or ``Effect/closeLater`` began is over.
    package mutating func waited() -> Effect {
        let ended = wait
        wait = nil
        switch ended {
        case .open where !isOpen && inside.contains(.anchor):
            isOpen = true
            return .open(kept: false)
        case .close where isOpen && !isKept && inside.isEmpty:
            isOpen = false
            return .close
        default:
            return .none
        }
    }

    /// A click on the ⓘ: shows the help kept, keeps it when the pointer opened it, closes it when kept.
    package mutating func clicked() -> Effect {
        wait = nil
        if isKept {
            isOpen = false
            isKept = false
            return .close
        }
        isKept = true
        guard isOpen else {
            isOpen = true
            return .open(kept: true)
        }
        return .keep
    }

    /// A press in the help, such as to select its text: keeps it.
    package mutating func pressed() -> Effect {
        guard isOpen, !isKept else { return .none }
        wait = nil
        isKept = true
        return .keep
    }

    /// The help closed by itself, on Esc or a click outside: it opens again only once the pointer comes back.
    package mutating func closed() {
        isOpen = false
        isKept = false
        wait = nil
        inside.remove(.help)
    }

    /// The help could not open, such as under another menu: it stays shut until the pointer comes back.
    package mutating func refused() {
        isOpen = false
        isKept = false
    }
}

/// Opens and closes the ``InfoPopover`` of one ⓘ as ``InfoHover`` says, on the main actor; the ⓘ stays lit while
/// ``isOpen``.
@MainActor
@Observable
package final class InfoPopoverTrigger {
    /// True while the help is shown.
    package private(set) var isOpen = false
    /// The help to show; `nil` shows none.
    @ObservationIgnored package var makePopover: () -> InfoPopover? = { nil }
    @ObservationIgnored private var hover = InfoHover()
    @ObservationIgnored private weak var anchor: NSView?
    @ObservationIgnored private var popover: InfoPopover?
    @ObservationIgnored private var waitTask: Task<Void, Never>?

    package init() {}

    /// True while an open or a close waits for the pointer to rest or stay away: once none does, only the pointer, a
    /// click or a key changes the help.
    package var isWaiting: Bool { waitTask != nil }

    /// The view the help opens under, in its window.
    package func attach(_ anchor: NSView) {
        self.anchor = anchor
    }

    /// The pointer came onto `zone`.
    package func entered(_ zone: InfoHover.Zone) {
        run(hover.entered(zone))
    }

    /// The pointer left `zone`.
    package func exited(_ zone: InfoHover.Zone) {
        run(hover.exited(zone))
    }

    /// A click on the ⓘ.
    package func click() {
        run(hover.clicked())
        if hover.isKept, let popover, let window = popover.window { window.makeFirstResponder(popover) }
    }

    /// The ⓘ left its window, as when the sheet closes: the help and any wait go.
    package func detach() {
        waitTask?.cancel()
        waitTask = nil
        popover?.close()
        hover = InfoHover()
        isOpen = false
    }

    private func run(_ effect: InfoHover.Effect) {
        switch effect {
        case .none:
            break
        case .openLater:
            wait(InfoPopoverMetrics.openDelay)
        case .closeLater:
            wait(InfoPopoverMetrics.closeDelay)
        case .cancelWait:
            waitTask?.cancel()
            waitTask = nil
        case .open(let kept):
            waitTask?.cancel()
            waitTask = nil
            open(kept: kept)
        case .keep:
            waitTask?.cancel()
            waitTask = nil
            popover?.keep()
        case .close:
            waitTask?.cancel()
            waitTask = nil
            popover?.close()
        }
        isOpen = hover.isOpen
    }

    private func wait(_ delay: Duration) {
        waitTask?.cancel()
        waitTask = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil, !Task.isCancelled, let self else { return }
            waitTask = nil
            run(hover.waited())
        }
    }

    private func open(kept: Bool) {
        guard let anchor, let window = anchor.window, let host = OverlayHost.of(window), let shown = makePopover(),
            kept || host.topmost.map({ anchor.isDescendant(of: $0) }) ?? true
        else {
            // The pointer does not open the help over another menu or dialog.
            hover.refused()
            return
        }
        // It stays inside the card, the view the window's overlay host holds.
        var card: NSView = anchor
        while let parent = card.superview, !(parent is OverlayHost) { card = parent }
        shown.onHover = { [weak self] inside in
            if inside { self?.entered(.help) } else { self?.exited(.help) }
        }
        shown.onPress = { [weak self] in
            guard let self else { return }
            run(hover.pressed())
        }
        popover = shown
        shown.show(
            in: window,
            under: anchor.convert(anchor.bounds, to: nil),
            inside: card.convert(card.bounds, to: nil),
            kept: kept
        ) { [weak self, weak shown] in
            guard let self, popover === shown else { return }
            popover = nil
            hover.closed()
            isOpen = false
        }
    }
}

/// Lays an AppKit view under a SwiftUI ⓘ that tells `trigger` where the pointer is.
package struct InfoAnchor: NSViewRepresentable {
    var trigger: InfoPopoverTrigger
    /// What VoiceOver and scenarios know the ⓘ by.
    var name: String
    var popover: () -> InfoPopover?

    package init(trigger: InfoPopoverTrigger, name: String, popover: @escaping () -> InfoPopover?) {
        self.trigger = trigger
        self.name = name
        self.popover = popover
    }

    package func makeNSView(context: Context) -> InfoAnchorView {
        InfoAnchorView()
    }

    package func updateNSView(_ view: InfoAnchorView, context: Context) {
        view.trigger = trigger
        view.name = name
        trigger.makePopover = popover
        if view.window != nil { trigger.attach(view) }
    }
}

/// The view of ``InfoAnchor``: one tracking area over its visible part, kept as it resizes and scrolls.
package final class InfoAnchorView: NSView {
    package var trigger: InfoPopoverTrigger?
    /// The ⓘ's name.
    package var name = ""

    override package init(frame: NSRect) {
        super.init(frame: frame)
        // Active in a window that is not key too, as the pointer leaving must close the help there as well.
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { trigger?.attach(self) } else { trigger?.detach() }
    }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    override package func mouseEntered(with event: NSEvent) {
        trigger?.entered(.anchor)
    }

    override package func mouseExited(with event: NSEvent) {
        trigger?.exited(.anchor)
    }
}
