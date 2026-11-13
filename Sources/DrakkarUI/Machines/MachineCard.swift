import AppKit
import DrakkarCore
import SwiftUI

/// A card over a window that shows a SwiftUI form of the machine screens: Connect a server, the setup of a
/// server, Remove machine.
///
/// It follows its content's height up to the window less a margin; Esc runs `onCancel`, as Cancel does, wherever the
/// window's keyboard is while the card is over the rest.
@MainActor
package final class MachineCard {
    /// Runs on Esc; the caller closes the card.
    package var onCancel: (() -> Void)?
    private let surface = CardSurface()
    private let width: CGFloat
    private let content: () -> AnyView
    private var hosting: NSHostingView<AnyView>?
    private weak var host: OverlayHost?
    private var loop: ObservationLoop?
    /// A measure asked for by the form's change of size, not run yet.
    private var measuring = false
    /// The form's height as SwiftUI laid it out in the card; `nil` until it first did.
    private var formHeight: CGFloat?
    /// The caller need not hold the card while it is up.
    private var openSelf: MachineCard?
    /// Hears Esc in the card's window while it is up.
    private var escapeMonitor: Any?
    private static let escape: UInt16 = 53

    /// Creates the card.
    ///
    /// - Parameters:
    ///   - width: Its width, at most the window's less a margin.
    ///   - content: The form; the card takes its new height whenever its size changes.
    package init(width: CGFloat, content: @escaping () -> AnyView) {
        self.width = width
        self.content = content
        surface.onCancel = { [weak self] in self?.onCancel?() }
    }

    /// The accessibility identifier of a card's surface, which the scenarios find it by.
    package static let identifier = "machineCard"

    /// Whether the card is up.
    package var isShown: Bool { host != nil }

    /// Shows the card over `window`, with a scrim under it.
    package func show(in window: NSWindow) {
        guard let host = OverlayHost.of(window) else { return }
        self.host = host
        openSelf = self
        host.present(surface, scrim: true, dismissOnOutsideClick: nil, focus: surface)
        loop = ObservationLoop { [weak self] in self?.render() }
        watchEscape()
    }

    /// Takes the card down.
    package func close() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        loop?.cancel()
        loop = nil
        host?.dismiss(surface)
        host = nil
        openSelf = nil
    }

    /// Runs `onCancel` on Esc in the card's window while the card is over every other layer there.
    ///
    /// The first responder does not decide it: a field of the form, the form's hosting view or a view under the scrim
    /// that took the keyboard would each keep Esc from the card's surface.
    private func watchEscape() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == Self.escape, let host, let window = host.window,
                event.window === window, host.topmost === surface
            else { return event }
            onCancel?()
            return nil
        }
    }

    /// The form's height changed: the card takes it on the next turn, once SwiftUI's update is over.
    private func contentResized() {
        guard !measuring, host != nil else { return }
        measuring = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            measuring = false
            loop?.renderNow()
        }
    }

    /// The form took `height` on screen: the card follows it when it changed, a new row or a note grown.
    private func formLaidOut(_ height: CGFloat) {
        guard abs(height - (formHeight ?? 0)) >= 0.5 else { return }
        formHeight = height
        contentResized()
    }

    private func render() {
        guard let host else { return }
        // The form as laid out on screen, once it was; a view of its own measures it before that.
        let ideal = (formHeight ?? NSHostingView(rootView: content()).fittingSize.height).rounded(.up)
        let height = min(ideal, host.bounds.height - DialogMetrics.windowMargin)
        let width = min(width, host.bounds.width - DialogMetrics.windowMargin)
        if hosting == nil {
            // One copy of the form, which scrolls only when taller than the card: a second copy for that case would be
            // another view, and the form's own state, such as a tick or the focus, would reset as it outgrew the card.
            // SwiftUI reads the form's model in its own updates, which the card's observation never sees, and does not
            // tell the hosting view its ideal size changed: the form's own geometry is what tells the card it grew or
            // shrank.
            let laidOut: (CGFloat) -> Void = { [weak self] in self?.formLaidOut($0) }
            let form = content().chromeScrollers()
                .onGeometryChange(for: CGFloat.self, of: \.size.height, action: laidOut)
            let hosting = NSHostingView(rootView: AnyView(ScrollView { form }.scrollBounceBehavior(.basedOnSize)))
            // The hosting view's fitting size is then the form's, which the scenarios hold the card to.
            hosting.sizingOptions = [.intrinsicContentSize]
            surface.addSubview(hosting)
            self.hosting = hosting
        }
        surface.frame = NSRect(
            x: ((host.bounds.width - width) / 2).rounded(),
            y: ((host.bounds.height - height) / 2).rounded(),
            width: width,
            height: height
        )
        hosting?.frame = surface.bounds
    }
}

/// The card's own surface: chrome, the control border, large corners; ⌘. cancels, as Esc does.
private final class CardSurface: Surface {
    var onCancel: (() -> Void)?

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        clipsToBounds = true
        setAccessibilityIdentifier(MachineCard.identifier)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

extension MachineCard {
    /// The Connect a server card of `model`; Esc cancels it as Cancel does.
    package static func connectServer(_ model: ConnectServerModel) -> MachineCard {
        let card = MachineCard(width: ConnectServerMetrics.width) { AnyView(ConnectServerView(model: model)) }
        card.onCancel = { model.cancel() }
        return card
    }

    /// The setup card of `model`; Esc closes it, an install under way goes on.
    package static func setup(_ model: MachineSetupModel) -> MachineCard {
        setup(MachineSetupOpening(ready: model))
    }

    /// The setup card of `opening`, up before its setup came; Esc closes it, an install under way goes on.
    package static func setup(_ opening: MachineSetupOpening) -> MachineCard {
        let card = MachineCard(width: MachineSetupMetrics.width) { AnyView(MachineSetupOpeningView(opening: opening)) }
        card.onCancel = { opening.close() }
        return card
    }
}
