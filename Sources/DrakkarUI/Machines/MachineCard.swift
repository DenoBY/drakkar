import AppKit
import DrakkarCore
import SwiftUI

/// A card over a window that shows a SwiftUI form of the machine screens: Connect a server, the setup of a
/// server, Remove machine.
///
/// It follows its content's height up to the window less a margin; past that, the form's header and footer stay and
/// only its body, a ``MachineCardBody``, scrolls. Esc runs `onCancel`, as Cancel does, wherever the window's keyboard
/// is while the card is over the rest.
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
        surface.onResize = { [weak self] in self?.loop?.renderNow() }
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
        let tallest = max(host.bounds.height - DialogMetrics.windowMargin, 0)
        // The form as laid out on screen, once it was; a view of its own measures it before that.
        let ideal = (formHeight ?? NSHostingView(rootView: content()).fittingSize.height).rounded(.up)
        let height = min(ideal, tallest)
        let width = min(width, host.bounds.width - DialogMetrics.windowMargin)
        if hosting == nil {
            // One copy of the form, whose body scrolls only when the form is taller than the card: a second copy for
            // that case would be another view, and the form's own state, such as a tick or the focus, would reset as it
            // outgrew the card. SwiftUI reads the form's model in its own updates, which the card's observation never
            // sees, and does not tell the hosting view its ideal size changed: the form's own geometry is what tells
            // the card it grew or shrank.
            let laidOut: (CGFloat) -> Void = { [weak self] in self?.formLaidOut($0) }
            let form = content()
                .onGeometryChange(for: CGFloat.self, of: \.size.height, action: laidOut)
                .frame(maxHeight: .infinity, alignment: .top)
            let hosting = NSHostingView(rootView: AnyView(form))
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
        // As tall as the card may grow, from the card's top: the form takes its own height within that, its body
        // giving way once it reaches it, so a form that grew tells its new height before the card follows.
        hosting?.frame = NSRect(x: 0, y: 0, width: width, height: tallest)
    }
}

/// The card's own surface: chrome, the control border, large corners; ⌘. cancels, as Esc does.
private final class CardSurface: Surface {
    var onCancel: (() -> Void)?
    /// Runs as the window resizes: the card stays centred, as tall as the window lets it.
    var onResize: (() -> Void)?

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        clipsToBounds = true
        setAccessibilityIdentifier(MachineCard.identifier)
        // Without a mask AppKit does not tell the card about resizes; it places itself in `resize`.
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        guard let onResize else { return super.resize(withOldSuperviewSize: oldSize) }
        onResize()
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

    /// The setup card of `opening`, or the card of its one task, up before its setup came; Esc closes it, an install
    /// under way goes on.
    package static func setup(_ opening: MachineSetupOpening) -> MachineCard {
        let width = opening.task == nil ? MachineSetupMetrics.width : MachineSetupMetrics.taskWidth
        let card = MachineCard(width: width) { AnyView(MachineSetupOpeningView(opening: opening)) }
        card.onCancel = { opening.close() }
        return card
    }
}

/// The body of a machine card's form, between its header and footer: as tall as its content, up to what the card
/// leaves it, and it scrolls past that, so the header and the footer stay in the card.
struct MachineCardBody<Content: View>: View {
    /// The least height it takes, when the card has the room.
    var minHeight: CGFloat = 0
    /// Whether a divider over the footer marks content that goes on below, while it scrolls.
    var marksOverflow = true
    @ViewBuilder var content: Content
    @State private var overflows = false

    var body: some View {
        MachineCardBodyLayout(minHeight: minHeight) {
            ScrollView {
                content.chromeScrollers()
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height > geometry.containerSize.height + 0.5
            } action: { _, overflows in
                self.overflows = overflows
            }
        }
        .overlay(alignment: .bottom) {
            if marksOverflow && overflows { Theme.Color.borderDivider.color.frame(height: 1) }
        }
    }
}

/// Lays a scroll view out as tall as its content, at least `minHeight`, at most the height offered.
private struct MachineCardBodyLayout: Layout {
    var minHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let scroll = subviews.first else { return .zero }
        // A scroll view's ideal height is its content's.
        let ideal = scroll.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let height = min(max(ideal.height, minHeight), proposal.height ?? .infinity)
        return CGSize(width: proposal.width ?? ideal.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
