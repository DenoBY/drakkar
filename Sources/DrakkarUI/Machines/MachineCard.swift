import AppKit
import DrakkarCore
import SwiftUI

/// A card over a window that shows a SwiftUI form of the machine screens: Connect a server, the setup of a
/// server, Remove machine.
///
/// It follows its content's height up to the window less a margin; Esc runs `onCancel`, as Cancel does.
@MainActor
package final class MachineCard {
    /// Runs on Esc; the caller closes the card.
    package var onCancel: (() -> Void)?
    private let surface = CardSurface()
    private let width: CGFloat
    private let content: () -> AnyView
    /// Reads what the card's height depends on, so a change of it measures the card again.
    private let follow: () -> Void
    private var hosting: NSHostingView<AnyView>?
    private weak var host: OverlayHost?
    private var loop: ObservationLoop?
    /// The caller need not hold the card while it is up.
    private var openSelf: MachineCard?

    /// Creates the card.
    ///
    /// - Parameters:
    ///   - width: Its width, at most the window's less a margin.
    ///   - follow: Reads the model the form draws: a form whose body SwiftUI reads outside the card's render takes
    ///     its new height only through it.
    ///   - content: The form; what it reads is followed, and the card takes its new height.
    package init(width: CGFloat, follow: @escaping () -> Void = {}, content: @escaping () -> AnyView) {
        self.width = width
        self.follow = follow
        self.content = content
        surface.onCancel = { [weak self] in self?.onCancel?() }
    }

    /// Whether the card is up.
    package var isShown: Bool { host != nil }

    /// Shows the card over `window`, with a scrim under it.
    package func show(in window: NSWindow) {
        guard let host = OverlayHost.of(window) else { return }
        self.host = host
        openSelf = self
        host.present(surface, scrim: true, dismissOnOutsideClick: nil, focus: surface)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    /// Takes the card down.
    package func close() {
        loop?.cancel()
        loop = nil
        host?.dismiss(surface)
        host = nil
        openSelf = nil
    }

    private func render() {
        guard let host else { return }
        follow()
        let ideal = NSHostingView(rootView: content()).fittingSize.height.rounded(.up)
        let height = min(ideal, host.bounds.height - DialogMetrics.windowMargin)
        let width = min(width, host.bounds.width - DialogMetrics.windowMargin)
        if hosting == nil {
            // Only a form taller than the card scrolls.
            let content = content
            let hosting = NSHostingView(
                rootView: AnyView(
                    ViewThatFits(in: .vertical) {
                        content()
                        ScrollView { content().chromeScrollers() }
                    }
                )
            )
            hosting.sizingOptions = []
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

/// The card's own surface: chrome, the control border, large corners; Esc cancels.
private final class CardSurface: Surface {
    var onCancel: (() -> Void)?
    private static let escape: UInt16 = 53

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    // Esc of an app that is not active never becomes cancelOperation: the key itself closes the card.
    override func keyDown(with event: NSEvent) {
        guard event.keyCode == Self.escape else {
            super.keyDown(with: event)
            return
        }
        onCancel?()
    }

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
        let card = MachineCard(width: MachineSetupMetrics.width) { AnyView(MachineSetupView(model: model)) }
        card.onCancel = { model.close() }
        return card
    }
}
